import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import sharp from 'sharp';
import worker from '../src/index.js';
import guidance from '../content/priority-guidance.json' with {type:'json'};
import manifest from '../src/tokens-manifest.json' with {type:'json'};
import {priorityUpdated} from '../src/seo-guidance.js';
import {tokenPageUpdated} from '../src/token-dates.js';
const origin='https://oathwallet.org',root=new URL('../public/',import.meta.url);
const paths=['/tokens/usdt','/tokens/usdc','/tokens/usdt/tron','/tokens/usdc/base','/tokens/usdc/solana','/tokens/usdc/ethereum','/networks/bitcoin','/networks/bitcoin-cash','/networks/ethereum','/networks/solana'];
const read=p=>readFile(new URL('.'+p,root));
const env={ASSETS:{async fetch(req){const p=new URL(req.url).pathname;try{return new Response(await read(p),{headers:{'Content-Type':p.endsWith('.html')?'text/html':p.endsWith('.json')?'application/json':'text/plain'}});}catch{return new Response('Missing',{status:404});}}}};
const get=p=>worker.fetch(new Request(origin+p),env);
const modified=path=>path.startsWith('/tokens/')?tokenPageUpdated(manifest.source.updated,priorityUpdated(path)):guidance.pages[path].updated;
const escape=s=>s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;').replaceAll("'",'&#39;');
test('ten reviewed guides have visible unique answers, examples, sources and complete Markdown',async()=>{
 assert.deepEqual(Object.keys(guidance.pages).filter(p=>guidance.pages[p].overview).sort(),[...paths,'/networks/tron','/networks/sui'].sort());
 assert.equal(new Set(paths.map(p=>guidance.pages[p].overview.answer)).size,10);
 for(const path of paths){
  const page=guidance.pages[path];assert.equal(page.version,'5.1.3');assert.equal(page.build,113);
  assert.equal(page.sourceCommit,'78d08dae6bfcd083ef79d582f9ff5ba7728e19e1');
  const r=await get(path);assert.equal(r.status,200,path);assert.equal(r.headers.get('X-Robots-Tag'),null);
  const html=await r.text(),md=await(await get(path+'.md')).text();
  assert.equal((html.match(/<h1\b/g)||[]).length,1,path);
  assert.equal((html.match(/id="priority-overview"/g)||[]).length,1,path);
  assert.ok(html.includes(`rel="canonical" href="${origin+path}"`),path);
  assert.ok(html.includes(`content="${escape(page.description)}"`),path+' description');
  const overviewAt=html.indexOf('id="priority-overview"');
  if(path.startsWith('/tokens/') && path.split('/').length===3){
   const pickerAt=html.indexOf('Choose a network</h2>');
   assert.ok(pickerAt>=0 && pickerAt<overviewAt,path+' network choice precedes asset guidance');
  }else{
   const detailAnchor=path.startsWith('/networks/')?'id="receive"':'class="token-identity"';
   assert.ok(overviewAt<html.indexOf(detailAnchor),path+' answer precedes additional detail');
  }
  const texts=[page.overview.title,page.overview.answer,page.overview.example.title,page.overview.example.text,...page.overview.facts.flatMap(f=>[f.label,f.text]),...page.sections.flatMap(s=>[s.title,s.text])];
  for(const text of texts){assert.ok(html.includes(escape(text)),path+' HTML: '+text);assert.ok(md.includes(text),path+' Markdown: '+text);}
  assert.ok(page.sources.length>=4);
  for(const s of page.sources){assert.ok(s.url.startsWith('https://'));assert.ok(html.includes(`href="${s.url}"`),s.url);assert.ok(md.includes(s.url));}
  const nodes=[...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].flatMap(m=>{const data=JSON.parse(m[1]);return data['@graph']||[data];});
  const node=nodes.find(n=>n['@type']==='WebPage'&&n.url===origin+path);assert.equal(node.dateModified,modified(path),path);
  assert.ok(html.includes(`data-priority-reviewed="${page.updated}"`),path+' guidance review date must stay separate');
  assert.ok(md.toLowerCase().includes('updated '+page.updated+'.'),path+' Markdown guidance review date');
 }
});
test('page modification dates stay separate from the dates of reviewed guidance',async()=>{
 const xml=(await Promise.all(['/sitemaps/pages.xml',...Array.from({length:4},(_,i)=>'/sitemaps/tokens-000'+(i+1)+'.xml')].map(async p=>(await read(p)).toString()))).join('\n');
 for(const path of paths){const entries=[...xml.matchAll(/<url>([\s\S]*?)<\/url>/g)].filter(m=>m[1].includes(`<loc>${origin+path}</loc>`));assert.equal(entries.length,1,path);assert.ok(entries[0][1].includes(`<lastmod>${modified(path)}</lastmod>`),path);}
 assert.equal(priorityUpdated('/networks/tron'),'2026-12-02');assert.equal(priorityUpdated('/features/walletconnect'),'2026-11-30');assert.equal(priorityUpdated('/tokens/nonexistent'),undefined);
 assert.doesNotMatch(xml,/<loc>https:\/\/oathwallet.org\/tokens\/treehouse\/ethereum<\/loc><lastmod>2026-11-09<\/lastmod>/);
});
test('screenshots preserve genuine capture identity and expose sample-data captions',async()=>{
 const captures=JSON.parse(await readFile(new URL('../content/captures/priority-2026-11-09.json',import.meta.url),'utf8'));
 assert.equal(captures.sourceCommit,'d039b009d8c81b0497f2ac7e6abebfdf54ff8612');
 for(const path of paths){
  const page=guidance.pages[path],html=await(await get(path)).text();assert.ok(page.images?.length>=1,path);
  for(const img of page.images){
   const evidence=captures.images.find(c=>c.path===img.path);assert.ok(evidence,path);assert.equal(evidence.sha256,img.sha256);
   const bytes=await read(img.path);assert.equal(createHash('sha256').update(bytes).digest('hex'),img.sha256);
   const info=await sharp(bytes).metadata();assert.equal(info.width,img.width);assert.equal(info.height,img.height);
   assert.match(img.caption,/mock/i);assert.match(img.caption,/never send/i);assert.equal(img.version,'Historical app capture');assert.ok(html.includes(`width="${img.width}" height="${img.height}"`));
   assert.ok(html.includes(escape(img.caption)));assert.ok(html.includes(escape(img.alt)));
  }
 }
});
test('priority stablecoin references match the accepted catalog snapshot',async()=>{
 const expected={'/tokens/usdt/tron':'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t','/tokens/usdc/base':'0x833589fcd6edb6e08f4c7c32d4f71b54bda02913','/tokens/usdc/ethereum':'0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48','/tokens/usdc/solana':'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'};
 for(const [path,reference]of Object.entries(expected)){
  const slug=path.split('/')[2],shard=createHash('sha256').update(slug).digest('hex').slice(0,2),coin=JSON.parse(await read(manifest.prefix+'/coins/'+shard+'.json'))[slug];
  assert.equal(coin.assets.find(a=>a.path===path).reference,reference);const html=await(await get(path)).text();assert.ok(html.includes(reference));assert.match(html,/token identifier is not your receiving address/);
 }
});

