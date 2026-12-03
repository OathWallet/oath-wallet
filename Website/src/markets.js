import catalog from '../content/markets.json' with {type:'json'};

export const coins = catalog.coins;
export const pricePaths = ['/prices', ...coins.map(c => '/prices/' + c.slug)];
export const ranges = { '1': {seconds:86400, period:'15m', step:900}, '7': {seconds:604800, period:'1h', step:3600}, '30': {seconds:2592000, period:'4h', step:14400}, '365': {seconds:31536000, period:'1d', step:86400} };
const positive = n => typeof n === 'number' && Number.isFinite(n) && n > 0;
const finite = n => typeof n === 'number' && Number.isFinite(n) ? n : null;
const quantity = n => positive(n) ? n : null;
const confident = n => typeof n === 'number' && Number.isFinite(n) && n >= .9 && n <= 1;
const key = coin => coin.llama || 'coingecko:' + coin.gecko;
const symbolMatches = (actual, coin) => typeof actual === 'string' && actual.toLowerCase() === (coin.llama ? 'wftm' : coin.symbol.toLowerCase());
const recent = (timestamp, now) => Number.isFinite(timestamp) && timestamp <= now + 60000 && now - timestamp <= 900000;

export function decodeQuotes(gecko, llama, now = Date.now()) {
  return coins.map(coin => {
    const g = Array.isArray(gecko) && gecko.find(row => row.id === coin.gecko);
    const l = llama?.coins?.[key(coin)];
    const gt = Date.parse(g?.last_updated), lt = Number(l?.timestamp) * 1000;
    const goodGecko = !coin.llama && g && symbolMatches(g.symbol,coin) && positive(g.current_price) && recent(gt,now);
    const goodLlama = l && symbolMatches(l.symbol,coin) && positive(l.price) && recent(lt,now) && confident(l.confidence);
    if (!goodGecko && !goodLlama) return {slug:coin.slug, price:null, observedAt:null, source:null};
    return {slug:coin.slug, price:goodGecko?g.current_price:l.price, observedAt:goodGecko?gt:lt,
      source:goodGecko?'CoinGecko':coin.llama?'DefiLlama · Wrapped FTM on Fantom':'DefiLlama',
      change24h:goodGecko?finite(g.price_change_percentage_24h):null,
      marketCap:goodGecko?quantity(g.market_cap):null, volume24h:goodGecko?quantity(g.total_volume):null,
      high24h:goodGecko?quantity(g.high_24h):null, low24h:goodGecko?quantity(g.low_24h):null,
      circulatingSupply:goodGecko?quantity(g.circulating_supply):null};
  });
}

export function decodeChart(payload, coin, days, provider, now = Date.now(), coarse = false) {
  const range = ranges[days];
  if (!Object.hasOwn(ranges,days)) throw Error('invalid_range');
  const step = coarse ? Math.max(14400,range.step) : range.step;
  let rows;
  if (provider === 'CoinGecko') rows = payload?.prices;
  else {
    const row = payload?.coins?.[key(coin)];
    if (!row || !symbolMatches(row.symbol,coin) || !confident(row.confidence)) throw Error('invalid_identity');
    rows = row.prices?.map(p => [p.timestamp * 1000, p.price]);
  }
  if (!Array.isArray(rows) || rows.length > 5000) throw Error('invalid_series');
  const start = now - range.seconds * 1000;
  const unique = new Map();
  for (const p of rows) {
    if (!Array.isArray(p) || !positive(p[0]) || !positive(p[1]) || p[0] > now + 60000) throw Error('invalid_point');
    if (p[0] >= start - step * 1000) unique.set(p[0],p[1]);
  }
  const points = [...unique].sort((a,b) => a[0]-b[0]);
  if (points.length < 2 || now - points.at(-1)[0] > Math.max(5400000,step * 1500)) throw Error('stale_series');
  const covered = points[0][0] <= start + step * 1000;
  return {slug:coin.slug, days:Number(days), source:provider === 'CoinGecko'?provider:coin.llama?'DefiLlama · Wrapped FTM on Fantom':'DefiLlama',
    points, observedAt:points.at(-1)[0], completeRange:covered, coarseSampling:coarse,
    change:covered?(points.at(-1)[1]/points[0][1]-1)*100:null};
}

