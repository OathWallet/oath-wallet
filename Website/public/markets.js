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
export function chartGeometry(points,width,height){
 const left=8,right=70,top=20,bottom=35,first=points[0][0],last=points.at(-1)[0];
 const prices=points.map(p=>p[1]),low=Math.min(...prices),high=Math.max(...prices),pad=Math.max((high-low)*.12,high*.0001);
 const min=low-pad,max=high+pad,plotWidth=width-left-right,plotHeight=height-top-bottom;
 return {left,right,top,bottom,min,max,x:t=>left+(t-first)/Math.max(last-first,1)*plotWidth,y:v=>top+(max-v)/(max-min)*plotHeight,first,last,plotWidth,plotHeight};
}
export function chartSegments(points,maxGap){let parts=[[]];for(const p of points){const part=parts.at(-1);if(part.length&&p[0]-part.at(-1)[0]>maxGap)parts.push([]);parts.at(-1).push(p);}return parts;}
if(typeof document!=='undefined'){
 const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)];
 const coin=document.body.dataset.market;let quote=null,points=[],chart=null,range='1',requestVersion=0,controller=null,refreshing=false,lastQuotes=[],historyFetchedAt=0;
 const set=(selector,value)=>{const el=$(selector);if(el)el.textContent=value;};
 const age=q=>!quoteTime(q)||Date.now()-quoteTime(q)>900000;
 const compact=value=>typeof value==='number'&&Number.isFinite(value)?new Intl.NumberFormat('en-US',{style:'currency',currency:'USD',notation:'compact',maximumFractionDigits:2}).format(value):'—';
 function change(el,value){if(!el)return;el.textContent=changeText(value);el.classList.toggle('is-positive',value>0);el.classList.toggle('is-negative',value<0);}
 function convert(){const input=$('[data-convert-amount]');if(!input)return;const raw=input.value,amount=Number(raw),valid=raw.trim()!==''&&Number.isFinite(amount)&&amount>=0;
   const ready=quote&&!age(quote)&&quote.price>0;const result=valid&&ready?amount*quote.price:null;
   const output=$('[data-convert-output]');output.replaceChildren(document.createTextNode(result!==null&&Number.isFinite(result)?formatPrice(result):'—'));const unit=document.createElement('small');unit.textContent='USD';output.append(document.createTextNode(' '),unit);
   set('[data-convert-note]',!valid?'Enter a non-negative amount.':!ready?'A current price is unavailable.':'Indicative value. Fees and execution prices can differ.');
 }
 function applyQuote(q){quote=q;const available=q?.price>0&&!age(q);set('[data-current-price]',available?formatPrice(q.price):'—');change($('[data-change24h]'),available?q.change24h:null);
   set('[data-quote-status]',available?(!q.observedAt?'Indicative price':Date.now()-q.observedAt>300000?'Delayed quote':'Latest price'):'Price unavailable');
   const time=$('[data-quote-time]'),stamp=quoteTime(q);if(time){time.textContent=stamp?(q.observedAt?'Observed ':'Retrieved ')+new Date(stamp).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'})+' · '+q.source:'';if(stamp)time.dateTime=new Date(stamp).toISOString();}
   $$('[data-stat]').forEach(el=>{const v=available?q[el.dataset.stat]:null;el.textContent=['marketCap','volume24h'].includes(el.dataset.stat)?compact(v):formatPrice(v);});convert();
 }
 async function refreshQuotes(){if(refreshing)return;refreshing=true;const button=$('[data-refresh-quotes]');if(button)button.disabled=true;
  try {const response=await fetch('/api/markets/quotes',{cache:'no-cache',signal:AbortSignal.timeout(30000)});if(!response.ok)throw Error('unavailable');const data=await response.json();
   if(!Array.isArray(data.quotes))throw Error('invalid');lastQuotes=data.quotes;let available=0;for(const q of data.quotes){const good=q.price>0&&!age(q);if(good)available++;
    set('[data-row-price="'+q.slug+'"]',good?formatPrice(q.price):'Unavailable');change($('[data-row-change="'+q.slug+'"]'),good?q.change24h:null);if(q.slug===coin)applyQuote(q);}
   set('[data-directory-status]',available+' of '+data.quotes.length+' prices available · refreshed '+new Date(data.fetchedAt).toLocaleTimeString([],{hour:'2-digit',minute:'2-digit'})+' · USD');
  }catch{for(const q of lastQuotes){if(age(q)){set('[data-row-price="'+q.slug+'"]','Unavailable');change($('[data-row-change="'+q.slug+'"]'),null);}}set('[data-directory-status]','Price refresh is temporarily unavailable. Previously loaded values may be delayed. Try refreshing shortly.');if(coin){applyQuote(quote);set('[data-quote-status]',quote&&!age(quote)?'Refresh delayed':'Price unavailable');}}
  finally{refreshing=false;if(button)button.disabled=false;}
 }
 const NS='http://www.w3.org/2000/svg';function svgEl(tag,attrs,text){const e=document.createElementNS(NS,tag);for(const [k,v]of Object.entries(attrs))e.setAttribute(k,v);if(text)e.textContent=text;return e;}
 function draw(){if(!chart||points.length<2)return;const svg=$('[data-chart-svg]'),box=$('[data-chart]'),w=box.clientWidth,h=box.clientHeight,g=chartGeometry(points,w,h);svg.replaceChildren();svg.setAttribute('viewBox',`0 0 ${w} ${h}`);
  const ink='var(--oath-c-8e8c86,#626262)',blue='#527bff';
  const defs=svgEl('defs',{}),gradient=svgEl('linearGradient',{id:'market-area',x1:0,y1:0,x2:0,y2:1});gradient.append(svgEl('stop',{offset:'0%','stop-color':blue,'stop-opacity':'.17'}),svgEl('stop',{offset:'100%','stop-color':blue,'stop-opacity':'0'}));defs.append(gradient);svg.append(defs);
  for(let i=0;i<4;i++){const y=g.top+g.plotHeight*i/3,value=g.max-(g.max-g.min)*i/3;svg.append(svgEl('line',{x1:g.left,y1:y,x2:w-g.right,y2:y,stroke:'currentColor',opacity:'.07'}),svgEl('text',{x:w-2,y:y+4,fill:ink,'text-anchor':'end','font-size':11,'font-family':'Instrument Sans'},formatChartPrice(value,g.max-g.min)));}
  const intervals=points.slice(1).map((p,i)=>p[0]-points[i][0]).sort((a,b)=>a-b),typical=intervals[Math.floor(intervals.length/2)];
  for(const segment of chartSegments(points,typical*4)){const line=segment.map((p,i)=>(i?'L':'M')+g.x(p[0]).toFixed(2)+','+g.y(p[1]).toFixed(2)).join(' ');if(segment.length>1){svg.append(svgEl('path',{d:line+` L${g.x(segment.at(-1)[0])},${h-g.bottom} L${g.x(segment[0][0])},${h-g.bottom} Z`,fill:'url(#market-area)'}));}svg.append(svgEl('path',{d:line,fill:'none',stroke:blue,'stroke-width':2.5,'stroke-linejoin':'round','stroke-linecap':'round'}));}
  [0,.5,1].forEach((fraction,i)=>{const t=g.first+(g.last-g.first)*fraction;svg.append(svgEl('text',{x:g.left+g.plotWidth*fraction,y:h-8,fill:ink,'font-size':11,'font-family':'Instrument Sans','text-anchor':i===0?'start':i===2?'end':'middle'},new Date(t)[range==='1'&&w<480?'toLocaleTimeString':'toLocaleDateString']('en-US',range==='1'?(w<480?{hour:'2-digit',minute:'2-digit'}:{hour:'2-digit',minute:'2-digit',month:'short',day:'numeric'}):{month:'short',day:'numeric'})));});
  const cross=svgEl('line',{y1:g.top,y2:h-g.bottom,stroke:blue,'stroke-dasharray':'3 4',visibility:'hidden'}),dot=svgEl('circle',{r:4,fill:blue,stroke:'var(--oath-c-0a0a0b,#fff)','stroke-width':2,visibility:'hidden'});svg.append(cross,dot);let selected=points.length-1;
  const tooltip=$('[data-chart-tooltip]');function inspect(i){selected=Math.max(0,Math.min(points.length-1,i));const p=points[selected],x=g.x(p[0]),date=new Date(p[0]).toLocaleString([],{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit',...(range==='365'?{year:'numeric'}:{})});cross.setAttribute('x1',x);cross.setAttribute('x2',x);cross.setAttribute('visibility','visible');dot.setAttribute('cx',x);dot.setAttribute('cy',g.y(p[1]));dot.setAttribute('visibility','visible');tooltip.replaceChildren(document.createTextNode(formatChartPrice(p[1],g.max-g.min)));const small=document.createElement('small');small.textContent=date;tooltip.append(small);tooltip.hidden=false;tooltip.style.left=Math.max(0,Math.min(w-200,x+12))+'px';set('[data-chart-point]',formatChartPrice(p[1],g.max-g.min)+' · '+date);}
  box.onpointermove=e=>{const x=e.clientX-box.getBoundingClientRect().left,t=g.first+(x-g.left)/g.plotWidth*(g.last-g.first);let best=0;for(let i=1;i<points.length;i++)if(Math.abs(points[i][0]-t)<Math.abs(points[best][0]-t))best=i;inspect(best);};
  box.onpointerleave=()=>{cross.setAttribute('visibility','hidden');dot.setAttribute('visibility','hidden');tooltip.hidden=true;set('[data-chart-point]','Historical prices in USD');};
  box.onkeydown=e=>{if(!['ArrowLeft','ArrowRight','Home','End'].includes(e.key))return;e.preventDefault();inspect(e.key==='Home'?0:e.key==='End'?points.length-1:selected+(e.key==='ArrowLeft'?-1:1));};
 }
 async function loadHistory(){if(!coin)return;const version=++requestVersion;controller?.abort();controller=new AbortController();const activeController=controller;const timeout=setTimeout(()=>activeController.abort(),28000);const box=$('[data-chart]'),svg=$('[data-chart-svg]'),message=$('[data-chart-message]');
  box.onpointermove=box.onpointerleave=box.onkeydown=null;chart=null;points=[];svg.setAttribute('hidden','');message.hidden=false;message.textContent='Loading price history…';box.setAttribute('aria-busy','true');$('[data-chart-tooltip]').hidden=true;$('[data-chart-retry]').hidden=true;set('[data-range-change]','');set('[data-chart-point]','Historical prices in USD');set('[data-chart-status]','Fetching real historical observations.');
  try{const response=await fetch('/api/markets/chart/'+coin+'?days='+range,{signal:activeController.signal});if(!response.ok)throw Error('unavailable');const data=await response.json();if(version!==requestVersion)return;if(data.slug!==coin||data.days!==Number(range)||!Array.isArray(data.points)||data.points.length<2)throw Error('invalid');chart=data;historyFetchedAt=Date.now();points=data.points;message.hidden=true;svg.removeAttribute('hidden');draw();change($('[data-range-change]'),data.change);set('[data-chart-status]',data.source+' · '+points.length+' observations'+(data.coarseSampling?' · 4-hour sampling':'')+(data.completeRange?'':' · Partial history')+' · latest '+new Date(data.observedAt).toLocaleString([],{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'}));}
  catch{if(version===requestVersion){message.textContent='Price history is temporarily unavailable.';set('[data-chart-status]','Try another period or retry shortly.');$('[data-chart-retry]').hidden=false;}}
  finally{clearTimeout(timeout);if(version===requestVersion)box.setAttribute('aria-busy','false');}
 }
 $$('[data-range]').forEach(button=>button.addEventListener('click',()=>{range=button.dataset.range;$$('[data-range]').forEach(b=>b.setAttribute('aria-pressed',String(b===button)));loadHistory();}));
 $('[data-chart-retry]')?.addEventListener('click',loadHistory);$('[data-convert-amount]')?.addEventListener('input',convert);$('[data-refresh-quotes]')?.addEventListener('click',refreshQuotes);
 $('[data-coin-picker]')?.addEventListener('change',e=>{location.href='/prices/'+e.target.value;});
 $('[data-market-search]')?.addEventListener('input',e=>{const query=e.target.value.trim().toLowerCase();let count=0;$$('[data-coin-row]').forEach(row=>{row.hidden=!row.dataset.keywords.includes(query);if(!row.hidden)count++;});set('[data-market-count]',count+' markets');$('[data-market-empty]').hidden=count!==0;});
 if(coin){new ResizeObserver(()=>draw()).observe($('[data-chart]'));loadHistory();}
 refreshQuotes();setInterval(()=>{if(!document.hidden){refreshQuotes();if(chart&&Date.now()-historyFetchedAt>300000)loadHistory();}},60000);
}
