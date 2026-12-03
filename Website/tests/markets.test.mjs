import test from 'node:test';
import assert from 'node:assert/strict';
import {coins,pricePaths,decodeQuotes,decodeChart,loadQuotes,loadChart,handleMarkets} from '../src/markets.js';
import networks from '../content/networks.json' with {type:'json'};
import {formatPrice,changeText,chartGeometry,chartSegments} from '../public/markets.js';
const now=Date.parse('2026-12-03T01:00:00Z'),btc=coins.find(c=>c.slug==='bitcoin'),ftm=coins.find(c=>c.slug==='fantom');
const quote=(overrides={})=>({id:'bitcoin',symbol:'btc',current_price:60000,last_updated:new Date(now).toISOString(),market_cap:1e12,price_change_percentage_24h:2,...overrides});
test('each published network maps to one native market; ETH and HYPE networks share identities',()=>{
 const ids=coins.flatMap(c=>c.networks);assert.equal(new Set(ids).size,ids.length);assert.deepEqual([...ids].sort(),networks.networks.map(n=>n.id).sort());assert.equal(pricePaths.length,36);
 for(const id of ['arbitrum','base','optimism','linea','scroll','taiko'])assert.equal(coins.find(c=>c.networks.includes(id)).symbol,'ETH');
 assert.equal(coins.find(c=>c.networks.includes('arc')).symbol,'USDC');assert.equal(coins.find(c=>c.networks.includes('gnosis')).gecko,'xdai');assert.equal(coins.find(c=>c.networks.includes('story')).symbol,'DATA');
});
test('quotes require exact identity, finite positive price, and a recent original timestamp',()=>{
 assert.equal(decodeQuotes([quote()],null,now)[0].price,60000);
 for(const invalid of [{symbol:'bch'},{current_price:0},{current_price:Infinity},{last_updated:new Date(now-901000).toISOString()},{last_updated:new Date(now+61000).toISOString()}])assert.equal(decodeQuotes([quote(invalid)],null,now)[0].price,null);
});
test('native Fantom rejects the stale legacy exchange identity and uses only its exact wrapper',()=>{
 const old=quote({id:'fantom',symbol:'ftm',current_price:1});
 assert.equal(decodeQuotes([old],null,now).find(c=>c.slug==='fantom').price,null);
 const payload={coins:{[ftm.llama]:{symbol:'WFTM',timestamp:now/1000,price:.03,confidence:.99}}};
 const q=decodeQuotes([old],payload,now).find(c=>c.slug==='fantom');assert.equal(q.price,.03);assert.equal(q.marketCap,null);assert.match(q.source,/Wrapped FTM/);
 payload.coins[ftm.llama].symbol='S';assert.equal(decodeQuotes([],payload,now).find(c=>c.slug==='fantom').price,null);
});
test('fallback preserves observed time, requires confidence, and does not invent a stablecoin peg',()=>{
 const c=coins.find(c=>c.slug==='usdc'),payload={coins:{['coingecko:'+c.gecko]:{symbol:'USDC',timestamp:(now-400000)/1000,price:.998,confidence:.99}}};
 const q=decodeQuotes([],payload,now).find(x=>x.slug===c.slug);assert.equal(q.price,.998);assert.equal(q.observedAt,now-400000);assert.equal(q.change24h,null);
 payload.coins['coingecko:'+c.gecko].confidence=.2;assert.equal(decodeQuotes([],payload,now).find(x=>x.slug===c.slug).price,null);
});
const points=[[now-86400000,60000],[now-43200000,61000],[now,62000]];
test('history sorts and deduplicates observations, rejects future/nonfinite/stale data, and identifies partial ranges',()=>{
 const data=decodeChart({prices:[points[2],points[0],points[1],points[1]]},btc,'1','CoinGecko',now);assert.deepEqual(data.points,points);assert.equal(data.completeRange,true);assert.ok(data.change>3);
 const partial=decodeChart({prices:points.slice(1)},btc,'1','CoinGecko',now);assert.equal(partial.completeRange,false);assert.equal(partial.change,null);
 for(const values of [[[now,NaN],[now+1,4]],[[now+61000,1],[now,2]],[[now-99999999,1],[now-9000000,2]]])assert.throws(()=>decodeChart({prices:values},btc,'1','CoinGecko',now));
});
test('failed upstream requests fall back to real data and total outage rejects',async()=>{
 const fallback=await loadChart(btc,'1',async url=>url.includes('coingecko.com')?new Response(null,{status:429}):Response.json({coins:{'coingecko:bitcoin':{symbol:'BTC',confidence:.99,prices:points.map(([t,price])=>({timestamp:t/1000,price}))}}}),now);assert.equal(fallback.source,'DefiLlama');
 const secondary=await loadChart(btc,'1',async url=>url.includes('llama.fi')?new Response(null,{status:503}):Response.json({prices:points}),now);assert.equal(secondary.source,'CoinGecko');
 const q=await loadQuotes(async url=>url.includes('coingecko.com')?Response.json([quote()]):new Response(null,{status:503}),now);assert.equal(q.quotes[0].price,60000);
 await assert.rejects(loadQuotes(async()=>new Response(null,{status:429}),now));
});
test('API rejects arbitrary IDs, destinations, parameters, ranges and writes before provider access',async()=>{
 for(const [path,status]of [['/api/markets/chart/not-a-coin',404],['/api/markets/chart/bitcoin?days=max',400],['/api/markets/chart/bitcoin?days=toString',400],['/api/markets/chart/bitcoin?days=__proto__',400],['/api/markets/chart/bitcoin?days=1&days=7',400],['/api/markets/quotes?url=https://example.com',400]])assert.equal((await handleMarkets(new Request('https://oathwallet.org'+path))).status,status);
 assert.equal((await handleMarkets(new Request('https://news.oathwallet.org/api/markets/quotes'))).status,404);
 assert.equal((await handleMarkets(new Request('https://oathwallet.org/api/markets/quotes',{method:'POST'}))).status,405);
 assert.equal(await handleMarkets(new Request('https://oathwallet.org/prices')),null);
});
test('formatting preserves small prices and missing values; charts retain gaps and flat series stay finite',()=>{
 assert.equal(formatPrice(null),'—');assert.equal(formatPrice(.000042),'$0.000042');assert.equal(changeText(-1.2),'-1.20%');
 const g=chartGeometry([[1,1],[2,1]],320,250);assert.ok(Number.isFinite(g.y(1)));assert.ok(g.x(2)>g.x(1));
 assert.equal(chartSegments([[1,2],[2,3],[20,4],[21,5]],5).length,2);
});

