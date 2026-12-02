import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {createRequire} from 'node:module';
import {handleHelp} from '../src/help/index.js';
import {handleNewsletter} from '../src/newsletter.js';
import {publicLinksUpdatedAt} from '../src/public-links.js';

// Use the Workers runtime shipped with our pinned Wrangler, including its real
// streaming HTML parser. A string-replacement mock would miss URL escaping bugs.
const {Miniflare, convertV4MiniflareOptions} = createRequire(import.meta.resolve('wrangler'))('miniflare');

test('indexed subdomain links keep their document host and public response boundaries', async () => {
  const source = await readFile(new URL('../src/public-links.js', import.meta.url), 'utf8');
  const runtime = new Miniflare(convertV4MiniflareOptions({name: 'public-links-test', compatibilityDate: '2026-09-22', modules: [
    {type: 'ESModule', path: 'index.js', contents: `import {applyPublicLinks} from './public-links.js';
    export default {async fetch(input) {
      const request = new Request(input.headers.get('X-Test-URL'), {method: input.headers.get('X-Test-Method') || 'GET'});
      const response = new Response(await input.text(), {status: Number(input.headers.get('X-Test-Status') || 200), headers: {
        'Content-Type': input.headers.get('X-Test-Type') || 'text/html; charset=utf-8',
        'Cache-Control': input.headers.get('X-Test-Cache') || 'public, max-age=60',
        'Content-Security-Policy': "default-src 'self'", 'ETag': 'original'
      }});
      return applyPublicLinks(request, response);
    }};`}, {type: 'ESModule', path: 'public-links.js', contents: source}]}));
  const rewrite = (url, body, headers = {}) => runtime.dispatchFetch('http://localhost/', {
    method: 'POST', body, headers: {'X-Test-URL': url, ...headers},
  });
  try {
    const url = 'https://help.oathwallet.org/articles/use-tron';
    const original = await (await handleHelp(new Request(url), {})).text();
    const result = await rewrite(url, original);
    const html = await result.text();
    assert.match(html, /href="https:\/\/help\.oathwallet\.org\/articles\/find-missing-transfer"/);
    assert.doesNotMatch(html, /<a\b[^>]*href="\/(?!\/)/);
    assert.equal(result.headers.get('Content-Security-Policy'), "default-src 'self'");
    assert.equal(result.headers.get('Cache-Control'), 'public, max-age=60');
    assert.equal(result.headers.get('ETag'), null);

    const archiveURL = 'https://articles.oathwallet.org/';
    const archive = await readFile(new URL('../public/articles.html', import.meta.url), 'utf8');
    const archiveHTML = await (await rewrite(archiveURL, archive)).text();
    for (const binding of ['{{ featured.href }}', '{{ a.href }}']) {
      assert.ok(archive.includes(`href="${binding}"`));
      assert.ok(archiveHTML.includes(`href="${binding}"`), `${binding} must reach the client renderer intact`);
    }
    const templateLinks = '<a href="{{ home }}">Home</a><a href="{{ l.href }}">Navigation</a>'
      + '<a href="/guides/{{ slug }}">Guide</a><a href="/real-page">Real page</a>';
    const templateHTML = await (await rewrite(archiveURL, templateLinks)).text();
    for (const binding of ['{{ home }}', '{{ l.href }}', '/guides/{{ slug }}']) {
      assert.ok(templateHTML.includes(`href="${binding}"`));
    }
    assert.ok(templateHTML.includes('href="https://articles.oathwallet.org/real-page"'));

    const newsURL = 'https://news.oathwallet.org/';
    const news = await handleNewsletter(new Request(newsURL), {ASSETS: {fetch: async () =>
      new Response(await readFile(new URL('../public/news/index.html', import.meta.url)), {headers: {'Content-Type': 'text/html'}})}});
    assert.equal(news.headers.get('Cache-Control'), 'no-store');
    const newsHTML = await news.text();
    assert.match(newsHTML, /href="https:\/\/news\.oathwallet\.org\/admin"/);
    assert.doesNotMatch(newsHTML, /<a\b[^>]*href="\/(?!\/)/);
    assert.equal(await (await rewrite(newsURL, newsHTML, {'X-Test-Cache': 'no-store'})).text(), newsHTML);

    const links = '<a href="../guide?x=1&amp;y=2">Guide</a><a href="#steps">Steps</a>'
      + '<a href="https://oathwallet.org/security">Security</a><a href="mailto:team@example.com">Email</a>'
      + '<a href="oath://open">Open</a><a href="//example.com/guide">External</a>'
      + '<script>const example = \'<a href="/unchanged">\';</script>';
    for (const host of ['help', 'articles', 'news']) {
      const output = await (await rewrite(`https://${host}.oathwallet.org/articles/current`, links)).text();
      assert.ok(output.includes(`href="https://${host}.oathwallet.org/guide?x=1&amp;y=2"`), output);
      for (const preserved of ['href="#steps"', 'href="https://oathwallet.org/security"',
        'href="mailto:team@example.com"', 'href="oath://open"', 'const example = \'<a href="/unchanged">\';']) assert.ok(output.includes(preserved));
      assert.ok(output.includes('href="https://example.com/guide"'));
    }
    for (const headers of [{'X-Test-Cache': 'no-store'}, {'X-Test-Cache': 'private, max-age=60'},
      {'X-Test-Status': '404'}, {'X-Test-Type': 'text/markdown'}, {'X-Test-Method': 'HEAD'}, {'X-Test-Method': 'POST'}]) {
      const response = await rewrite(url, links, headers);
      assert.equal(await response.text(), links);
      assert.equal(response.headers.get('ETag'), 'original');
    }
    for (const host of ['oathwallet.org', 'example.com']) {
      assert.equal(await (await rewrite(`https://${host}/articles/current`, links)).text(), links);
    }
    const sitemap = '<urlset><url><loc>https://help.oathwallet.org/</loc><lastmod>2026-12-01</lastmod></url>'
      + '<url><loc>https://help.oathwallet.org/articles/newer</loc><lastmod>2026-12-03</lastmod></url>'
      + '<url><loc>https://help.oathwallet.org/articles/undated</loc></url></urlset>';
    for (const host of ['help', 'articles', 'news']) {
      const response = await rewrite(`https://${host}.oathwallet.org/sitemap.xml`, sitemap, {'X-Test-Type': 'application/xml', 'X-Test-Cache': 'no-store'});
      const xml = await response.text();
      assert.equal(xml.split(`<lastmod>${publicLinksUpdatedAt}</lastmod>`).length - 1, 2);
      assert.ok(xml.includes('<lastmod>2026-12-03</lastmod>'));
      assert.equal(xml.match(/<loc>/g).length, 3);
      assert.equal(response.headers.get('Content-Type'), 'application/xml');
      assert.equal(response.headers.get('Cache-Control'), 'no-store');
      assert.equal(await (await rewrite(`https://${host}.oathwallet.org/sitemap.xml`, xml, {'X-Test-Type': 'application/xml'})).text(), xml);
    }
  } finally { await runtime.dispose(); }
});
