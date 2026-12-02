import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile,readdir} from 'node:fs/promises';
import {gunzipSync} from 'node:zlib';
import {execFileSync} from 'node:child_process';
import {validateSnapshot,assignRoutes,digest,identity,readLedger,nativeAlias} from '../scripts/token-catalog.mjs';
import {sitemapURLs} from '../scripts/sitemaps.mjs';
import {transferURL, transferPath} from '../src/transfer-preparation.js';
import {detailContent,escapeHTML,cachedTokens} from '../src/tokens.js';
import {tokenPageUpdated,tokenTemplateUpdated} from '../src/token-dates.js';
import worker from '../src/index.js';
import manifest from '../src/tokens-manifest.json' with {type:'json'};
import networks from '../content/networks.json' with {type:'json'};
const root=new URL('../public/',import.meta.url),main='https://oathwallet.org';
const read=p=>readFile(new URL('.'+p,root),'utf8');
const source=JSON.parse(gunzipSync(await readFile(new URL('../content/tokens/source.json.gz',import.meta.url))));
source.networks=networks.networks.filter(n=>source.enabled.includes(n.id));
const ledger=readLedger(JSON.parse(await readFile(new URL('../content/tokens/routes.json',import.meta.url))));
const {rows}=assignRoutes(validateSnapshot(source),ledger);
const routes=JSON.parse(await read(manifest.prefix+'/routes.json'));
const routeSet=new Set(routes.map(r=>r.path));
const environment=()=>({ASSETS:{async fetch(req){try{const p=new URL(req.url).pathname;return new Response(await read(p),{headers:{'Content-Type':p.endsWith('.html')?'text/html':p.endsWith('.json')?'application/json':'text/plain'}});}catch{return new Response('Missing',{status:404});}}}});
const env=environment();
const get=(path,options)=>worker.fetch(new Request(main+path,options),env);

test('catalog modification dates advance with later source or content without accepting invalid dates',()=>{
 assert.equal(tokenPageUpdated('2026-11-29'),tokenTemplateUpdated);
 assert.equal(tokenPageUpdated('2027-01-02','2026-11-10'),'2027-01-02');
 assert.equal(tokenPageUpdated('2026-11-29','2027-01-03'),'2027-01-03');
 assert.equal(tokenPageUpdated('2026-12-02T14:32:00.000Z'),'2026-12-02T14:32:00.000Z');
 for(const date of [undefined,null,'','today','2026-02-30','2026-13-01','2026-12-02T00:00:00Z'])assert.throws(()=>tokenPageUpdated(date));
});

test('every catalog URL has matching sitemap and document dates, including ordinary tokens, hubs and pagination',async()=>{
 assert.equal(manifest.source.updated,source.updatedDate);
 const dates=new Map();
 for(const file of (await readdir(new URL('sitemaps/',root))).filter(f=>f.startsWith('tokens-'))){
  const xml=await read('/sitemaps/'+file);
  for(const block of xml.match(/<url>[\s\S]*?<\/url>/g)||[]){
   const url=block.match(/<loc>([^<]+)<\/loc>/)[1].replaceAll('&amp;','&');
   const date=block.match(/<lastmod>([^<]+)<\/lastmod>/)?.[1];
   assert.ok(Number.isFinite(Date.parse(date)),url+' missing modification date');
   assert.ok(Date.parse(date)>=Date.parse(source.updatedDate)&&Date.parse(date)>=Date.parse(tokenTemplateUpdated),url+' date predates published content');
   assert.ok(Date.parse(date)<=Date.now(),url+' future publication date');
   assert.ok(!dates.has(url),url+' duplicate sitemap date');dates.set(url,date);
  }
 }
 const docs=[];
 for(let page=1;page<=manifest.documentPages;page++)docs.push(...JSON.parse(await read(manifest.prefix+'/documents/'+page+'.json')).documents);
 assert.equal(dates.size,routes.length);assert.equal(docs.length,routes.length);
 for(const doc of docs)assert.equal(doc.updated_at,dates.get(doc.url),doc.url+' document date');
 for(const path of ['/tokens','/tokens?page=2','/tokens/usdt','/networks/base/tokens',manifest.samples[0]]){
  const html=await(await get(path)).text();
  const graph=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1])['@graph'];
  assert.equal(graph[0].dateModified,dates.get(main+path),path+' HTML date');
  const md=await(await get(path,{headers:{Accept:'text/markdown'}})).text();
  assert.ok(md.includes('Updated: '+dates.get(main+path)+'\n'),path+' Markdown date');
 }
});

