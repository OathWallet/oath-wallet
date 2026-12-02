import {verifySearchRelease} from './verify-search-release.mjs';
import {verifyIndexingPolicy} from './verify-indexing-policy.mjs';
import assert from 'node:assert/strict';
import {stripAgentSearchTags, stripCloudflareLabyrinth} from './cloudflare-html.mjs';
import {tokenPageTitle} from '../src/token-titles.js';
import {tokenPageUpdated} from '../src/token-dates.js';
import {tokenAnswer} from '../src/token-answers.js';
import {priorityUpdated} from '../src/seo-guidance.js';
import {escapeHTML} from '../src/tokens.js';
import {renderSecurityTxt, securityHosts, securityTxtPath} from '../src/security-txt.js';
import {campaignAnchors,storeCampaign} from '../src/store-campaigns.js';
import {appBanner} from '../src/app-banner.js';
import {publicLinksUpdatedAt} from '../src/public-links.js';

for (const url of ['https://help.oathwallet.org/articles/use-tron', 'https://articles.oathwallet.org/', 'https://news.oathwallet.org/']) {
  const response = await fetch(url, {signal: AbortSignal.timeout(20000)});
  assert.equal(response.status, 200, url);
  const html = await response.text();
  assert.doesNotMatch(html, /<a\b[^>]*\bhref=["'](?![a-z][a-z\d+.-]*:|#|["'])[^"']+/i, url+' relative navigation loses its host during search ingestion');
  if (url.includes('help.')) assert.ok(html.includes('href="https://help.oathwallet.org/articles/find-missing-transfer"'), 'Related transfer guide must remain on the Help host');
  const sitemap = await fetch(new URL('/sitemap.xml', url), {signal: AbortSignal.timeout(20000)});
  assert.equal(sitemap.status, 200);
  const entries = (await sitemap.text()).match(/<url>[\s\S]*?<\/url>/g);
  assert.ok(entries?.length, url+' sitemap is empty');
  for (const entry of entries) assert.ok(Date.parse(entry.match(/<lastmod>([^<]+)<\/lastmod>/)?.[1]) >= Date.parse(publicLinksUpdatedAt), url+' sitemap does not advertise the link correction');
}
console.log('Verified absolute subdomain navigation and sitemap refresh dates for search ingestion.');
for (const [url, target] of [
  ['https://oathwallet.org/articles/find-missing-transfer', 'https://help.oathwallet.org/articles/find-missing-transfer'],
  ['https://articles.oathwallet.org/find-missing-transfer', 'https://help.oathwallet.org/articles/find-missing-transfer'],
  ['https://oathwallet.org/collections/start', 'https://help.oathwallet.org/collections/start'],
]) {
  const response = await fetch(url, {redirect: 'manual', signal: AbortSignal.timeout(20000)});
  assert.equal(response.status, 308, url);
  assert.equal(response.headers.get('Location'), target, url);
  const destination = await fetch(target, {signal: AbortSignal.timeout(20000)});
  assert.equal(destination.status, 200, target);
  assert.ok((await destination.text()).includes(`rel="canonical" href="${target}"`), target);
}
console.log('Verified older wrong-host Help links redirect to the canonical live guides.');

for (const url of ['https://oathwallet.org/', 'https://oathwallet.org/networks/ethereum', 'https://help.oathwallet.org/', 'https://articles.oathwallet.org/']) {
  const response = await fetch(url, {signal: AbortSignal.timeout(20000)});
  assert.equal(response.status, 200, url);
  const html = await response.text();
  assert.ok(html.match(/<head\b[^>]*>[\s\S]*?<\/head>/i)?.[0].includes(appBanner), url+' native app banner');
  assert.equal((html.match(/name="apple-itunes-app"/g)||[]).length, 1, url+' duplicate app banner');
}
console.log('Verified native Smart App Banner metadata across website hosts.');

// Old trading URLs must never fall back to a cached or bundled exchange UI.
for (const path of ['/ousd', '/ousd/index.html', '/ousd/app.js', '/ousd/api/rpc', '/ousd/api/route', '/ousd/api/reconcile', '/swap', '/swaps']) {
  const response = await fetch('https://oathwallet.org'+path, {redirect: 'manual', signal: AbortSignal.timeout(20000)});
  assert.equal(response.status, 410, path+' must remain retired');
  assert.equal(response.headers.get('Cache-Control'), 'no-store');
  assert.equal(await response.text(), 'This page is no longer available.');
}
console.log('Verified retired OUSD and Swap screens, bundles and APIs.');