const wxdai='0xe91d153e0b41518a2ce8dd3d7944fa863463a97d';
// Exact canonical wrapper: https://docs.gnosischain.com/about/tokens/xdai
// Public GeckoTerminal does not supply an observation time. Keep retrieval
// separate, and do not attribute wrapped-token capitalization to native xDAI.
export function decodeAlternativeQuote(payload, slug, now=Date.now()) {
  if(slug==='xdai') {
    const row=payload?.data, a=row?.attributes;
    if(row?.id!=='xdai_'+wxdai || row.type!=='token' || a?.address?.toLowerCase()!==wxdai || a.symbol!=='WXDAI' || a.decimals!==18 || a.coingecko_coin_id!=='xdai' || !positive(Number(a.price_usd)) || !positive(Number(a.total_reserve_in_usd)) || !(Number(a.total_reserve_in_usd)>=10000) || !positive(Number(a.volume_usd?.h24)) || !(Number(a.volume_usd?.h24)>=1000)) throw Error('invalid_quote');
    return {slug,price:Number(a.price_usd),observedAt:null,retrievedAt:now,source:'GeckoTerminal · Wrapped xDAI',change24h:null,marketCap:null,volume24h:null,high24h:null,low24h:null,circulatingSupply:null};
  }
  if(slug==='telos') {
    const time=Date.parse(payload?.last_updated), q=payload?.quotes?.USD;
    if(payload?.id!=='tlos-telos' || payload.name!=='Telos' || payload.symbol!=='TLOS' || !recent(time,now) || !positive(q?.price)) throw Error('invalid_quote');
    return {slug,price:q.price,observedAt:time,source:'CoinPaprika',change24h:finite(q.percent_change_24h),marketCap:quantity(q.market_cap),volume24h:quantity(q.volume_24h),high24h:null,low24h:null,circulatingSupply:quantity(payload.circulating_supply)};
  }
  throw Error('invalid_identity');
}

async function readJSON(url, fetcher) {
  // Workers supports manual/follow redirect modes. Reject 3xx without following
  // to another host; all provider destinations above are fixed and reviewed.
  const response = await fetcher(url,{headers:{Accept:'application/json','User-Agent':'OathWalletMarkets/1.0 (+https://oathwallet.org/prices)'},signal:AbortSignal.timeout(12000),redirect:'manual'});
  if (!response.ok) throw Error('provider_http_' + response.status);
  if (Number(response.headers.get('Content-Length')) > 2000000) throw Error('provider_size');
  const reader = response.body.getReader(); const chunks = []; let size = 0;
  try { while (true) { const {done,value} = await reader.read(); if (done) break; size += value.byteLength;
    if (size > 2000000) { await reader.cancel(); throw Error('provider_size'); } chunks.push(value); }
  } finally { reader.releaseLock(); }
  const bytes = new Uint8Array(size); let offset=0; for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
  return JSON.parse(new TextDecoder().decode(bytes));
}
function report(operation, provider) { console.warn(JSON.stringify({component:'website_market_data',operation,provider})); }
export async function loadQuotes(fetcher=fetch, now=Date.now()) {
  const requests = [
    ['CoinGecko','https://api.coingecko.com/api/v3/coins/markets?vs_currency=usd&ids='+coins.filter(c=>!c.llama).map(c=>c.gecko).join(',')+'&sparkline=false'],
    ['DefiLlama','https://coins.llama.fi/prices/current/'+coins.map(key).join(',')]
  ];
  const results=await Promise.allSettled(requests.map(([,url])=>readJSON(url,fetcher)));
  results.forEach((r,i)=>{if(r.status==='rejected')report('quotes_unavailable',requests[i][0]);});
  const values=results.map(r=>r.status==='fulfilled'?r.value:null);
  const quotes=decodeQuotes(...values,now);
  const alternatives=[['xdai','GeckoTerminal','https://api.geckoterminal.com/api/v2/networks/xdai/tokens/'+wxdai],['telos','CoinPaprika','https://api.coinpaprika.com/v1/tickers/tlos-telos']];
  await Promise.all(alternatives.map(async([slug,provider,url])=>{
    const index=quotes.findIndex(q=>q.slug===slug);
    if(quotes[index].price!==null)return;
    try{quotes[index]=decodeAlternativeQuote(await readJSON(url,fetcher),slug,now);}catch{report('quotes_unavailable',provider);}
  }));
  if(!quotes.some(q=>q.price!==null))throw Error('no_quotes');
  return {currency:'USD',fetchedAt:now,quotes};
}
export async function loadChart(coin, days, fetcher=fetch, now=Date.now()) {
  const range=ranges[days]; if(!Object.hasOwn(ranges,days))throw Error('invalid_range');
  const start=Math.floor(now/1000/range.step)*range.step-range.seconds;
  const llama='https://coins.llama.fi/chart/'+key(coin)+'?start='+start+'&span='+(Math.ceil(range.seconds/range.step)+1)+'&period='+range.period;
  const candidates=coin.llama?[['DefiLlama',llama]]:[['DefiLlama',llama],['CoinGecko','https://api.coingecko.com/api/v3/coins/'+coin.gecko+'/market_chart?vs_currency=usd&days='+days]];
  for(const [provider,url] of candidates){try{return decodeChart(await readJSON(url,fetcher),coin,days,provider,now);}catch{report('chart_unavailable',provider);}}
  // Some markets have hourly current quotes but only four-hour historical
  // observations. Request that real resolution explicitly and label it in UI.
  if(range.step<14400) {
    const coarseStart=Math.floor(now/1000/14400)*14400-range.seconds;
    const url='https://coins.llama.fi/chart/'+key(coin)+'?start='+coarseStart+'&span='+(Math.ceil(range.seconds/14400)+1)+'&period=4h';
    try{return decodeChart(await readJSON(url,fetcher),coin,days,'DefiLlama',now,true);}catch{report('coarse_chart_unavailable','DefiLlama');}
  }
  throw Error('no_history');
}

