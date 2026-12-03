import catalog from '../content/markets.json' with {type:'json'};

export const coins = catalog.coins;
export const pricePaths = ['/prices', ...coins.map(c => '/prices/' + c.slug)];
export const ranges = { live: {seconds:3600, period:'1m', step:60}, '1': {seconds:86400, period:'15m', step:900}, '7': {seconds:604800, period:'1h', step:3600}, '30': {seconds:2592000, period:'4h', step:14400}, '365': {seconds:31536000, period:'1d', step:86400} };
const positive = n => typeof n === 'number' && Number.isFinite(n) && n > 0;
const finite = n => typeof n === 'number' && Number.isFinite(n) ? n : null;
const quantity = n => positive(n) ? n : null;
const confident = n => typeof n === 'number' && Number.isFinite(n) && n >= .9 && n <= 1;
const key = coin => coin.llama || 'coingecko:' + coin.gecko;
const symbolMatches = (actual, coin) => typeof actual === 'string' && actual.toLowerCase() === (coin.llama ? 'wftm' : coin.symbol.toLowerCase());
const recent = (timestamp, now) => Number.isFinite(timestamp) && timestamp <= now + 60000 && now - timestamp <= 900000;

export function decodeQuotes(gecko, llama, now = Date.now(), historical = null, latestSnapshot = null) {
  return coins.map(coin => {
    const g = Array.isArray(gecko) && gecko.find(row => row.id === coin.gecko);
    const validLlama = row => row && symbolMatches(row.symbol,coin) && positive(row.price) && recent(Number(row.timestamp)*1000,now) && confident(row.confidence);
    const l = [llama?.coins?.[key(coin)],latestSnapshot?.coins?.[key(coin)]].filter(validLlama).sort((a,b)=>Number(b.timestamp)-Number(a.timestamp))[0];
    const gt = Date.parse(g?.last_updated), lt = Number(l?.timestamp) * 1000;
    const goodGecko = !coin.llama && g && symbolMatches(g.symbol,coin) && positive(g.current_price) && recent(gt,now);
    const goodLlama = l && symbolMatches(l.symbol,coin) && positive(l.price) && recent(lt,now) && confident(l.confidence);
    if (!goodGecko && !goodLlama) return {slug:coin.slug, price:null, observedAt:null, source:null};
    const useGecko = goodGecko && (!goodLlama || gt >= lt);
    const previous = historical?.coins?.[key(coin)];
    const previousTime = Number(previous?.timestamp) * 1000;
    const goodPrevious = previous && symbolMatches(previous.symbol,coin) && confident(previous.confidence) && positive(previous.price) && Math.abs(previousTime-(now-86400000)) <= 900000;
    const price = useGecko ? g.current_price : l.price;
    return {slug:coin.slug, price, observedAt:useGecko?gt:lt,
      source:useGecko?'CoinGecko':coin.llama?'DefiLlama · Wrapped FTM on Fantom':'DefiLlama',
      change24h:useGecko?finite(g.price_change_percentage_24h):goodPrevious?finite((price/previous.price-1)*100):null,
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
  else if (provider === 'GeckoTerminal') {
    if(coin.slug!=='xdai'||payload?.data?.type!=='ohlcv_request_response')throw Error('invalid_identity');
    rows=payload?.data?.attributes?.ohlcv_list?.map(p=>[p[0]*1000,p[4]]);
  }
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
  return {slug:coin.slug, range:days, days:range.seconds/86400, source:provider !== 'DefiLlama'?provider:coin.llama?'DefiLlama · Wrapped FTM on Fantom':'DefiLlama',
    points, fetchedAt:now, observedAt:points.at(-1)[0], completeRange:covered, coarseSampling:coarse,
    change:covered?(points.at(-1)[1]/points[0][1]-1)*100:null};
}

const wxdai='0xe91d153e0b41518a2ce8dd3d7944fa863463a97d';
export function selectXdaiPool(payload) {
  const target='xdai_'+wxdai;
  const pools=Array.isArray(payload?.data)?payload.data:[];
  return pools.filter(p=>p.type==='pool'&&/^0x[0-9a-f]{40}$/.test(p.attributes?.address)&&p.id==='xdai_'+p.attributes.address&&positive(Number(p.attributes.reserve_in_usd))&&Number(p.attributes.reserve_in_usd)>=10000&&positive(Number(p.attributes.volume_usd?.h24))&&Number(p.attributes.volume_usd.h24)>=1000&&[p.relationships?.base_token?.data?.id,p.relationships?.quote_token?.data?.id].includes(target)).sort((a,b)=>Number(b.attributes.reserve_in_usd)-Number(a.attributes.reserve_in_usd))[0]?.attributes.address||null;
}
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

async function readJSON(url, fetcher, timeout=6000) {
  // Workers supports manual/follow redirect modes. Reject 3xx without following
  // to another host; all provider destinations above are fixed and reviewed.
  const response = await fetcher(url,{headers:{Accept:'application/json','User-Agent':'OathWalletMarkets/1.0 (+https://oathwallet.org/prices)'},signal:AbortSignal.timeout(timeout),redirect:'manual'});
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
// Slow statistics and the previous-day baseline must not be requested at the
// live quote cadence. Cache failures briefly too, so rate limits are respected.
async function readSnapshot(url, ttl, fetcher, now) {
  const cache=fetcher===globalThis.fetch?globalThis.caches?.default:null;
  const cacheKey=new Request('https://oathwallet.org/__market-snapshot/'+encodeURIComponent(url));
  const cached=await cache?.match(cacheKey);
  if(cached) {
    const value=await cached.json();
    if(value.expiresAt>now) {if(value.failed)throw Error('snapshot_unavailable');return value.data;}
  }
  try {
    const data=await readJSON(url,fetcher);
    const observed=Array.isArray(data)?data.map(r=>Date.parse(r.last_updated)).filter(t=>recent(t,now)):[];
    const expiresAt=Math.min(now+ttl*1000,...observed.map(t=>t+900000));
    const safeTTL=Math.max(0,Math.floor((expiresAt-now)/1000));
    if(safeTTL>0)await cache?.put(cacheKey,Response.json({data,expiresAt},{headers:{'Cache-Control':'public, max-age='+safeTTL}})).catch(()=>report('snapshot_cache_write','Cloudflare'));
    return data;
  } catch(error) {
    await cache?.put(cacheKey,Response.json({failed:true,expiresAt:now+60000},{headers:{'Cache-Control':'public, max-age=60'}})).catch(()=>report('snapshot_cache_write','Cloudflare'));
    throw error;
  }
}
export async function loadQuotes(fetcher=fetch, now=Date.now()) {
  const baseline=Math.floor((now-86400000)/60000)*60;
  // Request a real snapshot at the current sampling boundary. The /current
  // endpoint can remain cached upstream for minutes; keep it as a fallback.
  // Always retain and validate the observation time returned by the service.
  const sample=Math.floor(now/15000)*15;
  const requests = [
    ['CoinGecko','https://api.coingecko.com/api/v3/coins/markets?vs_currency=usd&ids='+coins.filter(c=>!c.llama).map(c=>c.gecko).join(',')+'&sparkline=false',300],
    ['DefiLlama','https://coins.llama.fi/prices/current/'+coins.map(key).join(','),0],
    ['DefiLlama','https://coins.llama.fi/prices/historical/'+baseline+'/'+coins.map(key).join(','),60],
    ['DefiLlama','https://coins.llama.fi/prices/historical/'+sample+'/'+coins.map(key).join(','),0]
  ];
  const results=await Promise.allSettled(requests.map(([,url,ttl])=>ttl?readSnapshot(url,ttl,fetcher,now):readJSON(url,fetcher)));
  results.forEach((r,i)=>{if(r.status==='rejected')report('quotes_unavailable',requests[i][0]);});
  const values=results.map(r=>r.status==='fulfilled'?r.value:null);
  const quotes=decodeQuotes(values[0],values[1],now,values[2],values[3]);
  const alternatives=[['xdai','GeckoTerminal','https://api.geckoterminal.com/api/v2/networks/xdai/tokens/'+wxdai],['telos','CoinPaprika','https://api.coinpaprika.com/v1/tickers/tlos-telos']];
  await Promise.all(alternatives.map(async([slug,provider,url])=>{
    const index=quotes.findIndex(q=>q.slug===slug);
    if(quotes[index].price!==null)return;
    try{quotes[index]=decodeAlternativeQuote(await readJSON(url,fetcher),slug,now);}catch{report('quotes_unavailable',provider);}
  }));
  for(const q of quotes) {
    if(!positive(q.price)||Number.isFinite(q.change24h))continue;
    const coin=coins.find(c=>c.slug===q.slug),previous=values[2]?.coins?.[key(coin)];
    if(previous&&symbolMatches(previous.symbol,coin)&&confident(previous.confidence)&&positive(previous.price)&&Math.abs(Number(previous.timestamp)*1000-(now-86400000))<=900000)q.change24h=finite((q.price/previous.price-1)*100);
  }
  if(!quotes.some(q=>q.price!==null))throw Error('no_quotes');
  return {currency:'USD',fetchedAt:now,quotes};
}
export async function loadChart(coin, days, fetcher=fetch, now=Date.now()) {
  const range=ranges[days]; if(!Object.hasOwn(ranges,days))throw Error('invalid_range');
  const start=Math.floor(now/1000/range.step)*range.step-range.seconds;
  const llama='https://coins.llama.fi/chart/'+key(coin)+'?start='+start+'&span='+(Math.ceil(range.seconds/range.step)+1)+'&period='+range.period;
  const candidates=coin.llama?[['DefiLlama',llama]]:[['DefiLlama',llama],['CoinGecko','https://api.coingecko.com/api/v3/coins/'+coin.gecko+'/market_chart?vs_currency=usd&days='+(days==='live'?'1':days)]];
  for(const [provider,url] of candidates){try{
    const payload=await readJSON(url,fetcher);
    // Sparse markets can have only one historical trade in the last hour.
    // Add the separately validated latest observation, never an invented tick.
    if(days==='live'&&provider==='DefiLlama') {
      try {
        const current=await readJSON('https://coins.llama.fi/prices/historical/'+Math.floor(now/15000)*15+'/'+key(coin),fetcher);
        const q=decodeQuotes(null,current,now).find(q=>q.slug===coin.slug);
        const row=payload?.coins?.[key(coin)];
        if(row&&Array.isArray(row.prices)&&q?.price>0&&q.observedAt)row.prices.push({timestamp:q.observedAt/1000,price:q.price});
      } catch {report('live_chart_quote_unavailable','DefiLlama');}
    }
    return decodeChart(payload,coin,days,provider,now);
  }catch{report('chart_unavailable',provider);}}
  if(coin.slug==='xdai') {
    try {
      const pools=await readSnapshot('https://api.geckoterminal.com/api/v2/networks/xdai/tokens/'+wxdai+'/pools?page=1',300,fetcher,now);
      const pool=selectXdaiPool(pools);if(!pool)throw Error('invalid_pool');
      const [timeframe,aggregate]=days==='live'?['minute',1]:days==='1'?['minute',15]:days==='7'?['hour',1]:days==='30'?['hour',4]:['day',1];
      const url='https://api.geckoterminal.com/api/v2/networks/xdai/pools/'+pool+'/ohlcv/'+timeframe+'?aggregate='+aggregate+'&limit=1000&currency=usd&token='+wxdai+'&include_empty_intervals=false';
      return decodeChart(await readJSON(url,fetcher),coin,days,'GeckoTerminal',now);
    }catch{report('chart_unavailable','GeckoTerminal');}
  }
  // Some markets have hourly current quotes but only four-hour historical
  // observations. Request that real resolution explicitly and label it in UI.
  if(days!=='live'&&range.step<14400) {
    const coarseStart=Math.floor(now/1000/14400)*14400-range.seconds;
    const url='https://coins.llama.fi/chart/'+key(coin)+'?start='+coarseStart+'&span='+(Math.ceil(range.seconds/14400)+1)+'&period=4h';
    try{return decodeChart(await readJSON(url,fetcher),coin,days,'DefiLlama',now,true);}catch{report('coarse_chart_unavailable','DefiLlama');}
  }
  throw Error('no_history');
}

export function quoteCacheTTL(data,now=Date.now()) {
  if(!Array.isArray(data?.quotes)||!Number.isFinite(data.fetchedAt))return 0;
  let expires=data.fetchedAt+15000;
  for(const quote of data.quotes) {
    if(!positive(quote.price))continue;
    const stamp=quote.observedAt||quote.retrievedAt;
    if(!Number.isFinite(stamp)||stamp>now+60000)return 0;
    expires=Math.min(expires,stamp+900000);
  }
  return Math.max(0,Math.min(15,Math.floor((expires-now)/1000)));
}

export function chartCacheTTL(data,now=Date.now()) {
  if(!Number.isFinite(data?.fetchedAt))return 0;
  const ttl=data.range==='live'?60:300;
  return Math.max(0,Math.min(ttl,Math.floor((data.fetchedAt+ttl*1000-now)/1000)));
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
  const cacheKey=new Request('https://oathwallet.org'+url.pathname+'?version=live-v2'+(coin?'&days='+days:''));
  try {
    const cached=await cache?.match(cacheKey);
    if(cached) {
      const remaining=(isQuotes?quoteCacheTTL:chartCacheTTL)(await cached.clone().json());
      if(remaining>0){const response=new Response(request.method==='HEAD'?null:cached.body,cached);response.headers.set('Cache-Control','public, max-age='+remaining);return response;}
    }
    const id=cacheKey.url;
    if(!pending.has(id))pending.set(id,(async()=>{
      const data=isQuotes?await loadQuotes():await loadChart(coin,days);
      const ttl=(isQuotes?quoteCacheTTL:chartCacheTTL)(data);
      const response=new Response(JSON.stringify(data),{headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':ttl?'public, max-age='+ttl:'no-store','X-Content-Type-Options':'nosniff'}});
      if(cache&&ttl>0){const saving=cache.put(cacheKey,response.clone()).catch(()=>report('cache_write','Cloudflare'));if(ctx.waitUntil)ctx.waitUntil(saving);else await saving;}
      return response;
    })().finally(()=>pending.delete(id)));
    const response=(await pending.get(id)).clone(); return request.method==='HEAD'?new Response(null,response):response;
  } catch { return json({error:'Market data is temporarily unavailable. Please try again shortly.'},503); }
}
