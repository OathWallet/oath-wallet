import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile,readdir} from 'node:fs/promises';
import release from '../content/published-source-release.json' with {type:'json'};
import evidence from '../content/release-evidence.json' with {type:'json'};
import features from '../content/features.json' with {type:'json'};
import guidance from '../content/priority-guidance.json' with {type:'json'};
import help from '../src/help/content.json' with {type:'json'};
import tokens from '../src/tokens-manifest.json' with {type:'json'};
import {currentStatus} from '../src/agent-content.js';

test('every current release identity agrees with the published version, build and revision',()=>{
  for(const item of [evidence,features,guidance,tokens.source,currentStatus,currentStatus.guide_source]){
    assert.equal(item.version,release.version);
    assert.equal(item.build,release.build);
    const revision=item.source_commit??item.sourceCommit??item.revision;
    if(revision)assert.equal(revision,release.source_commit);
  }
  for(const article of help.articles){
    assert.equal(article.app_version,`Oath ${release.version} (${release.build})`);
    if (article.screenshot) assert.equal(article.screenshot_version,'Historical app capture');
  }
  assert.equal(currentStatus.app_store.build,null);
  assert.equal(currentStatus.distribution_status,'SOURCE_RELEASE_PUBLISHED');
});

test('published page copy contains no retired Oath release labels or mismatched build labels',async()=>{
  const root=new URL('../public/',import.meta.url),failures=[];
  const retired=/(?<![\w.])v?(?:4\.0\.(?:0|3)|4\.1\.(?:2|3|14|15)|5\.0\.\d+|5\.1\.[0123456])(?!\w|\.\d)/;
  async function inspect(dir){
    for(const item of await readdir(dir,{withFileTypes:true})){
      const path=new URL(item.name+(item.isDirectory()?'/':''),dir);
      if(item.isDirectory()){await inspect(path);continue;}
      if(!/\.(html|md)$/.test(item.name))continue;
      if(/\/compatibility\/\d{4}-\d{2}-\d{2}(?:-build\d+)?\./.test(path.pathname))continue;
      let text=await readFile(path,'utf8');
      text=text.replace(/<script\b[^>]*>[\s\S]*?<\/script>|<style\b[^>]*>[\s\S]*?<\/style>|<!--[\s\S]*?-->/gi,'');
      text=text.replace(/<[^>]+>/g,' ').replace(/\]\(https?:\/\/[^)]+\)/g,']').replace(/https?:\/\/[^\s<>]+/g,'');
      // A dated capture stays attributed to its original release.
      text=text.replace(/They were captured from the Oath 5\.1\.3 source with demo inputs\./g,'');
      const match=retired.exec(text)??/\b5\.1\.7\s*\((?!117\))\d+\)|\bbuild\s+(?!117\b)\d+/i.exec(text);
      if(match)failures.push(path.pathname.slice(root.pathname.length)+': '+text.slice(Math.max(0,match.index-40),match.index+80).replace(/\s+/g,' '));
    }
  }
  await inspect(root);
  assert.deepEqual(failures,[]);
});

test('active Help prose uses the current release label throughout',()=>{
  assert.doesNotMatch(JSON.stringify(help),/(?<![\w.])5\.1\.[0-6](?![\w.])/);
});

test('current README release headings agree across the app, packages and website',async()=>{
  const root=new URL('../../',import.meta.url);
  const paths=['README.md','Website/README.md','Website/content/tokens/README.md','Website/compatibility/README.md'];
  for(const entry of await readdir(new URL('Packages/',root),{withFileTypes:true})){
    if(entry.isDirectory())paths.push('Packages/'+entry.name+'/README.md');
  }
  for(const path of paths){
    let text;
    try{text=await readFile(new URL(path,root),'utf8');}catch(error){if(error.code==='ENOENT')continue;throw error;}
    const heading=text.split('\n').slice(0,8).find(line=>/current (?:source )?release|current edition|\*\*Version /i.test(line));
    if(!heading)continue;
    assert.ok(heading.includes(release.version),path);
    assert.match(heading,new RegExp('(?:Build |build |\\()'+release.build+'(?:\\)|\\*|\\b)'),path);
    assert.doesNotMatch(heading,/5\.1\.[0-6]\b|build11[0-6]\b/,path);
  }
});