test('priority stablecoin guidance keeps the selected token on each network',async()=>{
 for(const [symbol,network]of [['USDT','solana'],['USDT','tron'],['USDC','solana'],['USDC','base']]){
  const html=await(await get('/tokens/'+symbol.toLowerCase()+'/'+network)).text();
  const guide=html.match(/<section><h2>Choose the right [\s\S]*?<\/section>/)?.[0];
  assert.ok(guide);assert.ok(guide.includes(`For ${symbol} on `));
  assert.ok(!guide.includes('For '+(symbol==='USDT'?'USDC':'USDT')+' on '));
 }
});

test('asset-first search and chain-first search use the right canonical destinations',async()=>{
 const reference='TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t';
 const results=async path=>[...(await(await get(path)).text()).matchAll(/<a class="token-row" href="([^"]+)"/g)].map(m=>m[1]);
 assert.deepEqual(await results('/tokens?q='+reference),['/tokens/usdt']);
 assert.deepEqual(await results('/networks/tron/tokens?q='+reference),['/tokens/usdt/tron']);
 const hubs=await results('/tokens?q=USDT');
 assert.ok(hubs.includes('/tokens/usdt'));
 assert.ok(hubs.every(p=>!p.startsWith('/tokens/usdt/')));
 const html=await(await get('/tokens')).text();
 assert.ok(html.indexOf('aria-label="All catalog pages"')>html.indexOf('aria-label="Pagination"'));
 assert.equal(manifest.shortcuts.length,2);
 assert.ok(manifest.shortcuts.every(s=>s.artwork&&html.includes(s.artwork)));
 const networkHTML=await read('/networks.html');
 assert.equal((networkHTML.match(/class="network-tile"/g)||[]).length,6);
 assert.equal((networkHTML.match(/class="network-directory-row"[^>]*><img[^>]*loading="lazy"/g)||[]).length,45);
 assert.doesNotMatch(networkHTML, /class="network-tile"[^>]*><img[^>]*loading="lazy"/);
});

test('edge cache keeps search and Markdown separate and survives asset read failures',async()=>{
 const previous=globalThis.caches,stored=new Map(),pending=[];
 globalThis.caches={default:{async match(key){return stored.get(key.url)?.clone();},async put(key,response){stored.set(key.url,response.clone());}}};
 const ctx={waitUntil:p=>pending.push(p)};
 try{
  const first=await cachedTokens(new Request(main+'/tokens'),env,ctx);assert.equal(first.status,200);await Promise.all(pending);assert.equal(stored.size,1);
  const unavailable={ASSETS:{fetch:async()=>new Response(null,{status:503})}};
  const hit=await cachedTokens(new Request(main+'/tokens'),unavailable,ctx);assert.equal(hit.status,200);assert.match(await hit.text(),/<h1>Tokens<\/h1>/);
  const search=await cachedTokens(new Request(main+'/tokens?q=USDC'),env,ctx);assert.equal(search.headers.get('X-Robots-Tag'),null);
  const md=await cachedTokens(new Request(main+'/tokens',{headers:{Accept:'text/markdown'}}),env,ctx);assert.match(md.headers.get('Content-Type'),/text\/markdown/);assert.equal(stored.size,1);
  assert.equal((await cachedTokens(new Request(main+'/tokens?q=USDC'),unavailable,ctx)).status,503);
 }finally{if(previous===undefined)delete globalThis.caches;else globalThis.caches=previous;}
});

test('accepted snapshot exactly matches the approved Git release after native-alias filtering',async()=>{
 const evidence=JSON.parse(await readFile(new URL('../content/release-evidence.json',import.meta.url)));
 const distribution=JSON.parse(await readFile(new URL('../content/published-source-release.json',import.meta.url)));
 assert.equal(source.revision,evidence.source_commit);assert.equal(source.revision,(distribution.source_reference ?? distribution.source_commit));assert.equal(distribution.source_tag,'v5.1.3-build113');
 const raw=execFileSync('git',['show',source.revision+':Packages/OathAnkr/Sources/OathAnkr/Resources/TokenDiscoverySeed.json'],{cwd:new URL('../../',import.meta.url),maxBuffer:20*1024*1024});
 assert.equal(digest(raw),source.sha256);assert.deepEqual(source.entries,JSON.parse(raw).entries.filter(e=>source.enabled.includes(e.network)&&!nativeAlias(e)));
});

