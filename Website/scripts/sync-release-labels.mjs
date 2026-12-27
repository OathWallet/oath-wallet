// Keep current page templates in step with the published source identity.
// Dated compatibility editions, reviews and app captures retain their evidence.
import {readFile,writeFile} from 'node:fs/promises';
import release from '../content/published-source-release.json' with {type:'json'};
import evidence from '../content/release-evidence.json' with {type:'json'};
import guideSlugs from '../content/current-guide-slugs.json' with {type:'json'};
import compatibility from '../content/compatibility/catalog.json' with {type:'json'};

const root=new URL('../public/',import.meta.url);
const data=JSON.parse(await readFile(new URL('oath-data.json',root),'utf8'));
const securityMarkdown=await readFile(new URL('security.md',root),'utf8');
const prior=securityMarkdown.match(/(\d+\.\d+\.\d+) \((\d+)\)/)
 ??data.security.reviewed_source_version.match(/^(\d+\.\d+\.\d+) \((\d+)\)$/);
if(!prior)throw Error('Current source label must identify a version and build');
const [,previousVersion,previousBuild]=prior;
const previousCommit=securityMarkdown.match(/github\.com\/OathWallet\/oath-wallet\/blob\/([a-f0-9]{40})\//)?.[1]
 ??data.security.reviewed_source_commit;
const date=release.checked_on,stamp=date+'T00:00:00Z';
const longDate=new Date(stamp).toLocaleDateString('en-US',{month:'long',day:'numeric',year:'numeric',timeZone:'UTC'});
const shortDate=new Date(stamp).toLocaleDateString('en-GB',{month:'long',day:'numeric',year:'numeric',timeZone:'UTC'});
const sourceURL='https://github.com/OathWallet/oath-wallet';
const replace=text=>text.replaceAll(previousVersion,release.version)
 .replaceAll('build'+previousBuild,'build'+release.build)
 .replaceAll('Build '+previousBuild,'Build '+release.build)
 .replaceAll('build '+previousBuild,'build '+release.build)
 .replaceAll('('+previousBuild+')','('+release.build+')')
 .replaceAll(previousCommit,release.source_commit)
 .replace(/\/compatibility\/\d{4}-\d{2}-\d{2}-build\d+(?=[#"<)\s])/g,'/compatibility/'+compatibility.latest);

for(const name of ['index','features','about','privacy','security','support','terms']){
 for(const ext of ['html','md']){
 const file=new URL(name+'.'+ext,root);let html=replace(await readFile(file,'utf8'));
 if(name==='security'){
  html=html.replace(/(?:\d{1,2} [A-Z][a-z]+ \d{4}|[A-Z][a-z]+ \d{1,2}, \d{4})(?= against (?:Oath Wallet )?)/g,shortDate);
  html=html.replace(/Release verification · \d{1,2} [A-Z][a-z]+ \d{4}/g, "Release verification · "+shortDate);
  html=html.replace(/const FILES = (\[[\s\S]*?\]);/,()=> 'const FILES = '+JSON.stringify(evidence.files)+';');
  html=html.replace(/an? unsigned generic iOS Debug build/g,'unsigned generic iOS Debug and Release builds');
 }
 if(name==='about')html=html.replace(/source references were checked on [A-Z][a-z]+ \d{1,2}, \d{4}/g,'source references were checked on '+longDate);
 await writeFile(file,html);
 }
}

const currentArticles=new Set([...guideSlugs,'open-source-wallets-verifiable-builds']);
for(const slug of currentArticles){
 for(const ext of ['html','md']){
  const file=new URL('articles/'+slug+'.'+ext,root);let text=replace(await readFile(file,'utf8'));
  text=text.replace(/(References updated |Source references updated |· Updated |class="eyebrow">Updated )[A-Z][a-z]+ \d{1,2}, \d{4}/g,'$1'+longDate)
   .replace(/Reviewed against Oath ([\d.]+) \((\d+)\) on [A-Z][a-z]+ \d{1,2}, \d{4}/g,'Reviewed against Oath $1 ($2) on '+longDate)
   .replace(/("dateModified"\s*:\s*")[^"]+"/g,'$1'+stamp+'"')
   .replace(/^(Updated: )\d{4}-\d{2}-\d{2}[^\n]*/m,'$1'+stamp);
  await writeFile(file,text);
 }
}

for(const item of data.articles){
 if(!currentArticles.has(new URL(item.url).pathname.split('/').at(-1)))continue;
 item.title=replace(item.title);item.excerpt=replace(item.excerpt);item.updated_at=stamp;
}
for(const item of data.faq)item.a=replace(item.a);
Object.assign(data.security,{
 reviewed_source_version:`${release.version} (${release.build})`,
 reviewed_source_commit:release.source_commit,reviewed_on:date,
 source:sourceURL+'/blob/'+release.source_commit+'/README.md',
 technical_examples_scope:`Six source excerpts verified against ${release.version} (${release.build}) on ${date}.`,
 page_updated_on:date,release_record:release.release_url,release_source_commit:release.source_commit
});
Object.assign(data.security.source_correspondence,{
 confirmed_on:date,statement:`The public source tag identifies version ${release.version}, build ${release.build}.`,
 source_verification:sourceURL+'/releases/download/'+release.source_tag+'/'+release.version+'-source.json'
});
await writeFile(new URL('oath-data.json',root),JSON.stringify(data,null,2)+'\n');
console.log(`Synchronized current page templates and ${currentArticles.size} guides with Oath ${release.version} (${release.build}).`);
