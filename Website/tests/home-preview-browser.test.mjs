import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium} from 'playwright';
import worker from '../src/index.js';

const origin = 'https://oathwallet.org';
const root = new URL('../public/', import.meta.url);
const types = {html:'text/html', css:'text/css', js:'application/javascript', json:'application/json',
  woff2:'font/woff2', webp:'image/webp', svg:'image/svg+xml', png:'image/png'};
const assets = {async fetch(request) {
  const path = new URL(request.url).pathname;
  try {
    const bytes = await readFile(new URL('.' + path, root));
    return new Response(bytes, {headers:{'Content-Type':types[path.split('.').pop()] || 'application/octet-stream'}});
  } catch { return new Response(null, {status:404}); }
}};

test('home preview fits the bezel and keeps the app controls visible on resize', async () => {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    for (const theme of ['dark','light']) {
      const page = await browser.newPage({colorScheme:theme, reducedMotion:'reduce'});
      await page.addInitScript(t=>localStorage.setItem('oath-theme',t),theme);
      await page.route('**/*',async route=>{
        const request = route.request();
        if (new URL(request.url()).origin !== origin || request.method() !== 'GET') return route.fulfill({status:204});
        const response = await worker.fetch(new Request(request.url(),{headers:request.headers()}),{ASSETS:assets});
        await route.fulfill({status:response.status, headers:Object.fromEntries(response.headers), body:Buffer.from(await response.arrayBuffer())});
      });
      await page.goto(origin+'/');
      await page.locator('.ow-chart rect').last().waitFor();
      await page.evaluate(()=>document.fonts.ready);
      // Node lacks the Cloudflare HTMLRewriter that adds the floating link in production.
      await page.addStyleTag({url:'/newsletter.css'});
      await page.addScriptTag({url:'/newsletter.js'});
      const notes = page.locator('.on-launcher');
      await notes.waitFor({state:'visible'});
      // Check the artwork in its own coordinates, independent of the enclosing scroll animation.
      for (const width of [1728,390,320]) {
        await page.setViewportSize({width,height:900});
        await page.waitForFunction(()=>{
          const art = document.querySelector('[data-home-preview]');
          const scale = new DOMMatrix(getComputedStyle(art).transform).a;
          return Math.abs(art.offsetWidth*scale - parseFloat(getComputedStyle(art.parentElement).width))<.05;
        });
        const layout = await page.evaluate(()=>{
          const screen = document.querySelector('[data-home-preview]');
          const el = q=>screen.querySelector(q);
          const frame = document.querySelector('[data-preview-device]');
          const viewport = screen.parentElement;
          return {
            overflow:document.documentElement.scrollWidth>innerWidth,
            clipped:frame.offsetHeight>document.querySelector('[data-preview-stage]').offsetHeight ||
              Math.abs(viewport.offsetWidth * 956/440 - viewport.offsetHeight)>2,
            font:document.fonts.check('700 58px OathBalance'),
            balanceFits:el('.ow-total').scrollWidth<=el('.ow-total').clientWidth,
            ticks:screen.querySelectorAll('.ow-chart rect').length,
            tabs:el('.ow-tabs').offsetTop,
            controls:el('.ow-actions').offsetTop+el('.ow-actions').offsetHeight,
            logos:[...screen.querySelectorAll('img')].filter(i=>i.naturalWidth>0).length
          };
        });
        assert.deepEqual(layout,{overflow:false,clipped:false,font:true,balanceFits:true,ticks:65,tabs:873,controls:848,logos:5},theme+' '+width);
      }
      // At the top of a phone viewport the fixed link would cover an asset value.
      for (const [width,height] of [[390,844],[320,740]]) {
        await page.setViewportSize({width,height});
        await page.evaluate(()=>window.scrollTo({top:0,behavior:'instant'}));
        await notes.waitFor({state:'hidden',timeout:3000});
        await page.locator('[data-preview-stage]').evaluate(el=>
          window.scrollBy({top:el.getBoundingClientRect().bottom-innerHeight+50,behavior:'instant'}));
        await notes.waitFor({state:'visible',timeout:3000});
        const device = await page.locator('[data-preview-device]').boundingBox();
        assert.ok((await notes.boundingBox()).y > device.y+device.height);
      }
      await page.close();
    }
  } finally { await browser.close(); }
});