test('every catalog identity and route is unique, pinned, escaped and in the sitemap',async()=>{
 assert.equal(rows.length,manifest.count);assert.equal(rows.length,32211);
 assert.equal(source.rawCount,32332);assert.equal(source.excludedNativeAliases.length,1);
 assert.equal(new Set(rows.map(identity)).size,rows.length);
 assert.equal(new Set(rows.map(r=>r.path)).size,rows.length);
 assert.equal(new Set(rows.map(r=>r.coinID)).size,manifest.coinCount);
 assert.equal(Object.keys(manifest.networks).length,41);
 assert.ok(!manifest.enabled.includes('cronos'));
 const sitemap=await sitemapURLs(),all=new Set(sitemap.map(u=>new URL(u).pathname+new URL(u).search));
 assert.equal(sitemap.length,new Set(sitemap).size);
 assert.equal(routeSet.size,routes.length);
 for(const r of routes)assert.ok(all.has(r.path),r.path);
 const coins={};
 for(const file of await readdir(new URL('.'+manifest.prefix+'/coins/',root)))Object.assign(coins,JSON.parse(await read(manifest.prefix+'/coins/'+file)));
 const core=new Set(networks.networks.map(n=>'/networks/'+n.slug));
 for(const a of rows){
  assert.match(a.path,/^\/tokens\/[a-z0-9-]+\/[a-z0-9-]+$/);
  const c=coins[a.slug];assert.ok(c);assert.equal(c.coinID,a.coinID);
  assert.ok(c.assets.some(x=>identity(x)===identity(a)&&x.path===a.path));
  assert.ok(manifest.networks[a.network]);
  assert.ok(routeSet.has(a.path));
  const m=detailContent(c,a);
  assert.equal((m.content.match(/<h1>/g)||[]).length,1);
  assert.ok(m.content.includes(escapeHTML(a.reference)));
  assert.match(m.content,/not your receiving address/);
  assert.ok(m.title.includes(manifest.networks[a.network].name));
  for(const [,path]of m.content.matchAll(/href="(\/[^"#]*)"/g)){
   if(path.startsWith('/assets/'))assert.ok((await readFile(new URL('.'+path,root))).length>0,a.path+' screenshot link must resolve to a real asset');
   else assert.ok(all.has(path)||core.has(path),a.path+' links to '+path);
  }
  const preparation=new URL(transferURL(a),main);
  assert.ok(m.content.includes(`<form method="get" action="${transferPath}#prepare-transfer">`),a.path);
  for(const [name,value] of preparation.searchParams)
   assert.ok(m.content.includes(`<input type="hidden" name="${name}" value="${escapeHTML(value)}">`),a.path);
  assert.ok(!m.content.includes('href="'+transferPath+'?'),a.path);
  assert.match(preparation.searchParams.get('token'),/^[a-z0-9-]{1,200}$/);
  assert.match(preparation.searchParams.get('network'),/^[a-z0-9-]{1,200}$/);
  if(a.decimals==null||a.network==='xrpl')assert.ok(!m.content.includes('Catalog decimals'));
 }
 for(const c of Object.values(coins))assert.equal(routeSet.has('/tokens/'+c.slug),c.assets.length>1);
});

test('all network lists cover every identity exactly once, with 50 entries per page',async()=>{
 const found=new Set();
 for(const n of Object.values(manifest.networks)){
  let count=0;
  for(let p=1;p<=n.pages;p++){
   const entries=JSON.parse(await read(`${manifest.prefix}/networks/${n.slug}/${p}.json`));
   assert.ok(entries.length>0&&entries.length<=50);if(p<n.pages)assert.equal(entries.length,50);
   for(const a of entries){assert.equal(a.network,n.id);assert.ok(!found.has(a.path));found.add(a.path);count++;}
  }
  assert.equal(count,n.count);assert.ok(n.featured.length<=12);
 }
 assert.equal(found.size,manifest.count);
 const assets=[];for(let p=1;p<=manifest.pages;p++)assets.push(...JSON.parse(await read(`${manifest.prefix}/directory/${p}.json`)));
 assert.equal(assets.length,manifest.coinCount);assert.equal(new Set(assets.map(a=>a.slug)).size,manifest.coinCount);
 assert.ok(assets.every(a=>routeSet.has(a.path)));
});

test('rendering, canonical and Markdown work across every network and page type',async()=>{
 const paths=[...manifest.samples,'/tokens','/tokens?page=2','/tokens?page='+manifest.pages,...Object.values(manifest.networks).map(n=>'/networks/'+n.slug+'/tokens')];
 for(const path of paths){
  const r=await get(path);assert.equal(r.status,200,path);const html=await r.text();
  assert.ok(html.includes(`<link rel="canonical" href="${escapeHTML(main+path)}">`),path);
  assert.match(html,/<meta name="robots" content="index,follow">/);assert.equal((html.match(/<h1>/g)||[]).length,1);
  assert.match(html,/href="https:\/\/oathwallet.org\/tokens"/);
  assert.ok(html.includes('Oath '+manifest.source.version));
  const json=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1]);assert.equal(json['@graph'][0].url,main+path);
  const md=await get(path,{headers:{Accept:'text/markdown'}});assert.equal(md.status,200);assert.match(md.headers.get('Content-Type'),/text\/markdown/);assert.equal(md.headers.get('X-Robots-Tag'),null);
  const text = await md.text();
  const frontMatter = text.match(/^---\nagent:\n([\s\S]*?)\n---\n\n/);
  assert.ok(frontMatter, path);
  assert.ok(frontMatter[1].includes('endpoint: "https://oathwallet.org/.well-known/search?q={query}"'));
  assert.ok(text.slice(frontMatter[0].length).startsWith('Canonical: '+main+path+'\n'));
  const separate=new URL(main+path);separate.pathname+='.md';
  const alternate=await worker.fetch(new Request(separate),env);assert.equal(alternate.status,200);assert.equal(alternate.headers.get('X-Robots-Tag'),null);assert.equal(alternate.headers.get('Link'),`<${main+path}>; rel="canonical"`);
  assert.equal(await alternate.text(), text);
  const head=await get(path,{method:'HEAD'});assert.equal(head.status,200);assert.equal(await head.text(),'');
 }
});