// A successful deployment must expose the exact reviewed reporting document,
// including on hosts whose HTML routers previously returned 404 for this path.
for (const host of securityHosts) {
  const canonicalHost = host.startsWith('www.') ? 'oathwallet.org' : host;
  const canonical = `https://${canonicalHost}${securityTxtPath}`;
  for (const path of [securityTxtPath, '/security.txt']) {
    const response = await fetch(`https://${host}${path}`, {redirect: 'manual', signal: AbortSignal.timeout(20000)});
    if (path === '/security.txt' || host.startsWith('www.')) {
      assert.equal(response.status, 308, host + path);
      assert.equal(response.headers.get('Location'), canonical);
    } else {
      assert.equal(response.status, 200, host + path);
      assert.equal(response.headers.get('Content-Type'), 'text/plain; charset=utf-8');
      assert.equal(response.headers.get('X-Content-Type-Options'), 'nosniff');
      assert.equal(await response.text(), renderSecurityTxt(host), host + ' security.txt differs from commit');
      const head = await fetch(canonical, {method: 'HEAD', signal: AbortSignal.timeout(20000)});
      assert.equal(head.status, 200);
      assert.equal(head.headers.get('Content-Type'), 'text/plain; charset=utf-8');
    }
  }
}
console.log(`Verified security.txt, per-host canonicals and legacy redirects across all ${securityHosts.length} website hosts.`);

const urls = ['https://oathwallet.org/', 'https://oathwallet.org/security',
  'https://articles.oathwallet.org/', 'https://help.oathwallet.org/'];
await Promise.all(urls.map(async url => {
  const response = await fetch(url, {signal: AbortSignal.timeout(20000)});
  assert.equal(response.status, 200, url);
  assert.ok((await response.text()).length > 500, url);
  if (url.includes('help.')) assert.equal(response.headers.get('x-oath-content'), 'git');
}));
console.log('Production main site, security, articles and Git-owned Help Center verified.');

const {default:tokens}=await import('../src/tokens-manifest.json',{with:{type:'json'}});
const published=await fetch('https://oathwallet.org'+tokens.prefix+'/manifest.json',{signal:AbortSignal.timeout(20000)});
assert.equal(published.status,200);assert.deepEqual(await published.json(),tokens,'Published catalog differs from this commit');
for(let offset=0;offset<tokens.samples.length;offset+=5){
 await Promise.all(tokens.samples.slice(offset,offset+5).map(async path=>{
  const r=await fetch('https://oathwallet.org'+path,{method:'HEAD',signal:AbortSignal.timeout(20000)});
  assert.equal(r.status,200,path);assert.equal(r.headers.get('x-oath-catalog-version'),tokens.version,path);assert.ok(r.headers.get('link')?.includes('https://oathwallet.org'+path+'>; rel="canonical"'),path);
  assert.doesNotMatch(r.headers.get('x-robots-tag')||'',/noindex|none/i,path);
  const md=await fetch('https://oathwallet.org'+path,{method:'HEAD',headers:{Accept:'text/markdown'},signal:AbortSignal.timeout(20000)});
  assert.equal(md.status,200,path);assert.match(md.headers.get('content-type'),/text\/markdown/);assert.match(md.headers.get('vary'),/Accept/i);
  assert.doesNotMatch(md.headers.get('x-robots-tag')||'',/noindex|none/i,path+' negotiated indexing');
 }));
}
const search=await fetch('https://oathwallet.org/tokens?q=USDC&network=base',{signal:AbortSignal.timeout(20000)});
assert.equal(search.status,200);assert.equal(search.headers.get('x-robots-tag'),null);assert.ok((await search.text()).includes('/tokens/usdc/base'));
const tokenDocuments=await fetch('https://oathwallet.org/tokens/documents.json',{signal:AbortSignal.timeout(20000)});
assert.equal(tokenDocuments.status,200);assert.equal((await tokenDocuments.json()).documents.length,100);
console.log(`Verified catalog ${tokens.version}: ${tokens.count} identities; ${tokens.samples.length} live samples covering every token network, search and bounded discovery.`);