export function quoteCacheTTL(data,now=Date.now()) {
  if(!Array.isArray(data?.quotes)||!Number.isFinite(data.fetchedAt))return 0;
  let expires=data.fetchedAt+300000;
  for(const quote of data.quotes) {
    if(!positive(quote.price))continue;
    const stamp=quote.observedAt||quote.retrievedAt;
    if(!Number.isFinite(stamp)||stamp>now+60000)return 0;
    expires=Math.min(expires,stamp+900000);
  }
  return Math.max(0,Math.min(300,Math.floor((expires-now)/1000)));
}

const pending=new Map();
export async function handleMarkets(request, env={}, ctx={}) {
  const url=new URL(request.url);
  if(!url.pathname.startsWith('/api/markets/'))return null;
  if(['oathwallet.org','www.oathwallet.org'].includes(url.hostname)&&url.protocol!=='https:'){url.protocol='https:';return Response.redirect(url.href,301);}
  if(url.hostname==='www.oathwallet.org'){url.hostname='oathwallet.org';return Response.redirect(url.href,301);}
  const json=(value,status=200,ttl=0)=>new Response(request.method==='HEAD'?null:JSON.stringify(value),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':ttl?'public, max-age='+ttl:'no-store','X-Content-Type-Options':'nosniff'}});
  if(!['oathwallet.org','localhost','127.0.0.1'].includes(url.hostname))return json({error:'Not found'},404);
  if(!['GET','HEAD'].includes(request.method))return new Response(null,{status:405,headers:{Allow:'GET, HEAD'}});
  const isQuotes=url.pathname==='/api/markets/quotes';
  const match=/^\/api\/markets\/chart\/([a-z0-9-]+)$/.exec(url.pathname);
  const coin=match&&coins.find(c=>c.slug===match[1]); const days=url.searchParams.get('days')||'1';
  if(!isQuotes&&!coin)return json({error:'Not found'},404);
  if((isQuotes&&url.search)||(coin&&(!Object.hasOwn(ranges,days)||[...url.searchParams.keys()].some(k=>k!=='days')||url.searchParams.getAll('days').length>1)))return json({error:'Unsupported request'},400);
  const cache=globalThis.caches?.default;
  const cacheKey=new Request('https://oathwallet.org'+url.pathname+(coin?'?days='+days:''));
  try {
    const cached=await cache?.match(cacheKey);
    if(cached) {
      const remaining=isQuotes?quoteCacheTTL(await cached.clone().json()):300;
      if(remaining>0){const response=new Response(request.method==='HEAD'?null:cached.body,cached);if(isQuotes)response.headers.set('Cache-Control','public, max-age='+remaining);return response;}
    }
    const id=cacheKey.url;
    if(!pending.has(id))pending.set(id,(async()=>{
      const data=isQuotes?await loadQuotes():await loadChart(coin,days);
      const ttl=isQuotes?quoteCacheTTL(data):300;
      const response=new Response(JSON.stringify(data),{headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':ttl?'public, max-age='+ttl:'no-store','X-Content-Type-Options':'nosniff'}});
      if(cache&&ttl>0){const saving=cache.put(cacheKey,response.clone()).catch(()=>report('cache_write','Cloudflare'));if(ctx.waitUntil)ctx.waitUntil(saving);else await saving;}
      return response;
    })().finally(()=>pending.delete(id)));
    const response=(await pending.get(id)).clone(); return request.method==='HEAD'?new Response(null,response):response;
  } catch { return json({error:'Market data is temporarily unavailable. Please try again shortly.'},503); }
}