test('every catalog page is directly discoverable with accurate name ranges and canonical links',async()=>{
 const directories=[{path:'/tokens',data:'directory',pages:manifest.pages,total:manifest.coinCount},...Object.values(manifest.networks).map(n=>({path:'/networks/'+n.slug+'/tokens',data:'networks/'+n.slug,pages:n.pages,total:n.count}))];
 for(const directory of directories){
  const indexText=await read(`${manifest.prefix}/${directory.data}/index.json`),index=JSON.parse(indexText);
  assert.equal(index.length,directory.pages);assert.ok(Buffer.byteLength(indexText)<100_000,'page index must stay compact');
  const html=await(await get(directory.path)).text();
  const navigation=html.match(/<nav aria-label="All catalog pages">(.*?)<\/nav>/s)?.[1];
  if(directory.pages>1)assert.ok(navigation,directory.path);
  else assert.equal(navigation,undefined);
  for(const [i,entry]of index.entries()){
   const page=i+1,rows=JSON.parse(await read(`${manifest.prefix}/${directory.data}/${page}.json`));
   assert.deepEqual(entry,{page,first:rows[0].name,last:rows.at(-1).name});
   const path=directory.path+(page>1?'?page='+page:'');assert.ok(routeSet.has(path));
   if(navigation){assert.ok(navigation.includes(`href="${path}"`),path);assert.ok(navigation.includes(escapeHTML(entry.first)+' – '+escapeHTML(entry.last)),path);}
  }
  for(const page of new Set([1,directory.pages])){
   const path=directory.path+(page>1?'?page='+page:''),response=await(await get(path)).text();
   const model=JSON.parse(response.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1])['@graph'][0];
   const entries=JSON.parse(await read(`${manifest.prefix}/${directory.data}/${page}.json`));
   assert.equal(model['@type'],'CollectionPage');assert.equal(model.url,main+path);assert.equal(model.mainEntity.numberOfItems,directory.total);
   assert.deepEqual(model.mainEntity.itemListElement.map(a=>a.url),entries.map(a=>main+a.path));
   assert.equal(model.mainEntity.itemListElement[0].position,(page-1)*50+1);
  }
 }
 const search=await(await get('/tokens?q=USDT')).text();assert.doesNotMatch(search,/aria-label="All catalog pages"/);assert.doesNotMatch(search,/"@type":"CollectionPage"/);
 const page=await(await get('/tokens?page=3')).text();assert.match(page,/href="\/tokens">First<\/a>/);assert.ok(page.includes(`href="/tokens?page=${manifest.pages}">Last</a>`));
});