for(const [path,target]of [
 ['/tokens.md?network=base','/networks/base/tokens.md'],
 ['/tokens/usdc/base?page=200&utm_source=guide','/tokens/usdc/base?utm_source=guide'],
 ['/networks/base/tokens?network=ethereum&q=USDC','/networks/ethereum/tokens?q=USDC'],
 ['/tokens?page=1','/tokens'],
]){
 const response=await fetch('https://oathwallet.org'+path,{redirect:'manual',signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,308,path);assert.equal(response.headers.get('Location'),'https://oathwallet.org'+target,path);
}
for(const path of ['/404.html','/tokens?page=2&page=3','/tokens?network=constructor']){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,404,path);assert.equal(response.headers.get('x-robots-tag'),null);
}
const filtered=await fetch('https://oathwallet.org/networks/ethereum/tokens?q=USDC',{signal:AbortSignal.timeout(20000)});
assert.equal(filtered.status,200);assert.equal(filtered.headers.get('x-robots-tag'),null);
const filteredHTML=await filtered.text();assert.match(filteredHTML,/Ethereum token entries/);assert.doesNotMatch(filteredHTML,/Base token entries/);
console.log('Verified catalog query normalization, explicit Markdown redirects, correct network search and real 404 responses.');

const titleSamples=Object.values(tokens.networks).map(n=>[n.featured[0].path,n.featured[0],n]);
for(const slug of ['usdt','usdc']){
 const shard=(await import('node:crypto')).createHash('sha256').update(slug).digest('hex').slice(0,2);
 const data=JSON.parse(await (await import('node:fs/promises')).readFile(new URL('../public'+tokens.prefix+'/coins/'+shard+'.json',import.meta.url),'utf8'));
 const coin=data[slug];titleSamples.push(['/tokens/'+slug,coin]);
 for(const asset of coin.assets)titleSamples.push([asset.path,asset,tokens.networks[asset.network]]);
}
for(let offset=0;offset<titleSamples.length;offset+=5)await Promise.all(titleSamples.slice(offset,offset+5).map(async([path,asset,network])=>{
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});assert.equal(response.status,200,path);
 const html=await response.text(),title=tokenPageTitle(asset,network),escaped=escapeHTML(title);
 assert.equal(html.match(/<title>(.*?)<\/title>/s)?.[1],escaped,path+' title differs from this commit');
 assert.ok(html.includes(`<meta property="og:title" content="${escaped}">`),path+' social title');
 assert.ok(html.includes(`<meta name="twitter:title" content="${escaped}">`),path+' Twitter title');
 const graph=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1]);
 assert.equal(graph['@graph'][0].name,title,path+' structured title');
 assert.equal(graph['@graph'][0].dateModified,tokenPageUpdated(tokens.source.updated,tokenAnswer(asset)?.updated,priorityUpdated(path)),path+' structured modification date');
 if(network){
  const identity=graph['@graph'][0].about?.identifier;
  assert.equal(identity?.propertyID,asset.network,path+' structured network');
  assert.equal(identity?.value,asset.reference,path+' structured token identity');
 }
}));
console.log(`Verified ${titleSamples.length} live title checks across every token network and every USDT/USDC page, including social and structured metadata.`);

// Compare the deployed text with the Markdown generated from this checkout.
const {documents,documentMarkdown} = await import('../src/agent-content.js');
const {readFile} = await import('node:fs/promises');

const notesURL = 'https://news.oathwallet.org/';
const notesAlias = await fetch('https://oathwallet.org/newsletter', {redirect:'manual', signal:AbortSignal.timeout(20000)});
assert.equal(notesAlias.status,308);
assert.equal(notesAlias.headers.get('Location'),notesURL);
const notesPage = await fetch(notesURL,{signal:AbortSignal.timeout(20000)});
assert.equal(notesPage.status,200);
const notesHTML = await notesPage.text();
assert.ok(notesHTML.includes('<form id="notes-signup"') && notesHTML.includes('href="'+notesURL+'"'), 'Newsletter signup and canonical');
assert.doesNotMatch(notesHTML,/data-newsletter-open|oath-shared-header:start/);
for(const file of ['signup.css','signup.js']){
  const asset=await fetch(notesURL+'news/'+file,{signal:AbortSignal.timeout(20000)});
  assert.equal(asset.status,200);
  assert.equal(await asset.text(),await readFile(new URL('../public/news/'+file,import.meta.url),'utf8'),file);
}
console.log('Verified the standalone Oath Notes screen and its published signup assets.');

