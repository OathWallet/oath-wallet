export function formatPrice(value) {
  if(typeof value!=='number'||!Number.isFinite(value)||value<0)return '—';
  return new Intl.NumberFormat('en-US',{style:'currency',currency:'USD',minimumFractionDigits:value>=1?2:2,maximumFractionDigits:value>=1?2:value>=.01?4:8}).format(value);
}
export function changeText(value){return typeof value==='number'&&Number.isFinite(value)?(value>0?'+':'')+value.toFixed(2)+'%':'—';}
export function formatChartPrice(value,spread){
 const digits=Math.max(2,Math.min(8,Math.ceil(-Math.log10(Math.max(spread/3,1e-8)))));
 return new Intl.NumberFormat('en-US',{style:'currency',currency:'USD',minimumFractionDigits:digits,maximumFractionDigits:digits}).format(value);
}
export function quoteTime(q){return q?.observedAt||q?.retrievedAt||null;}
export const rangeSeconds={live:3600,'1':86400,'7':604800,'30':2592000,'365':31536000};
export function isCurrentQuote(q,now=Date.now()){const stamp=quoteTime(q);return Number.isFinite(q?.price)&&q.price>0&&Number.isFinite(stamp)&&stamp<=now+60000&&now-stamp<=900000;}
export function newestQuotes(previous,incoming,now=Date.now()){
 const old=new Map(previous.map(q=>[q.slug,q]));
 return incoming.map(q=>{const before=old.get(q.slug);if(!isCurrentQuote(before,now))return q;if(!isCurrentQuote(q,now))return before;if(quoteTime(before)<=quoteTime(q))return q;
  const kept={...before};
  if(Number.isFinite(q.change24h)&&q.change24h>-100)kept.change24h=(before.price/q.price*(1+q.change24h/100)-1)*100;
  for(const field of ['marketCap','volume24h','circulatingSupply'])if(!(kept[field]>0)&&q[field]>0)kept[field]=q[field];
  return kept;
 });
}
export function quoteFromHistory(quote,chart,now=Date.now()){
 const last=chart?.points?.at(-1);
 if(!last||quote&&quote.slug!==chart.slug)return quote;
 const candidate={...quote,slug:chart.slug,price:last[1],observedAt:last[0],source:chart.source};
 if(!isCurrentQuote(candidate,now)||isCurrentQuote(quote,now)&&quoteTime(quote)>=last[0])return quote;
 const baseline=quote?.price>0&&Number.isFinite(quote.change24h)&&quote.change24h>-100?quote.price/(1+quote.change24h/100):null;
 candidate.change24h=baseline?(candidate.price/baseline-1)*100:null;
 return candidate;
}
export function mergeObservations(history,samples,range,now=Date.now()){
 const start=now-rangeSeconds[range]*1000, rows=new Map();
 for(const p of [...history,...samples])if(Array.isArray(p)&&Number.isFinite(p[0])&&Number.isFinite(p[1])&&p[1]>0&&p[0]<=now+60000)rows.set(p[0],p[1]);
 const sorted=[...rows].sort((a,b)=>a[0]-b[0]),first=sorted.findIndex(p=>p[0]>=start);
 const includePrevious=first>0&&sorted[first][0]>start&&start-sorted[first-1][0]<=rangeSeconds[range]*50;
 return (first<0?[]:sorted.slice(includePrevious?first-1:first)).slice(-2000);
}
export function chartGeometry(points,width,height){
 const left=8,right=70,top=20,bottom=35,first=points[0][0],last=points.at(-1)[0];
 const prices=points.map(p=>p[1]),low=Math.min(...prices),high=Math.max(...prices),pad=Math.max((high-low)*.12,high*.0001);
 const min=low-pad,max=high+pad,plotWidth=width-left-right,plotHeight=height-top-bottom;
 return {left,right,top,bottom,min,max,x:t=>left+(t-first)/Math.max(last-first,1)*plotWidth,y:v=>top+(max-v)/(max-min)*plotHeight,first,last,plotWidth,plotHeight};
}
export function chartSegments(points,maxGap){let parts=[[]];for(const p of points){const part=parts.at(-1);if(part.length&&p[0]-part.at(-1)[0]>maxGap)parts.push([]);parts.at(-1).push(p);}return parts;}
if(typeof document!=='undefined'){
 const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)];
 const coin=document.body.dataset.market;let quote=null,points=[],chart=null,range='live',requestVersion=0,controller=null,refreshing=false,lastQuotes=[],historyFetchedAt=0,historyAttemptedAt=0,historyLoading=false,samples=[];
 const set=(selector,value)=>{const el=$(selector);if(el)el.textContent=value;};
 const age=q=>!isCurrentQuote(q);
 const compact=value=>typeof value==='number'&&Number.isFinite(value)?new Intl.NumberFormat('en-US',{style:'currency',currency:'USD',notation:'compact',maximumFractionDigits:2}).format(value):'—';
 function change(el,value){if(!el)return;el.textContent=changeText(value);el.classList.toggle('is-positive',value>0);el.classList.toggle('is-negative',value<0);}
 function convert(){const input=$('[data-convert-amount]');if(!input)return;const raw=input.value,amount=Number(raw),valid=raw.trim()!==''&&Number.isFinite(amount)&&amount>=0;
   const ready=quote&&!age(quote)&&quote.price>0;const result=valid&&ready?amount*quote.price:null;
   const output=$('[data-convert-output]');output.replaceChildren(document.createTextNode(result!==null&&Number.isFinite(result)?formatPrice(result):'—'));const unit=document.createElement('small');unit.textContent='USD';output.append(document.createTextNode(' '),unit);
   set('[data-convert-note]',!valid?'Enter a non-negative amount.':!ready?'Waiting for a current price.':'');
 }
 function applyQuote(q){q=newestQuotes(quote?[quote]:[],[q||{slug:coin,price:null}])[0];quote=q;const available=q?.price>0&&!age(q);set('[data-current-price]',available?formatPrice(q.price):'—');change($('[data-change24h]'),available?q.change24h:null);
   set('[data-quote-status]',available?(q.observedAt&&Date.now()-q.observedAt<=90000?'Live price':Date.now()-quoteTime(q)>300000?'Delayed price':'Latest price'):'Price unavailable');
   const time=$('[data-quote-time]'),stamp=quoteTime(q);if(time){time.textContent=stamp?'Updated '+new Date(stamp).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit',second:'2-digit'}):'';if(stamp)time.dateTime=new Date(stamp).toISOString();}
   $$('[data-stat]').forEach(el=>{const v=available?q[el.dataset.stat]:null;el.textContent=compact(v);el.closest('div').hidden=!(v>0);});
   // A feed without an exchange timestamp is sampled at its actual retrieval
   // time. Reusing a cached quote never creates an extra observation.
   if(available&&(!samples.length||stamp>samples.at(-1)[0]))samples=[...samples,[stamp,q.price]].filter(p=>p[0]>=Date.now()-3600000).slice(-250);
   if(chart)updateChart();convert();
 }
 async function refreshQuotes(){if(refreshing)return;refreshing=true;document.body.dataset.quotesState='loading';const button=$('[data-refresh-quotes]');if(button)button.disabled=true;
  try {const response=await fetch('/api/markets/quotes',{cache:'no-cache',signal:AbortSignal.timeout(30000)});if(!response.ok)throw Error('unavailable');const data=await response.json();
   if(!Array.isArray(data.quotes))throw Error('invalid');lastQuotes=newestQuotes(lastQuotes,data.quotes);let available=0;for(const q of lastQuotes){const good=q.price>0&&!age(q);if(good)available++;
    set('[data-row-price="'+q.slug+'"]',good?formatPrice(q.price):'Unavailable');change($('[data-row-change="'+q.slug+'"]'),good?q.change24h:null);if(q.slug===coin)applyQuote(q);}
   document.body.dataset.quotesState='ready';set('[data-directory-status]',available+' prices · USD · live updates every 15 seconds');
  }catch{document.body.dataset.quotesState='error';for(const q of lastQuotes){if(age(q)){set('[data-row-price="'+q.slug+'"]','Unavailable');change($('[data-row-change="'+q.slug+'"]'),null);}}set('[data-directory-status]','Price refresh is temporarily unavailable. Previously loaded values may be delayed. Try refreshing shortly.');if(coin){applyQuote(quote);set('[data-quote-status]',quote&&!age(quote)?'Refresh delayed':'Price unavailable');}}
  finally{refreshing=false;if(button)button.disabled=false;}
 }
 const NS='http://www.w3.org/2000/svg';function svgEl(tag,attrs,text){const e=document.createElementNS(NS,tag);for(const [k,v]of Object.entries(attrs))e.setAttribute(k,v);if(text)e.textContent=text;return e;}
 function updateChart(){
  if(!chart)return;points=mergeObservations(chart.points,samples,range);
  if(points.length<2)return;
  draw();const prices=points.map(p=>p[1]);
  set('[data-period-low]',formatPrice(Math.min(...prices)));set('[data-period-high]',formatPrice(Math.max(...prices)));
  set('[data-period-label]',range==='live'?'Last hour':{'1':'Past 24 hours','7':'Past 7 days','30':'Past month','365':'Past year'}[range]);
  change($('[data-range-change]'),chart.completeRange?(points.at(-1)[1]/points[0][1]-1)*100:null);
  set('[data-chart-status]',(range==='live'?'Last hour · ': '')+'Updates every 15 seconds'+(chart.coarseSampling?' · 4-hour intervals':'')+(chart.completeRange?'':' · Partial history'));
 }
 function draw(){if(!chart||points.length<2)return;const svg=$('[data-chart-svg]'),box=$('[data-chart]'),w=box.clientWidth,h=box.clientHeight,g=chartGeometry(points,w,h);svg.replaceChildren();svg.setAttribute('viewBox',`0 0 ${w} ${h}`);
  const ink='var(--oath-c-8e8c86,#626262)',blue='#527bff';
  const defs=svgEl('defs',{}),gradient=svgEl('linearGradient',{id:'market-area',x1:0,y1:0,x2:0,y2:1});gradient.append(svgEl('stop',{offset:'0%','stop-color':blue,'stop-opacity':'.17'}),svgEl('stop',{offset:'100%','stop-color':blue,'stop-opacity':'0'}));defs.append(gradient);svg.append(defs);
  for(let i=0;i<4;i++){const y=g.top+g.plotHeight*i/3,value=g.max-(g.max-g.min)*i/3;svg.append(svgEl('line',{x1:g.left,y1:y,x2:w-g.right,y2:y,stroke:'currentColor',opacity:'.07'}),svgEl('text',{x:w-2,y:y+4,fill:ink,'text-anchor':'end','font-size':11,'font-family':'Instrument Sans'},formatChartPrice(value,g.max-g.min)));}
  const intervals=points.slice(1).map((p,i)=>p[0]-points[i][0]).sort((a,b)=>a-b),typical=intervals[Math.floor(intervals.length/2)];
  for(const segment of chartSegments(points,typical*4)){const line=segment.map((p,i)=>(i?'L':'M')+g.x(p[0]).toFixed(2)+','+g.y(p[1]).toFixed(2)).join(' ');if(segment.length>1){svg.append(svgEl('path',{d:line+` L${g.x(segment.at(-1)[0])},${h-g.bottom} L${g.x(segment[0][0])},${h-g.bottom} Z`,fill:'url(#market-area)'}));}svg.append(svgEl('path',{d:line,fill:'none',stroke:blue,'stroke-width':2.5,'stroke-linejoin':'round','stroke-linecap':'round'}));}
  [0,.5,1].forEach((fraction,i)=>{const t=g.first+(g.last-g.first)*fraction,short=range==='live'||(range==='1'&&w<480);svg.append(svgEl('text',{x:g.left+g.plotWidth*fraction,y:h-8,fill:ink,'font-size':11,'font-family':'Instrument Sans','text-anchor':i===0?'start':i===2?'end':'middle'},new Date(t)[short?'toLocaleTimeString':'toLocaleDateString']('en-US',short?{hour:'2-digit',minute:'2-digit'}:range==='1'?{hour:'2-digit',minute:'2-digit',month:'short',day:'numeric'}:{month:'short',day:'numeric'})));});
  const latest=points.at(-1);svg.append(svgEl('circle',{cx:g.x(latest[0]),cy:g.y(latest[1]),r:4,fill:blue,'data-latest-point':'','data-timestamp':latest[0],'data-price':latest[1]}));
  const cross=svgEl('line',{y1:g.top,y2:h-g.bottom,stroke:blue,'stroke-dasharray':'3 4',visibility:'hidden'}),dot=svgEl('circle',{r:4,fill:blue,stroke:'var(--oath-c-0a0a0b,#fff)','stroke-width':2,visibility:'hidden'});svg.append(cross,dot);let selected=points.length-1;
  const tooltip=$('[data-chart-tooltip]');function inspect(i){selected=Math.max(0,Math.min(points.length-1,i));const p=points[selected],x=g.x(p[0]),date=new Date(p[0]).toLocaleString([],{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit',...(range==='365'?{year:'numeric'}:{})});cross.setAttribute('x1',x);cross.setAttribute('x2',x);cross.setAttribute('visibility','visible');dot.setAttribute('cx',x);dot.setAttribute('cy',g.y(p[1]));dot.setAttribute('visibility','visible');tooltip.replaceChildren(document.createTextNode(formatChartPrice(p[1],g.max-g.min)));const small=document.createElement('small');small.textContent=date;tooltip.append(small);tooltip.hidden=false;tooltip.style.left=Math.max(0,Math.min(w-200,x+12))+'px';set('[data-chart-point]',formatChartPrice(p[1],g.max-g.min)+' · '+date);}
  box.onpointermove=e=>{const x=e.clientX-box.getBoundingClientRect().left,t=g.first+(x-g.left)/g.plotWidth*(g.last-g.first);let best=0;for(let i=1;i<points.length;i++)if(Math.abs(points[i][0]-t)<Math.abs(points[best][0]-t))best=i;inspect(best);};
  box.onpointerleave=()=>{cross.setAttribute('visibility','hidden');dot.setAttribute('visibility','hidden');tooltip.hidden=true;set('[data-chart-point]','Historical prices in USD');};
  box.onkeydown=e=>{if(!['ArrowLeft','ArrowRight','Home','End'].includes(e.key))return;e.preventDefault();inspect(e.key==='Home'?0:e.key==='End'?points.length-1:selected+(e.key==='ArrowLeft'?-1:1));};
 }
 async function loadHistory(background=false){if(!coin)return;const version=++requestVersion;controller?.abort();controller=new AbortController();const activeController=controller;const timeout=setTimeout(()=>activeController.abort(),28000);const box=$('[data-chart]'),svg=$('[data-chart-svg]'),message=$('[data-chart-message]');historyLoading=true;historyAttemptedAt=Date.now();
  if(!background||!chart){box.onpointermove=box.onpointerleave=box.onkeydown=null;chart=null;points=[];svg.setAttribute('hidden','');message.hidden=false;message.textContent='Loading price history…';$('[data-chart-tooltip]').hidden=true;set('[data-range-change]','');set('[data-period-low]','—');set('[data-period-high]','—');set('[data-chart-point]','Price in USD');set('[data-chart-status]','Loading chart…');}box.setAttribute('aria-busy','true');$('[data-chart-retry]').hidden=true;
  try{const response=await fetch('/api/markets/chart/'+coin+'?days='+range,{cache:'no-cache',signal:activeController.signal});if(!response.ok)throw Error('unavailable');const data=await response.json();if(version!==requestVersion)return;if(data.slug!==coin||data.range!==range||!Array.isArray(data.points)||data.points.length<2)throw Error('invalid');chart=data;historyFetchedAt=Date.now();message.hidden=true;svg.removeAttribute('hidden');const latest=quoteFromHistory(quote,data);if(latest!==quote)applyQuote(latest);else updateChart();}
  catch{if(version===requestVersion){if(!chart){message.textContent='Price history is temporarily unavailable.';set('[data-chart-status]','Retrying automatically.');}else set('[data-chart-status]','Chart refresh delayed. Retrying automatically.');$('[data-chart-retry]').hidden=false;}}
  finally{clearTimeout(timeout);if(version===requestVersion){historyLoading=false;box.setAttribute('aria-busy','false');}}
 }
 $$('[data-range]').forEach(button=>button.addEventListener('click',()=>{range=button.dataset.range;$$('[data-range]').forEach(b=>b.setAttribute('aria-pressed',String(b===button)));loadHistory();}));
 $('[data-chart-retry]')?.addEventListener('click',()=>loadHistory());$('[data-convert-amount]')?.addEventListener('input',convert);$('[data-refresh-quotes]')?.addEventListener('click',refreshQuotes);
 $('[data-coin-picker]')?.addEventListener('change',e=>{location.href='/prices/'+e.target.value;});
 $('[data-market-search]')?.addEventListener('input',e=>{const query=e.target.value.trim().toLowerCase();let count=0;$$('[data-coin-row]').forEach(row=>{row.hidden=!row.dataset.keywords.includes(query);if(!row.hidden)count++;});set('[data-market-count]',count+' markets');$('[data-market-empty]').hidden=count!==0;});
 if(coin){new ResizeObserver(()=>draw()).observe($('[data-chart]'));loadHistory();}
 const refresh=()=>{if(document.hidden)return;refreshQuotes();if(coin&&!historyLoading&&Date.now()-historyAttemptedAt>60000&&(!chart||Date.now()-historyFetchedAt>(range==='live'?60000:300000)))loadHistory(true);};
 refreshQuotes();setInterval(refresh,15000);document.addEventListener('visibilitychange',refresh);window.addEventListener('online',refresh);
}
