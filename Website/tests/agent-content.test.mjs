import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import worker from '../src/index.js';
import {documents,documentText,guide,wantsMarkdown,currentStatus} from '../src/agent-content.js';
import help from '../src/help/content.json' with {type:'json'};
import networks from '../content/networks.json' with {type:'json'};
const env={ASSETS:{async fetch(req){const path=new URL(req.url).pathname;try{return new Response(await readFile(new URL('../public'+path,import.meta.url)),{headers:{'Content-Type':path.endsWith('.html')?'text/html':path.endsWith('.md')?'text/markdown':'text/plain'}});}catch{return new Response(null,{status:404});}}}};
const call=async(name,args={})=>(await(await worker.fetch(new Request('https://oathwallet.org/mcp',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method:'tools/call',params:{name,arguments:args}})}),env)).json()).result;
test('network review dates agree across HTML, Markdown, discovery and sitemap after a guidance update',async()=>{
 const sitemap=await readFile(new URL('../public/sitemaps/pages.xml',import.meta.url),'utf8');
 for(const doc of documents.filter(d=>d.kind==='network')){
  const html=await(await env.ASSETS.fetch(new Request(doc.url+'.html'))).text();
  const graph=[...html.matchAll(/<script type="application\/ld\+json">(.*?)<\/script>/gs)].flatMap(m=>JSON.parse(m[1])['@graph']||[]);
  assert.equal(graph.find(n=>n['@type']==='WebPage').dateModified,doc.updated_at,doc.url);
  assert.ok(doc.updated_at>=networks.reviewed,doc.url+' must retain the later base review');
  assert.ok((await documentText(doc,env)).includes('Updated: '+doc.updated_at));
  assert.ok(sitemap.includes(`<loc>${doc.url}</loc><lastmod>${doc.updated_at}</lastmod>`),doc.url+' sitemap date');
 }
 for(const slug of ['bitcoin-cash','tron','polkadot','fantom'])assert.equal(documents.find(d=>d.url==='https://oathwallet.org/networks/'+slug).updated_at,'2026-12-02');
 assert.equal(documents.find(d=>d.url==='https://oathwallet.org/networks/solana').updated_at,'2026-11-30');
 assert.equal(documents.find(d=>d.url==='https://oathwallet.org/networks/bitcoin').updated_at,'2026-11-30');
});
test('HEAD reads public MCP discovery metadata without opening a stream',async()=>{
 const url='https://oathwallet.org/mcp';
 const get=await worker.fetch(new Request(url),env);
 const head=await worker.fetch(new Request(url,{method:'HEAD'}),env);
 assert.equal(head.status,200);
 assert.equal(head.headers.get('Content-Type'),get.headers.get('Content-Type'));
 assert.equal(await head.text(),'');
 for (const method of ['GET','HEAD']) {
  const stream=await worker.fetch(new Request(url,{method,headers:{Accept:'text/event-stream'}}),env);
  assert.equal(stream.status,405);
  assert.match(stream.headers.get('Allow'),/HEAD/);
 }
});
test('every document supports discoverable HTML and identical explicit/negotiated Markdown',async()=>{
 for(const d of documents){
  const md=await worker.fetch(new Request(d.markdown_url),env), negotiated=await worker.fetch(new Request(d.url,{headers:{Accept:'text/markdown'}}),env),html=await worker.fetch(new Request(d.url),env);
  assert.equal(md.status,200,d.url);assert.equal(negotiated.status,200,d.url);assert.equal(html.status,200,d.url);
  assert.equal(html.headers.get('X-Robots-Tag'),null,d.url);
  assert.equal(negotiated.headers.get('X-Robots-Tag'),null,d.url+' negotiated indexing');
  assert.equal(await md.text(),await negotiated.text(),d.url);assert.match(md.headers.get('Content-Type'),/text\/markdown/);
  assert.match(negotiated.headers.get('Vary'),/Accept/);assert.match(html.headers.get('Vary'),/Accept/);assert.ok(html.headers.get('Link').includes(d.markdown_url));
  const head=await worker.fetch(new Request(d.url,{method:'HEAD',headers:{Accept:'text/markdown'}}),env);assert.equal(await head.text(),'');assert.match(head.headers.get('Content-Type'),/markdown/);
 }
});
test('all help words, steps and version scope use the HTML content source',async()=>{
 for(const a of help.articles){const d=documents.find(d=>d.kind==='help'&&d.id===a.slug),text=await documentText(d,env);for(const s of [a.title,a.summary,...a.steps,...a.body,a.note,a.app_version,a.updated_at])assert.ok(text.includes(s),a.slug);}
});
test('generated guides, full text and index cannot silently become stale',async()=>{
 assert.equal(await readFile(new URL('../public/llms.txt',import.meta.url),'utf8'),guide('https://oathwallet.org'));
 const full=await readFile(new URL('../public/llms-full.txt',import.meta.url),'utf8');assert.doesNotMatch(full,/Editorial article: historical statements describe their publication context/);for(const d of documents)assert.ok(full.includes(await documentText(d,env)),d.url);
 const index=JSON.parse(await readFile(new URL('../public/agent-documents.json',import.meta.url),'utf8'));assert.equal(index.documents.length,documents.length);
 const news=documents.find(d=>d.kind==='newsletter');
 const sitemap=await readFile(new URL('../public/news/sitemap.xml',import.meta.url),'utf8');
 assert.ok(sitemap.includes(`<loc>${news.url}</loc><lastmod>${news.updated_at}</lastmod>`),'Newsletter sitemap and document metadata must share the current modification date');
 assert.ok((await documentText(news,env)).includes('Updated: '+news.updated_at));
});
test('MCP finds recovery guides, networks and the official download',async()=>{
 const r=await call('search_help',{query:'restore iCloud'});assert.ok(r.structuredContent.results.some(x=>x.url.includes('restore')));for(const x of r.structuredContent.results){assert.ok(x.updated_at);assert.ok(x.app_version);assert.ok(x.excerpt);}
 assert.equal((await call('list_documents')).structuredContent.documents.length,documents.length);
 assert.match((await call('read_document',{url:'https://oathwallet.org/networks'})).structuredContent.text,/Bitcoin/);
 assert.equal((await call('read_document',{url:'http://169.254.169.254/'})).isError,true);
 assert.match((await call('get_download')).structuredContent.url,/apps.apple.com/);
});
test('Accept preferences preserve browsers and q=0',()=>{
 for(const a of ['', '*/*','text/*','text/html,text/markdown;q=0.2','text/markdown;q=0','text/html,text/markdown','*/*;q=1,text/markdown;q=0.2','text/*;q=0.8,text/markdown;q=0.2','text/markdown;q=2','text/markdown;q=bad','text/markdown;q=-1'])assert.equal(wantsMarkdown(a),false,a);
 assert.equal(wantsMarkdown('text/markdown, text/html;q=0.5'),true);
  assert.equal(wantsMarkdown('text/markdown, */*;q=0.8'),true);
  assert.equal(wantsMarkdown('text/markdown;q=0.8, text/html;q=0, application/xhtml+xml;q=0, */*;q=1'),true);
});
test('temporary Markdown failures return retryable errors without deindexing canonical pages',async()=>{
 for(const fetch of [async()=>new Response(null,{status:503}),async()=>{throw Error('unavailable');}]){
  for(const method of ['GET','HEAD'])for(const path of ['/features/revoke-token-approvals','/features/revoke-token-approvals.md']){
   const response=await worker.fetch(new Request('https://oathwallet.org'+path,{method,headers:{Accept:'text/markdown'}}),{ASSETS:{fetch}});
   assert.equal(response.status,503);assert.equal(response.headers.get('Cache-Control'),'no-store');assert.equal(response.headers.get('Retry-After'),'60');assert.equal(response.headers.get('X-Robots-Tag'),null);
   if(method==='HEAD')assert.equal(await response.text(),'');
  }
 }
 const response=await worker.fetch(new Request('https://oathwallet.org/features/revoke-token-approvals',{headers:{Accept:'text/markdown'}}),env);
 assert.equal(response.status,200);assert.equal(response.headers.get('X-Robots-Tag'),null);
});
test('private routes, redirects and cross-origin MCP protections remain intact',async()=>{
 assert.equal((await worker.fetch(new Request('https://oathwallet.org/mcp',{method:'POST',headers:{Origin:'https://evil.invalid','Content-Type':'application/json'},body:'{}'}),env)).status,403);
 assert.equal((await worker.fetch(new Request('https://help.oathwallet.org/admin.md',{headers:{Accept:'text/markdown'}}),env)).status,404);
 assert.equal((await worker.fetch(new Request('http://help.oathwallet.org/articles/create-wallet',{headers:{Accept:'text/markdown'}}),env)).status,301);
 assert.equal((await worker.fetch(new Request('https://oathwallet.org/wc',{headers:{Accept:'text/markdown'}}),env)).headers.get('X-Robots-Tag'),null);
 for(const host of ['oathwallet.org','help.oathwallet.org','articles.oathwallet.org','news.oathwallet.org'])assert.equal((await worker.fetch(new Request(`https://${host}/llms.txt`),env)).status,200);
});