const {default:catalog} = await import('../public/oath-data.json',{with:{type:'json'}});
for (const article of catalog.articles.filter(a=>a.github_editorial)) {
  const doc = documents.find(d=>d.url===article.url);
  assert.ok(doc, article.url);
  const file = new URL('../public'+doc.file,import.meta.url);
  const expected = await documentMarkdown(doc,{},new Response(await readFile(file)));
  const res = await fetch(doc.markdown_url,{signal:AbortSignal.timeout(20000)});
  assert.equal(res.status,200,doc.markdown_url);
  assert.equal(await res.text(),expected,doc.markdown_url+' differs from the deployed commit');
  console.log('Verified published article: '+doc.url);
}

// Feature pages must match this commit, not merely return a successful status.
const {default:features}=await import('../content/features.json',{with:{type:'json'}});
const {createHash}=await import('node:crypto');
const featureCSS=await fetch('https://oathwallet.org/feature-pages.css',{signal:AbortSignal.timeout(20000)});
assert.equal(featureCSS.status,200);
assert.equal(await featureCSS.text(),await readFile(new URL('../public/feature-pages.css',import.meta.url),'utf8'),'Feature stylesheet differs from commit');
for(const feature of features.features){
 const url='https://oathwallet.org'+feature.path;
 const response=await fetch(url,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,url);
 const html=await response.text();
 assert.ok(html.includes('<link rel="canonical" href="'+url+'">'),url);
 assert.ok(html.includes(feature.image.path)&&html.includes(feature.image.version),url+' screenshot provenance');
 const localHTML=await readFile(new URL('../public'+feature.path+'.html',import.meta.url),'utf8');
 assert.equal(html.match(/<main\b[\s\S]*?<\/main>/)?.[0],localHTML.match(/<main\b[\s\S]*?<\/main>/)?.[0],url+' initial HTML differs from commit');
 const doc=documents.find(d=>d.url===url);
 const expected=await documentMarkdown(doc,{},new Response(await readFile(new URL('../public'+doc.file,import.meta.url))));
 const markdown=await fetch(doc.markdown_url,{signal:AbortSignal.timeout(20000)});
 assert.equal(markdown.status,200);assert.equal(await markdown.text(),expected,url+' content differs from commit');
 const image=await fetch('https://oathwallet.org'+feature.image.path,{signal:AbortSignal.timeout(20000)});
 assert.equal(image.status,200);
 assert.equal(createHash('sha256').update(Buffer.from(await image.arrayBuffer())).digest('hex'),feature.image.sha256);
 console.log('Verified published feature and original screenshot: '+url);
}

// SEO changes must be visible in the publishing commit's initial HTML.
const {default:decisionGuides}=await import('../content/decision-guides.json',{with:{type:'json'}});
const {default:priority}=await import('../content/priority-guidance.json',{with:{type:'json'}});
const {priorityHTML,priorityOverviewHTML}=await import('../src/seo-guidance.js');
for(const p of decisionGuides.pages){
 const url='https://oathwallet.org'+p.path,r=await fetch(url,{signal:AbortSignal.timeout(20000)});
 assert.equal(r.status,200,url);const html=await r.text(),expected=await readFile(new URL('../public'+p.path+'.html',import.meta.url),'utf8');
 assert.equal(html.match(/<main\b[\s\S]*?<\/main>/)?.[0],campaignAnchors(expected,storeCampaign(url)).match(/<main\b[\s\S]*?<\/main>/)?.[0],url+' differs from this commit');
 assert.ok(html.includes('<link rel="canonical" href="'+url+'">'));assert.ok(!r.headers.get('x-robots-tag')?.includes('noindex'));
}
const priorityPaths=Object.keys(priority.pages);
for(let offset=0;offset<priorityPaths.length;offset+=4)await Promise.all(priorityPaths.slice(offset,offset+4).map(async path=>{
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});assert.equal(response.status,200,path);const html=stripCloudflareLabyrinth(await response.text(),'https://oathwallet.org');assert.ok(html.includes(priorityHTML(path)),path+' is missing current practical guidance');
 if(priority.pages[path].overview){
  assert.ok(html.includes(priorityOverviewHTML(path)),path+' is missing current answer/screenshots');
  const md=await fetch('https://oathwallet.org'+path+'.md',{signal:AbortSignal.timeout(20000)});assert.equal(md.status,200,path+' Markdown');assert.ok((await md.text()).includes(priority.pages[path].overview.answer));
 }
}));
for(const [url,name]of [['https://oathwallet.org/','Oath Wallet'],['https://articles.oathwallet.org/','Oath Wallet Articles'],['https://help.oathwallet.org/','Oath Wallet Help']]){
 const r=await fetch(url,{signal:AbortSignal.timeout(20000)});assert.equal(r.status,200);const html=await r.text();
 assert.ok(html.includes('property="og:site_name" content="'+name+'"'),url+' site name');
 const nodes=[...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].flatMap(m=>{const value=JSON.parse(m[1]);return value['@graph']||[value];});
 assert.equal(nodes.find(n=>n['@type']==='WebSite')?.name,name,url+' structured site name');
 if(url==='https://oathwallet.org/'){
  const app=nodes.find(n=>n['@type']==='MobileApplication');assert.ok(app);assert.equal(app.aggregateRating,undefined);assert.equal(app.review,undefined);
 }
}
const priorityImages=new Map(Object.values(priority.pages).flatMap(p=>(p.images||[]).map(i=>[i.path,i])));
for(const [path,image]of priorityImages){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});assert.equal(response.status,200,path);
 assert.equal(createHash('sha256').update(Buffer.from(await response.arrayBuffer())).digest('hex'),image.sha256,path+' differs from reviewed capture');
}
console.log(`Verified ${priorityImages.size} exact simulator screenshot assets with public mock-data captions.`);
console.log(`Verified all three site identities, rating markup, ${decisionGuides.pages.length} decision guides and ${priorityPaths.length} enriched priority pages.`);