test('Fantom opens with reviewed Opera funding steps in HTML and Markdown',async()=>{
 const path='/networks/fantom', guide=guidance.pages[path];
 const html=await (await get(path)).text(),md=await (await get(path+'.md')).text();
 for(const doc of [html,md]){
  assert.ok(doc.indexOf(guide.receive.answer)>=0 && doc.indexOf(guide.receive.answer)<doc.indexOf(guide.receive.steps[0]));
  for(const step of guide.receive.steps)assert.ok(doc.includes(step));
  for(const term of ['chain ID 250','chain ID 146','sender pays','June 23, 2026'])assert.ok(doc.includes(term));
 }
 assert.ok(html.includes('<title>'+guide.pageTitle+' | Oath</title>'));
 assert.ok(html.includes(`<meta name="description" content="${guide.description}">`));
 const schema=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1])['@graph'][0];
 assert.equal(schema.dateModified,guide.updated);
});

test('Aptos opens with native APT address selection in HTML and Markdown',async()=>{
 const path='/networks/aptos',guide=guidance.pages[path];
 const html=await (await get(path)).text(),md=await (await get(path+'.md')).text();
 assert.ok(html.includes('<title>'+guide.pageTitle+' | Oath</title>'));
 for(const doc of [html,md]){
  const opening=doc.indexOf(guide.receive.answer);
  assert.ok(opening>=0 && opening<doc.indexOf(guide.receive.steps[0]));
  for(const text of [...guide.receive.steps,'Aptos Mainnet','Tap Copy address','sender pays the network fee in APT',...guide.links.map(link=>link.url)])assert.ok(doc.includes(text),text);
 }
});

test('Polkadot iPhone guide uses the Asset Hub send flow in both representations',async()=>{
 const path='/networks/polkadot', guide=guidance.pages[path];
 const html=await (await get(path)).text(), md=await (await get(path+'.md')).text();
 assert.ok(html.includes('<title>'+guide.pageTitle+' | Oath</title>'));
 assert.ok(html.includes('<a href="#send">'+guide.send.title+'</a>'));
 for(const doc of [html,md]){
  for(const text of [guide.receive.answer,guide.send.title,...guide.send.steps,'Polkadot Asset Hub mainnet','network fee in DOT','Polkadot-format SS58 address']){
   assert.ok(doc.includes(text),text);
  }
  assert.doesNotMatch(doc,/any required memo or tag/);
  for(const link of guide.links)assert.ok(doc.includes(link.url),link.url);
 }
});
