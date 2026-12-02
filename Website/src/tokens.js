import {assetHeading, chainMark, directoryHeading, escapeHTML, pairedMark, rowContents} from './catalog-ui.js';
export {escapeHTML} from './catalog-ui.js';
import {sharePreviewVersion} from './brand.js';
import {tokenAnswer} from './token-answers.js';
import {tokenPageTitle} from './token-titles.js';
import {tokenPageUpdated} from './token-dates.js';
import {tokenArtwork,stripTokenArtwork} from './token-artwork.js';
import {reviewedAssets, checkedIdentity, productIdentity, guidePreview} from './xstock-guides.js';
import {priorityHTML,priorityOverviewHTML,priorityUpdated,priorityDescription} from './seo-guidance.js';
import {transferPath, transferSlug, transferKey, transferURL, identifierLabel} from './transfer-preparation.js';
import manifest from './tokens-manifest.json' with {type:'json'};
import {searchFrontMatter, wantsMarkdown} from './agent-content.js';

const origin='https://oathwallet.org';
const download='https://apps.apple.com/us/app/oath-bitcoin-crypto-wallet/id6780187283';
const h=escapeHTML, count=n=>n.toLocaleString('en-US');
const networks=Object.values(manifest.networks);
const link=(url,label,cls='')=>`<a${cls?` class="${cls}"`:''} href="${h(url)}">${h(label)}</a>`;
const badge=id=>{const n=manifest.networks[id];return `<span class="token-badge"><img src="${h(n.icon)}" alt="" width="20" height="20">${h(n.name)}</span>`;};
const cache=new WeakMap();
export async function cachedTokens(request,env,ctx){
  const u=new URL(request.url);
  const eligible=ctx&&typeof caches!=='undefined'&&u.origin===origin&&request.method==='GET'&&!wantsMarkdown(request.headers.get('Accept')||'')&&/^\/(?:tokens(?:\/|$)|networks\/[^/]+\/tokens$)/.test(u.pathname)&&!u.pathname.includes('.')&&[...u.searchParams.keys()].every(k=>k==='page');
  if(!eligible)return handleTokens(request,env);
  const key=new Request(`${origin}/_token-cache/${manifest.version}${u.pathname}${u.search}`,{headers:{Accept:'text/html'}});
  try{const hit=await caches.default.match(key);if(hit)return hit;}catch{/* A cache outage must not prevent serving the accepted snapshot. */}
  const response=await handleTokens(request,env);
  if(response?.status===200&&response.headers.get('Content-Type')?.includes('text/html')&&!response.headers.has('X-Robots-Tag')){
    const saved=response.clone();saved.headers.set('Cache-Control','public, max-age=3600');
    ctx.waitUntil(caches.default.put(key,saved).catch(()=>{}));
  }
  return response;
}
async function data(env,path){
  // Cache accepted public data only. Keep at most 16 small shards plus one search
  // index per isolate; failed reads are never cached or presented as empty pages.
  let entries=cache.get(env.ASSETS);if(!entries){entries=new Map();cache.set(env.ASSETS,entries);}
  if(entries.has(path)){const value=entries.get(path);entries.delete(path);entries.set(path,value);return value;}
  const response=await env.ASSETS.fetch(new Request(origin+manifest.prefix+'/'+path));
  if(!response.ok)throw Error('Catalog unavailable');
  const value=await response.json();entries.set(path,value);
  while(entries.size>17)entries.delete(entries.keys().next().value);
  return value;
}
export async function coin(env,slug){
  const hash=new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(slug)));
  const shard=hash[0].toString(16).padStart(2,'0');
  const shardData=await data(env,`coins/${shard}.json`);
  return Object.hasOwn(shardData,slug)?shardData[slug]:undefined;
}
const sourceNote=()=>`<p class="token-source">Catalog snapshot ${h(manifest.source.date)} · Oath ${h(manifest.source.version)} (${manifest.source.build}). ${link(`https://github.com/OathWallet/oath-wallet/blob/${manifest.source.revision}/Packages/OathAnkr/Sources/OathAnkr/Resources/TokenDiscoverySeed.json`,'View the released catalog')}.</p>`;
const listingNote='<p class="token-notice">A catalog listing means an asset appears in Oath’s discovery source. It does not mean issuer verification, safety approval or individually tested sending. Availability depends on your account, app version and the token’s rules.</p>';
export function tokenRows(rows) {
  return `<ul class="token-list">${rows.map(a => {
    const ids = [...new Set(a.networks || [a.network])];
    const badges = ids.slice(0, 2).map(badge).join('') +
      (ids.length > 2 ? `<span class="token-badge">+${ids.length - 2}<span class="catalog-sr"> more networks</span></span>` : '');
    return `<li><a class="token-row" href="${h(a.path)}">${rowContents(tokenArtwork(a), a.name, [a.symbol,a.titleQualifier].filter(Boolean).join(' · '), '<span class="token-networks">'+badges+'</span>')}</a></li>`;
  }).join('')}</ul>`;
}