const {transferURL,transferPath}=await import('../src/transfer-preparation.js');
for(const path of ['/transfer-preparation.js','/decision-guides.css']){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200);assert.equal(await response.text(),await readFile(new URL('../public'+path,import.meta.url),'utf8'),path+' differs from this commit');
}
for(const network of Object.values(tokens.networks)){
 const asset=network.featured[0];
 const response=await fetch('https://oathwallet.org'+transferURL(asset),{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,asset.path);assert.equal(response.headers.get('x-robots-tag'),null);
 const html=await response.text();
 assert.ok(html.includes(`data-transfer-path="${asset.path}">`),asset.path+' is not preselected');
 assert.ok(html.includes(`href="https://oathwallet.org${transferPath}"`));
}
for(const path of ['/','/features']){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)}),html=await response.text();
 assert.doesNotMatch(html,/4\.1\.14|use physical entropy|addEntropy/);
 const nodes=[...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].flatMap(m=>{const schema=JSON.parse(m[1]);return schema['@graph']||[schema];});
 const app=nodes.find(n=>n['@type']==='MobileApplication');
 assert.equal(app.name,'Oath: Crypto & Bitcoin Wallet');assert.equal(app.softwareVersion,catalog.facts.app_version);
 assert.equal(app.operatingSystem,'iOS, iPadOS');assert.deepEqual(app.featureList,catalog.features.map(f=>f.name));
 assert.equal(app.codeRepository,undefined);assert.equal(app.subjectOf['@type'],'SoftwareSourceCode');assert.equal(app.subjectOf.codeRepository,catalog.facts.source_code);
 if(path==='/')assert.doesNotMatch(html,/oath-transfer-entry|Before your next transfer|The right token\.|networks\/choose-token-network#prepare-transfer/);
 if(path==='/'){
  const rating=catalog.facts.app_store_rating;
  assert.ok(html.includes(`${rating.count} US ratings`)&&html.includes(`${rating.value.toFixed(1)} out of 5`),'Published rating snapshot differs from this commit');
  assert.doesNotMatch(html,/Selected US App Store review excerpts from customers\.|Rating checked/);
 }
}
const tokenEntry=await fetch('https://oathwallet.org/tokens/usdc/base',{signal:AbortSignal.timeout(20000)});
const transferEntryHTML=await tokenEntry.text();
assert.ok(transferEntryHTML.includes('<form method="get" action="/networks/choose-token-network#prepare-transfer">'));
assert.ok(transferEntryHTML.includes('<input type="hidden" name="token" value="usdc">'));
assert.ok(transferEntryHTML.includes('<input type="hidden" name="network" value="base">'));
assert.ok(!transferEntryHTML.includes('href="/networks/choose-token-network?'));
console.log(`Verified transfer preparation across ${Object.keys(tokens.networks).length} networks, exact token links, current copy and published tool assets.`);

