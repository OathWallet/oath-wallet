import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';

const root=new URL('../public/',import.meta.url);
const source=await readFile(new URL('Oath App Home.dc.html',root),'utf8');
const script=source.match(/<script type="text\/x-dc"[^>]*>([\s\S]*?)<\/script>/)[1];
const values=runInNewContext(script+';new Component().renderVals()', {DCLogic:class{},React:{createRef:()=>({current:null})}});

test('home preview preserves the sample portfolio and displays the app’s two-decimal balance',async()=>{
  assert.equal(values.assets.length,5);
  assert.equal(values.assets.reduce((sum,a)=>sum+a.value,0),1259301765);
  assert.equal(values.whole,'$1,259,301.');
  assert.equal(values.fraction,'76');
  assert.match(values.description,/sample assets totaling \$1,259,301\.76/);
  assert.equal(values.assets[0].qty,'10 BTC');
  assert.equal(values.assets[0].price,'$90,000.00');
  assert.equal(values.assets[0].val,'$900,000.00');
  for(const asset of values.assets) assert.ok((await readFile(new URL('.'+asset.icon,root))).length>0);
  assert.match(source,/class="ow-fraction">{{ fraction }}/);
  assert.match(source,/font-feature-settings:"cv09" 1/);
  assert.equal((await readFile(new URL('assets/home-preview/inter-balance.woff2',root))).toString('ascii',0,4),'wOF2');
});

test('home ribbon matches the 392pt chart and the sample change',()=>{
  const {ticks}=values;
  assert.equal(ticks.length,65);
  assert.equal(ticks[0].x+.875,2);
  assert.equal(ticks.at(-1).x+.875,390);
  assert.equal(ticks[0].top,20);
  assert.ok(ticks.every(tick=>tick.top>=4 && tick.top<=36));
  assert.ok(ticks.some(tick=>tick.tint==='url(#ow-gain)' && tick.top<20));
  assert.equal(ticks.at(-1).tint,'url(#ow-loss)');
  assert.equal(values.change,'-$6,296.51');
  assert.equal(values.percentage,'(-0.50%)');
});

test('the full phone includes bottom actions and tabs without the old artwork',async()=>{
  const home=await readFile(new URL('index.html',root),'utf8');
  assert.match(home,/aspect-ratio:440\/956/);
  assert.doesNotMatch(home,/700 \/ 440|cobalt\.webp/);
  assert.doesNotMatch(source,/Total Balance|cobalt\.webp|wallet-motion\.js|<canvas|Instrument Sans/);
  assert.match(source,/class="ow-assets"[\s\S]*class="ow-actions"><div class="ow-glass"><span>Send<\/span><\/div><div class="ow-receive"><span>Receive<\/span><\/div>[\s\S]*class="ow-tabs"/);
});
