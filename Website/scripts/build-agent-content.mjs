import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {documents,documentText,guide,documentIndex,currentStatus,statusText} from '../src/agent-content.js';
import {publicOrigins,publicSearchRobots} from '../src/search-crawlers.js';
import providers from '../content/ai-providers.json' with {type:'json'};
import {renderMarkdown,escape} from './markdown.mjs';
import {buildSiteChrome} from './build-help-chrome.mjs';
const root=new URL('../public/',import.meta.url);
const read=p=>readFile(new URL(p,root),'utf8');
const write=(p,s)=>writeFile(new URL(p,root),s);
const env={ASSETS:{async fetch(req){try{return new Response(await read('.'+new URL(req.url).pathname));}catch{return new Response(null,{status:404});}}}};
const template=await readFile(new URL('../content/ai-guide.md',import.meta.url),'utf8');
const providerText=`Provider documentation reviewed ${providers.reviewed_on}.\n\n`+providers.providers.map(p=>`- [${p.name}](${p.documentation}): ${Object.entries(p.agents).map(([name,role])=>`${name} (${role})`).join('; ')||p.note}`).join('\n');
const releaseGuide=`Current release: Oath Wallet ${currentStatus.version}, build ${currentStatus.build}.

- [Release notes and source](${currentStatus.published_source.release_url}).
- [App Store availability](${currentStatus.app_store.url}).
- [Machine-readable release metadata](https://oathwallet.org/release-status.json).
- [Published security review](${currentStatus.review.url}).

Review scope: ${currentStatus.review.kind}. ${currentStatus.review.limitations}

Historical screenshots illustrate workflows and retain their capture dates. Storefront availability is shown by the App Store; the website release label does not assert approval or binary correspondence.
`;
const ai=template.replace('{{release_status}}',releaseGuide).replace('{{providers}}',providerText);
await write('ai.md',ai);
const chrome=await buildSiteChrome();
const aiDoc=documents.find(d=>d.url==='https://oathwallet.org/ai');
await write('ai.html',`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escape(aiDoc.title)}</title><meta name="description" content="${escape(aiDoc.summary)}"><link rel="canonical" href="${aiDoc.url}"><link rel="alternate" type="text/markdown" href="${aiDoc.markdown_url}"><link rel="icon" href="/favicon.svg"><link rel="stylesheet" href="/site-chrome.css"><link rel="stylesheet" href="/ai.css"><script src="/site-chrome.js" defer></script><script type="application/ld+json">${JSON.stringify({'@context':'https://schema.org','@type':'WebPage',url:aiDoc.url,name:aiDoc.title,description:aiDoc.summary,inLanguage:'en',dateModified:aiDoc.updated_at}).replaceAll('<','\\u003c')}</script></head><body><a class="ai-skip" href="#main">Skip to content</a>${chrome.header}<main id="main" class="ai-guide">${renderMarkdown(ai)}</main>${chrome.footer}</body></html>\n`);
// Only the initial public invitation, topics and consent belong in this document.
const news=await read('news/index.html');
const plain=s=>s.replace(/<[^>]*>/g,'').replaceAll('&amp;','&').trim();
const intro=plain(news.match(/<p class="notes-intro">([\s\S]*?)<\/p>/)[1]);
const topics=[...news.matchAll(/<label><input type="checkbox"[^>]*>([^<]+)<\/label>/g)].map(m=>plain(m[1]));
if(topics.length!==4)throw Error('Review changed newsletter topic structure');
await write('news/index.md',`# Oath Notes — The Oath Wallet newsletter\n\n${intro}\n\n## Choose your topics\n\n${topics.map(t=>'- '+t).join('\n')}\n\n## Subscribe\n\nVisit [Oath Notes](https://news.oathwallet.org/) and enter your email address. Enable JavaScript to submit your subscription. By joining, you agree to receive Oath Notes by email. Unsubscribe anytime. [Privacy policy](https://oathwallet.org/privacy).\n\n[Oath Wallet](https://oathwallet.org/) · [Contact](mailto:care@oathwallet.org)\n`);
const newsDoc=documents.find(d=>d.kind==='newsletter');
if(!Number.isFinite(Date.parse(newsDoc?.updated_at)))throw Error('Newsletter modification date is missing');
await write('news/sitemap.xml',`<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>${newsDoc.url}</loc><lastmod>${escape(newsDoc.updated_at)}</lastmod></url></urlset>\n`);
if(new Set(documents.map(d=>d.url)).size!==documents.length)throw Error('Duplicate document');
const texts=await Promise.all(documents.map(d=>documentText(d,env)));
await mkdir(new URL('agent-bundles/',root),{recursive:true});
for(const origin of publicOrigins){
 const scope=origin===publicOrigins[0]?documents:documents.filter(d=>new URL(d.url).origin===origin);
 const content=`# Oath public editorial documentation\n\n${statusText()}\nThis bundle contains editorial and Help documents. Token catalog documents are paginated at https://oathwallet.org/tokens/documents.json.\n\n---\n\n`+scope.map(d=>texts[documents.indexOf(d)]).join('\n---\n\n');
 await write(origin===publicOrigins[0]?'llms-full.txt':'agent-bundles/'+new URL(origin).hostname.split('.')[0]+'.txt',content);
}
await write('llms.txt',guide(publicOrigins[0]));
await write('robots.txt',publicSearchRobots(publicOrigins[0]));
await write('ai-providers.json',JSON.stringify(providers,null,2)+'\n');
await write('agent-documents.json',JSON.stringify(documentIndex(),null,2)+'\n');
await write('release-status.json',JSON.stringify(currentStatus,null,2)+'\n');
const card=JSON.parse(await read('.well-known/mcp.json'));
card.version='2.0.0';card.documentationUrl='https://oathwallet.org/ai';
card.protocolVersions=['2026-07-28','2025-11-25','2025-06-18','2025-03-26'];
card.tools=[...new Set([...card.tools,'list_documents','read_document','get_release_status','get_security_review'])];
for(const path of ['.well-known/mcp.json','.well-known/mcp/server-card.json'])await write(path,JSON.stringify(card,null,2)+'\n');
console.log(`Generated ${documents.length} editorial documents and guides for ${publicOrigins.length} hosts.`);