test('token structured identity retains the chain and exact identifier, including escaped names',async()=>{
 for(const path of manifest.samples.filter(p=>p.split('/').length===4)){
  const html=await(await get(path)).text(),model=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1])['@graph'][0];
  const entry=rows.find(a=>a.path===path);assert.ok(entry);
  assert.equal(model.about.identifier.propertyID,entry.network);assert.equal(model.about.identifier.value,entry.reference);
  assert.ok(html.includes(escapeHTML(entry.reference)));assert.equal(model.about['@id'],main+path+'#asset');
 }
});

test('search, filters, pagination and unknown pages have deliberate indexing behavior',async()=>{
 for(const path of ['/tokens/no-such-token','/tokens/constructor','/tokens/usdt/no-such-network','/tokens/usdt/base-extra','/networks/bitcoin/tokens','/networks/cronos/tokens','/tokens?page=0','/tokens?page=999999','/tokens?page=1.5','/tokens/documents.json?page=999999'])assert.equal((await get(path)).status,404,path);
 for(const [path,target]of [['/tokens/','/tokens'],['/tokens?page=1','/tokens'],['/tokens?network=base','/networks/base/tokens']]){const r=await get(path);assert.equal(r.status,308);assert.equal(r.headers.get('Location'),main+target);}
 const one=rows.find(a=>rows.filter(b=>b.coinID===a.coinID).length===1);const r=await get('/tokens/'+one.slug);assert.equal(r.status,308);assert.equal(r.headers.get('Location'),main+one.path);
 for(const q of ['USDC','<script>alert(1)</script>','zzyynotpresentxxxx']){const redirect=await get('/tokens?q='+encodeURIComponent(q)+'&network=base');assert.equal(redirect.status,308);const r=await worker.fetch(new Request(redirect.headers.get('Location')),env);assert.equal(r.status,200);assert.equal(r.headers.get('X-Robots-Tag'),null);const html=await r.text();assert.ok(!html.includes('<script>alert(1)</script>'));assert.ok(html.includes('value="'+escapeHTML(q)+'"'));}
 assert.equal((await get('/tokens',{method:'POST'})).status,405);
 assert.equal((await get('/tokens.md')).status,200);
 const discovery=await get('/tokens/documents.json');assert.equal(discovery.status,200);const d=await discovery.json();assert.equal(d.documents.length,100);assert.ok(d.next.endsWith('page=2'));
 const fail={ASSETS:{fetch:async()=>new Response(null,{status:503})}};
 assert.equal((await worker.fetch(new Request(main+'/tokens'),fail)).status,503);
 assert.equal((await get('/tokens')).status,200,'failed source is not shared across environments');
});

test('refresh preserves identity, reserves aliases, rejects invalid snapshots and never reuses removed paths',()=>{
 const fixture={...source,entries:[{network:'ethereum',reference:'0x'+'1'.repeat(40),coinID:'coin-a',name:'First',symbol:'SAME'},{network:'ethereum',reference:'0x'+'2'.repeat(40),coinID:'coin-b',name:'Second',symbol:'SAME'}]};
 const first=assignRoutes(fixture);assert.notEqual(first.rows[0].path,first.rows[1].path);
 assert.deepEqual(assignRoutes({...fixture,entries:[...fixture.entries].reverse()},first.ledger).rows.map(a=>a.path),first.rows.map(a=>a.path).reverse());
 const replacement={...fixture,entries:[{...fixture.entries[0],reference:'0x'+'3'.repeat(40)}]};
 assert.notEqual(assignRoutes(replacement,first.ledger).rows[0].path,first.rows[0].path);
 assert.throws(()=>assignRoutes({...fixture,entries:[{...fixture.entries[0],coinID:'renamed'}]},first.ledger),/grouping changed/);
 for(const change of [{network:'cronos'},{network:'bitcoin'},{reference:'native'},{reference:'javascript:alert(1)'},{reference:'0x123'},{name:'bad\u202evalue'},{decimals:-1}])assert.throws(()=>validateSnapshot({...fixture,entries:[{...fixture.entries[0],...change}]}));
 assert.throws(()=>validateSnapshot({...fixture,entries:[fixture.entries[0],fixture.entries[0]]}),/Duplicate/);
 const malicious={...fixture.entries[0],name:'</h1><script>alert(1)</script>',symbol:'" onload="bad'};
 const content=detailContent({coinID:malicious.coinID,assets:[malicious]},{...malicious,path:'/tokens/coin-a/ethereum'}).content;
 assert.ok(!content.includes('<script>alert(1)</script>'));assert.ok(content.includes('&lt;script&gt;'));
 assert.equal(digest(JSON.stringify(ledger)),digest(JSON.stringify(assignRoutes(source,ledger).ledger)));
});

