import assert from 'node:assert/strict';
import release from '../content/published-source-release.json' with {type:'json'};
import catalog from '../content/compatibility/catalog.json' with {type:'json'};
export function validateEdition(data) {
 assert.equal(data.schemaVersion,1);
 assert.match(data.edition,/^\d{4}-\d{2}-\d{2}(?:-build[1-9]\d*)?$/);
 const e=data.evidence;
 assert.match(e.versions.oath,/^\d+\.\d+\.\d+$/); assert.ok(Number.isInteger(e.versions.build)&&e.versions.build>0);
 if(data.edition===catalog.latest){assert.equal(e.versions.oath,release.version);assert.equal(e.versions.build,release.build);}
 assert.match(e.versions.sourceCommit,/^[a-f0-9]{40}$/);
 assert.equal(e.versions.walletCore,'4.8.4');
 assert.equal(e.referenceLibrary.checks.length,18);
 for(const c of e.referenceLibrary.checks){assert.equal(c.status,'passed');assert.ok(['source-assertion','library-vector'].includes(c.kind));}
 for(const c of e.oathCore.cases)assert.ok(['passed','skipped'].includes(c.status));
 assert.equal(new Set([...e.referenceLibrary.checks,...e.oathCore.cases].map(c=>c.id)).size,e.referenceLibrary.checks.length+e.oathCore.cases.length);
 assert.equal(e.referenceLibrary.checks.filter(c=>c.kind==='source-assertion').length,e.sourceReview.assertions);
 assert.equal(e.oathCore.failed,0);
 assert.equal(e.oathCore.passed,e.oathCore.cases.filter(c=>c.status==='passed').length);
 assert.equal(e.oathCore.skipped,e.oathCore.cases.filter(c=>c.status==='skipped').length);
 assert.equal(e.oathCore.executed,e.oathCore.passed+e.oathCore.skipped);
 assert.equal(e.oathCore.cases.find(c=>c.id.includes('CoreFundedRecovery'))?.status,'skipped');
 const additional=e.additional?.checks||[];
 if(e.additional){
  assert.equal(additional.length,21);
  assert.equal(additional.filter(c=>c.kind==='library-vector').length,12);
  assert.equal(additional.filter(c=>c.kind==='core-vector').length,8);
  assert.equal(additional.filter(c=>c.kind==='source-execution').length,1);
  for(const c of additional){
   assert.equal(c.status,'passed');assert.match(c.id,/^[a-z][a-z0-9-]+$/);
   if(c.kind==='source-execution'){assert.match(c.sourceSHA256,/^[a-f0-9]{64}$/);assert.ok(c.scope.length>40);}
   else {assert.match(c.path,/^m\//);assert.ok(c.address.length>=32);}
  }
  for(const t of e.additional.tooling){assert.match(t.sha256,/^[a-f0-9]{64}$/);assert.match(t.path,/^Website\/compatibility\/[a-z.-]+$/);}
  assert.equal(e.additional.versions.rabbyKeyring,'4.3.7');
  assert.match(e.additional.versions.rabbySourceCommit,/^[a-f0-9]{40}$/);
  assert.match(e.additional.versions.sparrowSourceCommit,/^[a-f0-9]{40}$/);
 }
 const allChecks=[...e.referenceLibrary.checks,...e.oathCore.cases,...additional];
 assert.equal(new Set(allChecks.map(c=>c.id)).size,allChecks.length);
 const checks=new Map(allChecks.map(c=>[c.id,c]));
 const levels=new Set(data.levels.map(l=>l.id)); const ids=new Set();
 for(const row of [...data.rows,...data.bitcoin]) {
  assert.match(row.id,/^[a-z][a-z0-9-]+$/);assert.ok(!ids.has(row.id));ids.add(row.id);
  for(const id of row.checks)assert.equal(checks.get(id)?.status,'passed',id);
  if(row.wallet){
   assert.ok(levels.has(row.evidenceLevel));assert.ok(row.limitation.length>40);
   if(row.evidenceLevel==='core')assert.ok(row.checks.some(id=>e.oathCore.cases.some(c=>c.id===id)||checks.get(id)?.kind==='core-vector'));
   if(row.evidenceLevel==='reference')assert.ok(row.checks.some(id=>checks.get(id)?.kind==='library-vector'));
   if(row.evidenceLevel==='unverified')assert.equal(row.checks.length,0);
   if(row.guide)assert.equal(new URL(row.guide).origin,'https://articles.oathwallet.org');
  }
 }
 for(const app of data.thirdPartyApps){assert.equal(app.testedVersion,null);assert.match(app.status,/Not installed/);}
 for(const source of e.sources){assert.match(source.sha256,/^[a-f0-9]{64}$/);assert.ok(!source.path.startsWith('/')&&!source.path.includes('..'));}
 for(const source of data.sources)assert.equal(new URL(source.url).protocol,'https:');
 // Public reports contain results, not fixture recovery material or machine paths.
 const json=JSON.stringify(data);
 assert.doesNotMatch(json,/abandon abandon|(?:xprv|yprv|zprv)[1-9A-HJ-NP-Za-km-z]{40,}|\/Users\/|\/Volumes\/|"(?:mnemonic|privateKey|seedHex|password)"\s*:/i);
 assert.ok(e.notPerformed.length>=5);
 assert.ok(data.changes.length>0);
 if(data.edition===catalog.latest)assert.equal(data.evidence.versions.sourceCommit,release.source_commit);
 return data;
}
export function matrixCSV(data){
 const quote=value=>'"'+(/^[=+@-]/.test(String(value))?"'":'')+String(value).replaceAll('"','""')+'"';
 const columns=['edition','wallet','account','path','result','evidence','scope','limitation','url'];
 return [columns,...data.rows.map(r=>[data.edition,r.wallet,r.account,r.path,r.result,data.levels.find(l=>l.id===r.evidenceLevel).label,r.scope,r.limitation,`https://oathwallet.org/compatibility/${data.edition}#${r.id}`])].map(r=>r.map(quote).join(',')).join('\r\n')+'\r\n';
}