test('release status stays consistent across all hosts, generated files and MCP',async()=>{
 const distribution=JSON.parse(await readFile(new URL('../content/published-source-release.json',import.meta.url),'utf8'));
 assert.equal(currentStatus.version,'5.1.3');assert.equal(currentStatus.build,113);assert.equal(currentStatus.schema_version,2);assert.equal(currentStatus.guide_source.version,distribution.version);
 assert.equal(currentStatus.source_commit,distribution.source_commit);assert.equal(currentStatus.guide_source.source_commit,distribution.source_commit);assert.equal(currentStatus.distribution_status,'SOURCE_RELEASE_PUBLISHED');
 assert.equal(currentStatus.review.status,'in_progress');assert.equal(currentStatus.review.independent_certification,false);
 assert.match(currentStatus.review.coverage_url,/scope\/inventory\.json$/);
 assert.deepEqual(JSON.parse(await readFile(new URL('../public/release-status.json',import.meta.url),'utf8')),currentStatus);
 for(const host of ['oathwallet.org','help.oathwallet.org','articles.oathwallet.org','news.oathwallet.org']){
  const response=await worker.fetch(new Request(`https://${host}/release-status.json`),env);
  assert.equal(response.status,200);assert.match(response.headers.get('Content-Type'),/application\/json/);
  assert.deepEqual(await response.json(),currentStatus);
  assert.equal(await(await worker.fetch(new Request(`https://${host}/release-status.json`,{method:'HEAD'}),env)).text(),'');
  const index=await(await worker.fetch(new Request(`https://${host}/agent-documents.json`),env)).json();assert.deepEqual(index.current_status,currentStatus);
  const guideText=await(await worker.fetch(new Request(`https://${host}/llms.txt`),env)).text();
  assert.ok(guideText.includes(`Oath Wallet ${currentStatus.version}`));assert.ok(guideText.includes(currentStatus.review.url));
 }
 assert.deepEqual((await call('get_release_status')).structuredContent,currentStatus);
 assert.deepEqual((await call('get_security_review')).structuredContent,currentStatus.review);
 const overview=(await call('get_overview')).content[0].text;assert.ok(overview.includes(currentStatus.review.url));assert.ok(overview.includes(`Oath Wallet ${currentStatus.version}`));
 const card=JSON.parse(await readFile(new URL('../public/.well-known/mcp.json',import.meta.url),'utf8'));
 for(const name of ['get_release_status','get_security_review'])assert.ok(card.tools.includes(name));
});