for(const path of ['/assets/home-preview/wallet-motion.js','/assets/home-preview/cobalt.webp','/Oath App Home.dc.html']){
 const response=await fetch('https://oathwallet.org'+encodeURI(path),{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,path);
 let expected=await readFile(new URL('../public'+path,import.meta.url));
 let actual=Buffer.from(await response.arrayBuffer());
 // The public Worker appends these shared scripts to every successful HTML head.
 // Compare the exact served representation, including that deliberate transform.
 if(path.endsWith('.html')) {
  expected=Buffer.from(expected.toString().replace('</head>','<link rel="stylesheet" href="/newsletter.css"><script src="/newsletter.js" defer></script><script src="/visitor-events.js" defer></script></head>'));
  const html = stripCloudflareLabyrinth(actual.toString(), 'https://oathwallet.org');
  const original = stripAgentSearchTags(html, 'https://oathwallet.org');
  assert.notEqual(original, html, path+' is missing the expected Cloudflare search metadata');
  actual = Buffer.from(original);
 }
 assert.equal(createHash('sha256').update(actual).digest('hex'),createHash('sha256').update(expected).digest('hex'),path+' differs from the deployed commit');
}
console.log('Verified the published homepage artwork and bounded animation renderer.');

// Check the shipped artwork integration and representative real image responses.
const {default:artwork}=await import('../src/artwork-manifest.json',{with:{type:'json'}});
const {imageType}=await import('../src/artwork-route.js');
for(const path of ['/tokens.css','/wallet-catalog.css','/token-artwork.css','/token-artwork.js']){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200);assert.equal(await response.text(),await readFile(new URL('../public'+path,import.meta.url),'utf8'),path+' differs from this commit');
}
const imageSamples=new Map();
for(const path of ['/tokens','/tokens?q=USDC&network=base','/tokens/usdc','/tokens/usdc/base','/tokens/usdc/solana','/tokens/usdt/tron','/networks/base/tokens','/networks/base','/networks/choose-token-network?token=usdc&network=base']){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200);const html=await response.text();
 const matches=[...html.matchAll(new RegExp('src="(/token-artwork/'+artwork.version+'/[a-f0-9]{32})"','g'))];
 assert.ok(matches.length,path+' is missing current token artwork');
 assert.ok(html.includes('/token-artwork.css')&&html.includes('/token-artwork.js'),path);
 if(['/tokens/usdc/base','/tokens/usdc/solana','/tokens/usdt/tron'].includes(path))imageSamples.set(matches[0][1],true);
}
for(const network of Object.values(tokens.networks)){
 const row=network.featured.find(a=>a.artwork);
 if(row&&!imageSamples.has(row.artwork))imageSamples.set(row.artwork,false);
}
let actualImages=0,fallbacks=0;
for(const [path,required]of imageSamples){
 const response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,path);const kind=response.headers.get('X-Oath-Artwork');
 assert.ok(['image','fallback'].includes(kind),path+' unrecognized image response');
 const bytes=new Uint8Array(await response.arrayBuffer());assert.equal(imageType(bytes),response.headers.get('Content-Type'),path);
 if(required)assert.equal(kind,'image',path+' priority artwork is unavailable');
 if(kind==='image')actualImages++;else fallbacks++;
}
assert.equal((await fetch('https://oathwallet.org/token-artwork/unknown',{signal:AbortSignal.timeout(20000)})).status,404);
console.log(`Verified artwork version ${artwork.version}: ${artwork.entries} identity matches; ${actualImages} live image samples, ${fallbacks} working fallbacks; all token surfaces and priority stablecoin images.`);