test('market API preserves HTTPS and canonical-host redirects',async()=>{
 const upgrade=await handleMarkets(new Request('http://www.oathwallet.org/api/markets/chart/bitcoin?days=7'));assert.equal(upgrade.status,301);assert.equal(upgrade.headers.get('Location'),'https://www.oathwallet.org/api/markets/chart/bitcoin?days=7');
 const canonical=await handleMarkets(new Request(upgrade.headers.get('Location')));assert.equal(canonical.headers.get('Location'),'https://oathwallet.org/api/markets/chart/bitcoin?days=7');
});
test('chart confidence must be present and within its numeric range',()=>{
 for(const confidence of [undefined,NaN,'0.99',1.1,-1])assert.throws(()=>decodeChart({coins:{'coingecko:bitcoin':{symbol:'BTC',confidence,prices:points.map(([t,price])=>({timestamp:t/1000,price}))}}},btc,'1','DefiLlama',now));
});
test('provider requests identify Oath and never follow redirects',async()=>{
 const q=await loadQuotes(async (_url,options)=>{assert.match(options.headers['User-Agent'],/OathWalletMarkets/);assert.equal(options.redirect,'manual');return Response.json([quote()]);},now);assert.equal(q.quotes[0].price,60000);
 await assert.rejects(loadQuotes(async()=>new Response(null,{status:302,headers:{Location:'https://example.com'}}),now));
});