function networkChoices(c, reviewed) {
  const first = c.slug === 'usdt' ? 'tron' : c.slug === 'usdc' ? 'base' : '';
  const ordered = [...c.assets].sort((a, b) => Number(b.network === first) - Number(a.network === first));
  return `<section class="asset-choices"><h2>Choose a network</h2><p>Match the network selected by the sender.</p><ul class="token-list">${ordered.map(a => {
    const n = manifest.networks[a.network];
    const evidence = reviewed ? (checkedIdentity(reviewed,a) ? ' · Issuer identifier matched' : ' · Catalog record only') : '';
    return `<li><a class="token-row" href="${h(a.path)}">${rowContents(chainMark(n), n.name, [a.name,a.symbol,a.titleQualifier].filter(Boolean).join(' · ')+evidence)}</a></li>`;
  }).join('')}</ul></section>`;
}

function searchResults(index, q, filter) {
  const query = q.toLocaleLowerCase('en');
  const words = query.split(/\s+/);
  const matches = new Map();
  for (const [name,symbol,path,network,reference,coinID,artwork,detailQualifier] of index) {
    if (filter && network !== filter) continue;
    const fields = [name,symbol,reference,coinID].map(v => v.toLocaleLowerCase('en'));
    if (!words.every(w => fields.some(v => v.includes(w)))) continue;
    const key = filter ? path : coinID;
    const exact = fields.includes(query);
    if (matches.has(key)) matches.get(key).exact ||= exact;
    else matches.set(key,{name,symbol,path,artwork,titleQualifier:detailQualifier,networks:filter?[network]:[],exact});
  }
  // An identifier can match just one deployment of a multi-network asset.
  // Expand only the matching assets to their canonical overview and full network list.
  if (!filter && matches.size) {
    for (const [name,symbol,path,network,,coinID,artwork,detailQualifier,overviewQualifier] of index) {
      const asset = matches.get(coinID);
      if (!asset) continue;
      if (!asset.networks.length) Object.assign(asset,{name,symbol,path,titleQualifier:detailQualifier});
      else {
        asset.path = path.slice(0,path.lastIndexOf('/'));
        asset.titleQualifier = overviewQualifier;
      }
      asset.artwork ||= artwork;
      if (!asset.networks.includes(network)) asset.networks.push(network);
    }
  }
  return [...matches.values()].sort((a,b) =>
    Number(b.exact)-Number(a.exact) || a.name.localeCompare(b.name,'en') || a.path.localeCompare(b.path,'en'));
}
function pager(path,page,total,query=''){
  const href=p=>path+((p>1||query)?'?'+[query,p>1?'page='+p:''].filter(Boolean).join('&'):'');
  return `<nav class="token-pagination" aria-label="Pagination">${page>2?link(href(1),'First'):''}${page>1?link(href(page-1),'Previous','token-button'):''}<span>Page ${page} of ${total}</span>${page<total?link(href(page+1),'Next','token-button'):''}${page<total-1?link(href(total),'Last'):''}</nav>`;
}
function directoryIndex(path,pages){
  if(pages.length<2)return '';
  return `<details class="token-page-index"><summary>Browse all ${count(pages.length)} catalog pages</summary><p>Entries are sorted by name. Choose a page using its first and last token names.</p><nav aria-label="All catalog pages"><ol>${pages.map(p=>`<li><a href="${h(path+(p.page>1?'?page='+p.page:''))}"><strong>Page ${p.page}</strong><span>${h(p.first)} – ${h(p.last)}</span></a></li>`).join('')}</ol></nav></details>`;
}
function form(q='',network=''){
  return `<form class="token-search" action="/tokens" method="get" role="search"><div><label for="token-query">Find a token</label><input id="token-query" name="q" type="search" maxlength="160" value="${h(q)}" placeholder="Name, symbol or full token identifier"></div><div><label for="token-network">Network</label><select id="token-network" name="network"><option value="">All networks</option>${networks.map(n=>`<option value="${h(n.id)}"${network===n.id?' selected':''}>${h(n.name)} (${count(n.count)})</option>`).join('')}</select></div><button class="token-button" type="submit">Search</button>${q?link(network?'/networks/'+manifest.networks[network].slug+'/tokens':'/tokens','Clear search'):''}</form>`;
}
function priorityText(c,a,n){
  if(!['tether','usd-coin'].includes(c.coinID))return '';
  const name=c.coinID==='tether'?'USDT':'USDC';
  const specific=a.network==='tron'?`For ${name} on TRON, select the TRON network (often labelled TRC-20 by exchanges). Sending ERC-20 ${name} to this receiving flow is not the same transfer. TRON’s bandwidth and energy requirements can result in a TRX charge.`:a.network==='base'?`For ${name} on Base, the sender must withdraw on Base. An Ethereum address can look identical, but an Ethereum mainnet transfer does not arrive on Base. Keep ETH on Base for a later token transfer.`:a.network==='solana'?`For ${name} on Solana, select Solana at the sending service and compare the mint below. SOL is used for transaction fees and, where required, token-account creation. An EVM address is not a Solana receiving address.`:`Select ${n.name} on both sides of the transfer. ${name} on a different network may use a different contract, mint or issuer. A transfer does not bridge funds automatically.`;
  const issuer=c.coinID==='tether'?['https://tether.to/en/supported-protocols/','Tether supported protocols']:['https://developers.circle.com/stablecoins/usdc-contract-addresses','Circle USDC contract addresses'];
  return `<section><h2>Choose the right ${name} network</h2><p>${h(specific)}</p><p>Compare the exact identifier with the sending service and the issuer’s current information. The catalog’s grouping is not proof that every version is directly issued or redeemable by the issuer. Wrapped and bridged assets have their own issuer or bridge risks.</p><p>${link(issuer[0],issuer[1])}</p></section>`;
}
export function detailContent(c,a,{md=false}={}){
  const n=manifest.networks[a.network];
  const title=`${a.name} (${a.symbol}) on ${n.name}`;
  const fee=n.symbol;
  const related=c.assets.filter(x=>x.path!==a.path);
  const reviewed = reviewedAssets[c.coinID];
  const identity = productIdentity(c,a,h);
  const answer = tokenAnswer(a);
  const opening = answer ? `<section><h2>${h(answer.heading)}</h2><p>${h(answer.answer)}</p>
    <p>${h(identifierLabel(a.network))} · <code dir="ltr">${h(a.reference)}</code></p>
    <p>${h(answer.receiving)}</p><p>${answer.sources.map(source=>link(source.url,source.label)).join(' · ')}</p></section>` : '';
  const receiveSteps = answer?.receiveSteps || [
    'Open Oath, select your wallet and open Receive.',
    `Choose ${n.name} and find ${a.name} (${a.symbol}). Match the full identifier on this page; symbols can be shared by unrelated assets.`,
    'Use the receiving address or QR code shown in the app. Confirm the exact network with the sender and include any required memo or tag.',
    'Check that the sender and your account support this token before transferring. For a first transfer, start with a small amount.'
  ];
  const needsReview = reviewed && !checkedIdentity(reviewed,a);
  // Human readers can bookmark the resulting GET URL. Markdown readers get the same deep link.
  const prepare = md ? link(transferURL(a),'Prepare a transfer') :
    `<form method="get" action="${transferPath}#prepare-transfer"><input type="hidden" name="token" value="${h(transferSlug(a))}"><input type="hidden" name="network" value="${h(transferKey(a))}"><button class="token-button" type="submit">Prepare a transfer</button></form>`;
  const content=`${assetHeading(pairedMark(a,n),a.symbol+' on '+n.name,a.name+' · Fee asset: '+fee)}
  ${needsReview ? identity : ''}
  <div class="wallet-split">
<div class="wallet-reading">${opening}${priorityOverviewHTML(a.path)}<section><h2>Receive ${h(a.symbol)} on ${h(n.name)}</h2><ol>${receiveSteps.map(step=>'<li>'+h(step)+'</li>').join('')}</ol><p>${h(n.receive)}</p></section>
  <section><h2>Sending and fees</h2><p>${h(n.send)}</p><p>The network’s fee asset is ${h(fee)}. Receiving an ordinary transfer does not mean you can send it without a fee balance. Account activation, reserves, storage or token-account creation can add requirements.</p><p>Select the exact asset in Oath, choose Send if available, and review the destination, amount and final fee. Token-specific restrictions, missing metadata or unsupported token extensions can prevent a transfer; catalog presence alone is not a sending test.</p></section></div>
<aside><section class="token-identity"><h2>Check the identity</h2><dl><div><dt>Asset</dt><dd>${h(a.name)} (${h(a.symbol)})</dd></div><div><dt>Network</dt><dd>${link('/networks/'+n.slug,n.name)}${n.chainId?' · Chain ID '+n.chainId:''}</dd></div><div><dt>${identifierLabel(a.network)}</dt><dd><code dir="ltr">${h(a.reference)}</code></dd></div>${a.decimals!=null&&a.network!=='xrpl'?`<div><dt>Catalog decimals</dt><dd>${a.decimals}</dd></div>`:''}<div><dt>Catalog asset ID</dt><dd><code>${h(c.coinID)}</code></dd></div></dl><p><strong>This token identifier is not your receiving address.</strong> Copy your personal address from Receive in Oath. Never send funds to the contract, mint or issuer shown here.</p></section></aside></div>
  ${needsReview ? '' : identity}
  <section class="token-preparation"><h2>Before you transfer</h2><p>Open the transfer checklist with this exact token and network selected. Check its identifier, receiving steps and fee requirements before using the sending service.</p>${prepare}</section>
  ${priorityText(c,a,n)}
  <section><h2>What this listing covers</h2><p>This entry is discoverable on ${h(n.name)} in the released catalog. Oath provides the network’s receive and supported-asset transfer flows. WalletConnect ${n.walletConnect?'is available for compatible '+h(n.name)+' requests; it does not guarantee a dApp supports this token.':'is not listed as available for this network in this guide.'}</p><p>Check issuer restrictions before using an asset. A token can be paused, frozen, transfer-restricted or subject to eligibility requirements. Bridged and wrapped tokens remain separate assets; a familiar name or symbol does not establish backing or redemption rights.</p>${listingNote}</section>
  ${priorityHTML(a.path)}
  ${related.length?`<section><h2>Other networks in this asset group</h2><p>Grouped by the catalog asset ID, not by symbol. Compare each network’s exact identifier.</p>${tokenRows(related)}</section>`:''}
  <section><h2>Continue exploring</h2><p>${link('/networks/'+n.slug+'/tokens','All '+n.name+' tokens')} · ${link('/networks/'+n.slug,n.name+' network guide')} · ${link('https://www.coingecko.com/en/coins/'+encodeURIComponent(c.coinID),'Catalog provider asset record')}</p><h3>More on ${h(n.name)}</h3>${tokenRows(n.featured.filter(x=>x.path!==a.path).slice(0,4))}</section>${link(download,'Get Oath for iPhone','token-button')}${sourceNote()}`;
  return {title:tokenPageTitle(a,n),updated:answer?.updated,description:answer?.description||`${a.name} (${a.symbol}) on ${n.name}: exact token identity, Oath receiving steps, ${fee} fee requirements and transfer limitations. Compare networks before sending.`,heading:title,content,about:{'@type':'Thing','@id':origin+a.path+'#asset',name:title,identifier:{'@type':'PropertyValue',propertyID:n.id,value:a.reference}}};
}
function markdown(html){return stripTokenArtwork(html).replace(/<img\b[^>]*src="([^"]*)"[^>]*alt="([^"]*)"[^>]*>/g,(_,u,a)=>a?`![${a}](${u.startsWith('/')?origin:''}${u})`:'').replace(/<a\b[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/g,(_,u,t)=>`[${t.replace(/<[^>]*>/g,'')}](${u.startsWith('/')?origin:''}${u})`).replace(/<h([1-6])[^>]*>([\s\S]*?)<\/h\1>/g,(_,n,t)=>'\n\n'+'#'.repeat(+n)+' '+t+'\n\n').replace(/<li>/g,'\n- ').replace(/<\/(?:p|section|div|dl|dd|header|form|nav)>/g,'\n\n').replace(/<dt>/g,'\n').replace(/<\/dt>/g,': ').replace(/<[^>]+>/g,'').replace(/&(?:amp|lt|gt|quot|#39);/g,s=>({'&amp;':'&','&lt;':'<','&gt;':'>','&quot;':'"','&#39;':"'"}[s])).replace(/\n{3,}/g,'\n\n').trim();}
async function pageResponse(request,env,model,path,{status=200,privateCache=false,md=false,crumbs=[]}={}){
  const canonical=origin+path;
  model={...model,description:priorityDescription(path)||model.description};
  const headers={'Content-Type':md?'text/markdown; charset=utf-8':'text/html; charset=utf-8','Cache-Control':privateCache||status!==200?'no-store':'public, max-age=300, stale-while-revalidate=3600','Vary':'Accept','X-Content-Type-Options':'nosniff','Link':`<${canonical}>; rel="canonical"`};
  headers['X-Oath-Catalog-Version']=manifest.version;
  const updated=status===200?tokenPageUpdated(manifest.source.updated,model.updated,priorityUpdated(path)):undefined;
  if (md) {
    headers['Access-Control-Allow-Origin'] = '*';
    const discovery = status === 200 && !privateCache ? searchFrontMatter(origin) : '';
    const body = request.method === 'HEAD' ? null : `${discovery}Canonical: ${canonical}\n${updated?'Updated: '+updated+'\n':''}\n${markdown(model.content)}\n`;
    return new Response(body, {status, headers});
  }
  const chrome=await data(env,'chrome.json');
  const trail=[['/', 'Home'],['/tokens','Tokens'],...crumbs];
  const schema={'@context':'https://schema.org','@graph':[{'@type':model.items?'CollectionPage':'WebPage','@id':canonical,url:canonical,name:model.title,description:model.description,inLanguage:'en',...(updated?{dateModified:updated}:{}),isPartOf:{'@id':origin+'/#site'},...(model.about?{about:model.about}:{}),...(model.items?{mainEntity:{'@type':'ItemList',numberOfItems:model.total,itemListElement:model.items.map((a,i)=>({'@type':'ListItem',position:(model.offset||0)+i+1,name:a.name+' ('+a.symbol+')',url:origin+a.path}))}}:{})},{'@type':'BreadcrumbList',itemListElement:trail.map(([p,name],i)=>({'@type':'ListItem',position:i+1,name,item:origin+p}))}]};
  const mdpath=path.split('?')[0]+'.md'+(path.includes('?')?'?'+path.split('?')[1]:'');
  headers.Link+=`, <${origin+mdpath}>; rel="alternate"; type="text/markdown"`;
  const html=`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${h(model.title)}</title><meta name="description" content="${h(model.description)}"><meta name="robots" content="index,follow"><link rel="canonical" href="${h(canonical)}"><meta property="og:title" content="${h(model.title)}"><meta property="og:description" content="${h(model.description)}"><meta property="og:url" content="${h(canonical)}"><meta property="og:type" content="website"><meta property="og:site_name" content="Oath Wallet"><meta property="og:image" content="${origin}${guidePreview(path)||'/og/home.png'}?v=${sharePreviewVersion}"><meta name="twitter:card" content="summary_large_image"><meta name="twitter:title" content="${h(model.title)}"><link rel="icon" href="/favicon.ico"><link rel="stylesheet" href="/site-chrome.css"><link rel="stylesheet" href="/tokens.css"><link rel="stylesheet" href="/token-artwork.css"><script src="/token-artwork.js" defer></script><link rel="stylesheet" href="/seo-guidance.css"><link rel="stylesheet" href="/wallet-catalog.css"><script src="/site-chrome.js" defer></script><script type="application/ld+json">${JSON.stringify(schema).replace(/</g,'\\u003c')}</script></head><body><a class="token-skip" href="#main">Skip to content</a>${chrome.header}<main id="main" class="token-main wallet-catalog" tabindex="-1"><nav class="token-breadcrumbs" aria-label="Breadcrumb">${trail.map(([p,t])=>link(p,t)).join('<span aria-hidden="true">/</span>')}</nav>${model.content}</main>${chrome.footer}</body></html>`;
  return new Response(request.method==='HEAD'?null:html,{status,headers});
}
export async function handleTokens(request,env){
  const u=new URL(request.url);
  if(!/^\/tokens(?:\/|$|\.(?:md|html)$)/.test(u.pathname)&&!/^\/networks\/[^/]+\/tokens(?:[/.]|$)/.test(u.pathname)&&!u.pathname.startsWith('/token-data/'))return null;
  if(!['GET','HEAD'].includes(request.method))return new Response(null,{status:405,headers:{Allow:'GET, HEAD','Cache-Control':'no-store'}});
  if(u.pathname.startsWith('/token-data/')){const r=await env.ASSETS.fetch(request);const headers=new Headers(r.headers);headers.set('Cache-Control',r.ok?'public, max-age=31536000, immutable':'no-store');return new Response(request.method==='HEAD'?null:r.body,{status:r.status,headers});}
  const explicitMD=u.pathname.endsWith('.md'), md=explicitMD||wantsMarkdown(request.headers.get('Accept')||'');
  let path=u.pathname.replace(/\.md$/,'');
  const redirect=target=>new Response(null,{status:308,headers:{Location:origin+target,'Cache-Control':u.searchParams.has('q')?'no-store':'public, max-age=300'}});
  const address=(p,params=u.searchParams)=>p+(explicitMD?'.md':'')+(params.size?'?'+params:'');
  const routeParams=['page','q','network'];
  const failure=status=>pageResponse(request,env,{title:status===404?'Token page not found | Oath':'Catalog temporarily unavailable | Oath',description:'Browse Oath’s released token catalog.',content:`<header class="token-hero"><h1>${status===404?'This token page is unavailable.':'Please try again shortly.'}</h1><p>${status===404?'The requested identity or page is not in the published catalog.':'The published catalog could not be loaded.'}</p>${link('/tokens','Browse tokens')}</header>`},path,{status,privateCache:true,md});
  try{
    if(path.endsWith('/')||path.endsWith('.html'))return redirect(address(path.replace(/\/$/,'').replace(/\.html$/,'')));
    // Ambiguous filters must not render or populate a separate cache entry.
    if(routeParams.some(key=>u.searchParams.getAll(key).length>1))return failure(404);
    const rawpage=u.searchParams.get('page')||'1';
    if(!/^[1-9][0-9]{0,5}$/.test(rawpage))return failure(404);
    const page=Number(rawpage);
    if(path==='/tokens/documents.json'){
      if(page>manifest.documentPages)return failure(404);
      const body=await data(env,`documents/${page}.json`);
      return new Response(request.method==='HEAD'?null:JSON.stringify(body),{headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'public, max-age=300','Access-Control-Allow-Origin':'*'}});
    }
    const match=/^\/networks\/([a-z0-9-]+)\/tokens$/.exec(path);
    if(path==='/tokens'||match){
      const network=match?networks.find(n=>n.slug===match[1]):null;
      if(match&&!network)return failure(404);
      const q=(u.searchParams.get('q')||'').trim();
      const filter=u.searchParams.get('network')||network?.id||'';
      if(q.length>160 || (filter&&!Object.hasOwn(manifest.networks,filter)))return failure(404);
      const target=filter?'/networks/'+manifest.networks[filter].slug+'/tokens':'/tokens';
      const params=new URLSearchParams(u.searchParams);
      for(const key of routeParams)params.delete(key);
      if(q)params.set('q',q);
      if(page>1)params.set('page',String(page));
      // Use one network address for both search and browsing; retain tracking
      // parameters and the explicitly requested representation when redirecting.
      if(path!==target||params.toString()!==u.searchParams.toString())return redirect(address(target,params));
      let rows,total,pages;
      if(q){
        const matches=searchResults(await data(env,'search.json'),q,filter);
        total=matches.length;pages=Math.max(1,Math.ceil(total/50));
        rows=matches.slice((page-1)*50,page*50);
      }else{total=network?.count||manifest.coinCount;pages=network?.pages||manifest.pages;if(page<=pages)rows=await data(env,network?`networks/${network.slug}/${page}.json`:`directory/${page}.json`);}
      if(page>pages)return failure(404);
      const query=q?new URLSearchParams({q}).toString():'';
      const canonical=path+(page>1?'?page='+page:'');
      const title=network?`${network.name} tokens`:'Tokens';
      const summary=network?`Browse ${count(total)} ${network.name} token entries from Oath’s released catalog, with exact identifiers and network fee guidance.`:`Explore ${count(manifest.coinCount)} assets and ${count(manifest.count)} token/network entries across ${networks.length} networks in Oath’s released catalog.`;
      const description=summary+(pages>1?` Page ${page} of ${pages}: entries ${count((page-1)*50+1)}–${count(Math.min(page*50,total))}.`:'');
      const browse=!q&&page===1&&pages>1?directoryIndex(path,await data(env,network?`networks/${network.slug}/index.json`:'directory/index.json')):'';
      let shortcuts='';
      if (!network && !q && page===1) {
        shortcuts='<nav class="token-priority" aria-label="Popular token guides">'+manifest.shortcuts.map(c=>
          `<a href="${h(c.path)}">${tokenArtwork(c,26,true)}<strong>${h(c.symbol)}</strong></a>`).join('')+'</nav>';
      }
      const subtitle=network?`Native coin: ${network.symbol} · ${count(network.count)} token entries`:
        `${count(manifest.coinCount)} assets across ${networks.length} networks`;
      const content=directoryHeading(title,subtitle,'Tokens',network?chainMark(network,54):'')+
        form(q,filter)+shortcuts+
        `<section class="wallet-results" aria-labelledby="results"><h2 id="results">${q?'Results for “'+h(q)+'”':network?'Tokens on '+h(network.name):'All tokens'} <small>${count(total)}</small></h2>${network?link('/networks/'+network.slug,network.symbol+' native coin and network guide'):''}
        ${total?tokenRows(rows):'<p class="catalog-empty">No entries match this search. Try a different name, symbol or full identifier.</p>'}
        ${pager(path,page,pages,query)}</section>${browse}${listingNote}${sourceNote()}`;
      return pageResponse(request,env,{title:`${q?'Token search':network?network.name+' token catalog':'Crypto token catalog'}${page>1?' · Page '+page:''} | Oath`,description,content,items:q?undefined:rows,total,offset:(page-1)*50},canonical,{md,privateCache:!!q,crumbs:network?[[path,network.name+' tokens']]:[]});
    }
    const parts=/^\/tokens\/([a-z0-9-]+)(?:\/([a-z0-9-]+))?$/.exec(path);
    if(!parts)return failure(404);
    const c=await coin(env,parts[1]);if(!c)return failure(404);
    const a=parts[2]?c.assets.find(a=>a.path===path):null;
    if(parts[2]&&!a)return failure(404);
    const params=new URLSearchParams(u.searchParams);
    for(const key of routeParams)params.delete(key);
    const target=!parts[2]&&c.assets.length===1?c.assets[0].path:path;
    if(target!==path||params.toString()!==u.searchParams.toString())return redirect(address(target,params));
    if(a){
      const networkName = manifest.networks[a.network].name;
      const crumbs = c.assets.length > 1
        ? [['/tokens/'+c.slug,c.name],[path,networkName]]
        : [[path,a.name+' on '+networkName]];
      return pageResponse(request,env,detailContent(c,a,{md}),path,{md,crumbs});
    }
    const reviewed = reviewedAssets[c.coinID];
    const description=reviewed ? `Identify ${reviewed.symbol}, the ${reviewed.name} tracker certificate. Compare its issuer, underlying ticker ${reviewed.underlying} and exact token identifiers across ${c.assets.length} networks.` : `Compare ${c.name} (${c.symbol}) on ${c.assets.length} networks in Oath. Choose the exact network to check its token identifier, receiving steps and fee requirements.`;
    return pageResponse(request,env,{title:tokenPageTitle(c),description,content:`${assetHeading(tokenArtwork(c,64,true),c.name,c.symbol+' · '+new Set(c.assets.map(a=>a.network)).size+' networks')}
      ${reviewed?.overviewAnswer ? `<p>${h(reviewed.overviewAnswer)}</p>` : ''}
      <div class="wallet-split"><div>${networkChoices(c,reviewed)}</div><aside class="wallet-panel"><h2>Asset information</h2><dl><dt>Symbol</dt><dd>${h(c.symbol)}</dd><dt>Catalog asset ID</dt><dd><code>${h(c.coinID)}</code></dd></dl>${link(download,'Get Oath for iPhone','token-button')}</aside></div>
      ${productIdentity(c,null,h)}${priorityOverviewHTML(path)}${priorityHTML(path)}${listingNote}${sourceNote()}`},path,{md,crumbs:[[path,c.name]]});
  }catch{return new Response(request.method==='HEAD'?null:'The catalog is temporarily unavailable. Please try again shortly.',{status:503,headers:{'Content-Type':'text/plain; charset=utf-8','Cache-Control':'no-store','Retry-After':'60'}});}
}
