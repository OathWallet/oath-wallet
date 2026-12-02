import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import worker from '../src/index.js';
import data from '../src/help/content.json' with {type:'json'};
import {article} from '../src/help/render.js';
const slugs = ['find-missing-transfer','xrp-exchange-deposit-missing-tag','solana-token-account-owner'];
const env = {ASSETS:{async fetch(request) {
  const path = new URL(request.url).pathname;
  try { return new Response(await readFile(new URL('../public' + path, import.meta.url)),{headers:{'Content-Type':path.endsWith('.js')?'text/javascript':'text/plain'}}); }
  catch { return new Response('Missing',{status:404}); }
}}};

test('transfer guidance is discoverable with consistent HTML and Markdown through the public worker', async () => {
  const sitemap = await (await worker.fetch(new Request('https://help.oathwallet.org/sitemap.xml'),env)).text();
  for (const slug of slugs) {
    const url = 'https://help.oathwallet.org/articles/' + slug;
    const html = await worker.fetch(new Request(url),env);
    const markdown = await worker.fetch(new Request(url,{headers:{Accept:'text/markdown'}}),env);
    assert.equal(html.status,200);
    assert.equal(markdown.status,200);
    assert.match(markdown.headers.get('content-type'),/markdown/);
    const htmlText = await html.text(), md = await markdown.text();
    assert.ok(sitemap.includes('<loc>' + url + '</loc>'));
    assert.ok(htmlText.includes('rel="canonical" href="' + url + '"'));
    assert.match(htmlText,/synthetic/);
    assert.match(md,/synthetic/);
    for (const match of md.matchAll(/Read: \[([^\]]+)\]\((https:\/\/[^)]+)\)/g)) {
      assert.ok(htmlText.includes('href="' + match[2] + '"'),match[2]);
      assert.equal((await worker.fetch(new Request(match[2]),env)).status,200,match[2]);
    }
  }
});

test('Help link formatting escapes content and does not accept an off-site read link', () => {
  const guide = data.articles.find(a => a.slug === slugs[0]);
  const html = article(data,{...guide,body:[
    'Read: [<script>bad</script>](https://help.oathwallet.org/articles/transaction-status)',
    'Read: [unsafe](https://help.oathwallet.org.evil.example/path)',
    'Read: [unsafe](javascript:alert(1))'
  ]});
  assert.match(html,/&lt;script&gt;bad/);
  assert.doesNotMatch(html,/href="https:\/\/help.oathwallet.org.evil|href="javascript:/);
});

test('analytics endpoint precedes subdomain page routers and retains HTTPS policy', async () => {
  for (const host of ['oathwallet.org','help.oathwallet.org','articles.oathwallet.org']) {
    const request = new Request('https://' + host + '/_events',{method:'POST',headers:{origin:'https://' + host,dnt:'1'},body:'{}'});
    const response = await worker.fetch(request,env);
    assert.equal(response.status,202);
    assert.equal(response.headers.get('Strict-Transport-Security'),'max-age=31536000; includeSubDomains; preload');
    const script = await worker.fetch(new Request('https://' + host + '/visitor-events.js'),env);
    assert.equal(script.status,200);
    assert.match(script.headers.get('content-type'),/javascript/);
  }
});