// Check the compact browse index on every network without fetching every token.
const directoryChecks=[{path:'/tokens',data:'directory',pages:tokens.pages,total:tokens.coinCount},...Object.values(tokens.networks).map(n=>({path:'/networks/'+n.slug+'/tokens',data:'networks/'+n.slug,pages:n.pages,total:n.count}))];
for(let offset=0;offset<directoryChecks.length;offset+=5)await Promise.all(directoryChecks.slice(offset,offset+5).map(async directory=>{
 const response=await fetch('https://oathwallet.org'+directory.path,{signal:AbortSignal.timeout(20000)});assert.equal(response.status,200);
 const html=await response.text(),index=JSON.parse(await readFile(new URL('../public'+tokens.prefix+'/'+directory.data+'/index.json',import.meta.url),'utf8'));
 const navigation=html.match(/<nav aria-label="All catalog pages">(.*?)<\/nav>/s)?.[1];
 if(directory.pages>1){
  assert.ok(navigation,directory.path+' missing page navigation');
  assert.equal((navigation.match(/<a href=/g)||[]).length,directory.pages);
  for(const p of index){
   assert.ok(navigation.includes(`href="${directory.path+(p.page>1?'?page='+p.page:'')}"`),directory.path+' page '+p.page);
   assert.ok(navigation.includes(escapeHTML(p.first)+' – '+escapeHTML(p.last)),directory.path+' name range');
  }
 }else assert.equal(navigation,undefined);
 const page=JSON.parse(html.match(/<script type="application\/ld\+json">(.*?)<\/script>/s)[1])['@graph'][0];
 assert.equal(page['@type'],'CollectionPage');assert.equal(page.mainEntity.numberOfItems,directory.total);
 assert.equal(page.mainEntity.itemListElement.length,Math.min(50,directory.total));
}));
console.log(`Verified direct page browsing and collection metadata for all ${directoryChecks.length} catalog directories.`);

const {networks:guides}=(await import('../content/networks.json',{with:{type:'json'}})).default;
for(let start=0;start<guides.length;start+=5){
 await Promise.all(guides.slice(start,start+5).map(async guide=>{
  const path='/networks/'+guide.slug,url='https://oathwallet.org'+path;
  const response=await fetch(url,{signal:AbortSignal.timeout(20000)});
  assert.equal(response.status,200,path);
  const html=await response.text();
  assert.ok(html.includes('<h1>'+escapeHTML(guide.name)+'</h1>')&&html.includes('href="/wallet-catalog.css"'),path);
  assert.ok(html.includes('rel="canonical" href="'+url+'"')&&html.includes('id="receive"'),path);
  const nativeAt=html.indexOf('class="native-asset-row"');
  if(tokens.networks[guide.id]){
   assert.ok(nativeAt>=0&&nativeAt<html.indexOf('class="token-row"')&&html.includes('href="'+path+'/tokens"'),path+' native asset and token catalog');
  }else assert.equal(nativeAt,-1,path+' native-only guide');
 }));
}
console.log('Verified redesigned guide, receiving section and token availability on all '+guides.length+' networks.');

await verifyIndexingPolicy();

// Compatibility findings and downloads must be the accepted edition in this commit.
const {default:compatibility}=await import('../content/compatibility/catalog.json',{with:{type:'json'}});
for(const page of compatibility.pages){
 const url='https://oathwallet.org'+page.path,response=await fetch(url,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,url);const html=stripCloudflareLabyrinth(await response.text());
 const local=await readFile(new URL('../public'+page.path+'.html',import.meta.url),'utf8');
 assert.equal(html.match(/<main\b[\s\S]*?<\/main>/)?.[0],local.match(/<main\b[\s\S]*?<\/main>/)?.[0],url+' compatibility content differs from commit');
 assert.ok(html.includes(`<link rel="canonical" href="${url}">`));
 assert.doesNotMatch(html.match(/<main\b[\s\S]*?<\/main>/)?.[0]||'',/<(?:input|textarea|iframe)\b/i);
 const doc=documents.find(d=>d.url===url),md=await fetch(doc.markdown_url,{signal:AbortSignal.timeout(20000)});
 assert.equal(md.status,200);assert.equal(await md.text(),await documentMarkdown(doc,{},new Response(await readFile(new URL('../public'+doc.file,import.meta.url)))));
}
for(const edition of compatibility.editions)for(const extension of ['json','csv']){
 const path=`/compatibility/${edition}.${extension}`,response=await fetch('https://oathwallet.org'+path,{signal:AbortSignal.timeout(20000)});
 assert.equal(response.status,200,path);assert.ok(response.headers.get('Link').includes(`/compatibility/${edition}>; rel="canonical"`));
 assert.equal(await response.text(),await readFile(new URL('../public'+path,import.meta.url),'utf8'),path+' differs from accepted edition');
}
console.log(`Verified ${compatibility.pages.length} Compatibility Lab pages and ${compatibility.editions.length} accepted editions, including exact HTML, Markdown, JSON and CSV.`);

await verifySearchRelease();