test('MCP answers cite the same released feature scope as the public guides', async () => {
 const {features} = await import('../content/features.json', {with:{type:'json'}}).then(m => m.default);
 const listed = (await call('list_features')).structuredContent.features;
 for (const f of features) {
   const row = listed.find(x => x.id === f.slug);
   assert.equal(row.url, 'https://oathwallet.org' + f.path);
   assert.equal(row.summary, f.description);
   assert.deepEqual(row.scope.map(s => s.detail), f.scope.map(s => s.detail));
   assert.equal(row.app_version, currentStatus.guide_source.version);
 }
 for (const [query, scope, pattern] of [
   ['How do I revoke token approvals on TRON in Oath?', 'TRON', /collectible permissions/],
   ['Solana approval', 'Solana', /Permanent delegates/],
   ['WalletConnect on Arc', 'Compatible EVM requests', /Arc connections are not supported/],
   ['Electrum iCloud backup', 'Electrum and aezeed', /excluded/],
 ]) {
   const answer = await call('get_feature',{feature:query});
   assert.equal(answer.structuredContent.matched_scope,scope);
   assert.match(answer.structuredContent.answer,pattern);
   assert.match(answer.content[0].text,pattern);
 }
 for(const [query,id] of [['WalletConnect','walletconnect'],['passkey-restore','icloud-wallet-backup'],['evm-access','revoke-token-approvals']]){
   const row=(await call('get_feature',{feature:query})).structuredContent;
   assert.equal(row.canonical_id || row.id,id);
 }
 for(const feature of ['Bitcoin approval','Android WalletConnect','revoke Sui approvals','']){
   assert.equal((await call('get_feature',{feature})).isError,true,feature);
 }
});