test('catalog redirects consolidate ignored filters without losing format or attribution',async()=>{
 const redirects=[
  ['/tokens.md?network=base','/networks/base/tokens.md'],
  ['/tokens.md?network=base&page=2','/networks/base/tokens.md?page=2'],
  ['/tokens/usdc/base?page=200&utm_source=guide','/tokens/usdc/base?utm_source=guide'],
  ['/tokens/usdc.md?q=USDT&network=tron','/tokens/usdc.md'],
  ['/tokens/usdc/base/.md','/tokens/usdc/base.md'],
  ['/tokens?q=&network=&page=1&utm_source=guide','/tokens?utm_source=guide'],
  ['/networks/base/tokens?network=base&page=2','/networks/base/tokens?page=2'],
  ['/networks/base/tokens?network=ethereum&q=USDC','/networks/ethereum/tokens?q=USDC'],
  ['/networks/base/tokens.md?network=ethereum&q=USDC','/networks/ethereum/tokens.md?q=USDC'],
 ];
 for(const [path,target]of redirects){
  const response=await get(path);assert.equal(response.status,308,path);assert.equal(response.headers.get('Location'),main+target,path);
  if(new URL(main+path).searchParams.has('q'))assert.equal(response.headers.get('Cache-Control'),'no-store');
  const followed=await get(target);assert.equal(followed.status,200,target+' must not loop');
  assert.match(followed.headers.get('Content-Type'),target.includes('.md')?/text\/markdown/:/text\/html/);
 }
 for(const path of ['/tokens?page=2&page=3','/tokens?q=USDC&q=USDT','/tokens?network=base&network=ethereum','/tokens?network=constructor','/tokens?network=__proto__','/tokens/usdc/base?page=2&page=3','/tokens/not-a-token?page=2']){
  const response=await get(path);assert.equal(response.status,404,path);assert.equal(response.headers.get('X-Robots-Tag'),null);assert.equal(response.headers.get('Cache-Control'),'no-store');
 }
 const html=await(await get('/networks/ethereum/tokens?q=USDC')).text();
 assert.match(html,/Ethereum token entries/);assert.doesNotMatch(html,/Base token entries/);
 const paths=[...html.matchAll(/class="token-row" href="([^"]+)"/g)].map(m=>m[1]);assert.ok(paths.length);assert.ok(paths.every(p=>p.endsWith('/ethereum')));
 const search=await get('/networks/ethereum/tokens?q=USDC',{headers:{Accept:'text/markdown'}});assert.equal(search.headers.get('X-Robots-Tag'),null);
});

test('ignored and ambiguous page parameters never create token HTML cache entries',async()=>{
 const previous=globalThis.caches,stored=new Map(),pending=[];
 globalThis.caches={default:{async match(key){return stored.get(key.url)?.clone();},async put(key,response){stored.set(key.url,response.clone());}}};
 try{
  const ctx={waitUntil:p=>pending.push(p)};
  for(const path of ['/tokens/usdc/base?page=200','/tokens?page=1','/tokens?page=2&page=3'])await cachedTokens(new Request(main+path),env,ctx);
  await Promise.all(pending);assert.equal(stored.size,0);
  await cachedTokens(new Request(main+'/tokens?page=2'),env,ctx);await Promise.all(pending);assert.equal(stored.size,1);
 }finally{if(previous===undefined)delete globalThis.caches;else globalThis.caches=previous;}
});

test('a single-entry token breadcrumb skips its redirect and Markdown retains the selected checklist',async()=>{
 const r=await get('/tokens/spinning-frog/solana');
 const html=await r.text();
 const graph=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1]);
 const trail=graph['@graph'].find(x=>x['@type']==='BreadcrumbList').itemListElement;
 assert.deepEqual(trail.map(x=>x.item),[main+'/',main+'/tokens',main+'/tokens/spinning-frog/solana']);
 assert.doesNotMatch(html,/href="\/tokens\/spinning-frog"/);
 const md=await (await get('/tokens/spinning-frog/solana.md')).text();
 assert.ok(md.includes(transferPath+'?token=spinning-frog&network=solana#prepare-transfer'));
 const overview=await (await get('/tokens/texas-instruments-xstock')).text();
 assert.ok(overview.includes('TXNx is a tracker certificate'));
 assert.ok(overview.indexOf('TXNx is a tracker certificate')<overview.indexOf('<h2>Choose a network'));
});
