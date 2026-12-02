import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {stripAgentSearchTags, stripCloudflareLabyrinth} from '../scripts/cloudflare-html.mjs';

const origin = 'https://oathwallet.org';
test('the asset check recognizes only the documented search tags in the head', () => {
  const tags = '<meta name="agent:instructions" content="Search public pages for Markdown excerpts.">'
    + '<meta name="agent:endpoint" content="https://oathwallet.org/.well-known/search?q={query}">'
    + '<meta name="agent:method" content="GET">'
    + '<meta name="agent:documentation" content="https://developers.cloudflare.com/ai-search/how-to/search-for-agents/">';
  const document = (head, body = '') => `<head>${head}<title>Oath</title></head><body>${body}</body>`;
  assert.equal(stripAgentSearchTags(document(tags), origin), document(''));
  assert.equal(stripAgentSearchTags(document(tags + tags), origin), document(tags));
  for (const changed of [
    document('', tags),
    document(tags.replace('oathwallet.org', 'other.example')),
    document(tags.replace('content="GET"', 'content="POST"')),
    document(tags.replace('name="agent:method"', 'data-extra="yes" name="agent:method"')),
  ]) assert.equal(stripAgentSearchTags(changed, origin), changed);
});
const trap = '<a href="https://oathwallet.org/cdn-cgi/content?id=example-123.abc_DEF" aria-hidden="true" rel="nofollow noopener" style="display: none !important; visibility: hidden !important"></a>';
const content = '<main><h1>Oath</h1><a href="/security">Security</a></main>';

test('only the known empty edge element is removed; Git content must still match', () => {
  assert.equal(stripCloudflareLabyrinth(content, origin), content);
  assert.equal(stripCloudflareLabyrinth(trap + content + trap, origin), content);
  assert.notEqual(stripCloudflareLabyrinth(trap + content.replace('Oath', 'Changed'), origin), content);
  for (const changed of [
    trap.replace('oathwallet.org', 'other.example'),
    trap.replace('/cdn-cgi/content', '/ordinary-page'),
    trap.replace('aria-hidden="true"', 'aria-hidden="false"'),
    trap.replace('nofollow noopener', 'noopener'),
    trap.replace('display: none', 'display: block'),
    trap.replace('></a>', '>Visible content</a>'),
    trap.replace('<a ', '<a onclick="alert(1)" '),
    trap.replace('example-123.abc_DEF', 'example&amp;extra=value'),
  ]) assert.equal(stripCloudflareLabyrinth(changed + content, origin), changed + content);
});

function runLiveAudit(code, input) {
  const result = spawnSync('python3', ['-c', `
import importlib.util, json, sys
sys.path.insert(0, 'scripts')
spec = importlib.util.spec_from_file_location('audit_search', 'scripts/audit-search.py')
module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
samples = json.load(sys.stdin)
${code}
`], {
    cwd: fileURLToPath(new URL('../', import.meta.url)),
    input: JSON.stringify(input), encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stderr);
  return JSON.parse(result.stdout);
}

test('the live link audit does not crawl Labyrinth and still checks ordinary nofollow links', () => {
  const links = runLiveAudit(`
results = []
for sample in samples:
    page = module.Page(); page.feed(sample); results.append(page.links)
print(json.dumps(results))
`, [
    trap + content,
    '<a rel="nofollow" href="/bug-bounty">Policy</a>',
    trap.replace('aria-hidden="true"', 'aria-hidden="false"'),
    trap.replace('oathwallet.org', 'other.example'),
    trap.replace('<a ', '<a data-other="true" '),
  ]);
  assert.deepEqual(links[0], ['/security']);
  assert.deepEqual(links[1], ['/bug-bounty']);
  for (const remaining of links.slice(2)) assert.equal(remaining.length, 1);
});

test('live pages keep their heading inside the content Cloudflare indexes', () => {
  const helpArticle = 'https://help.oathwallet.org/articles/report-bug';
  const main = '<main><h1>Wallet backup</h1></main>';
  const failures = runLiveAudit(`
results = []
for url, html in samples:
    module.fetch = lambda url: (200, url, '', 'text/html', html)
    results.append([issue for issue in module.audit(url)['issues'] if 'search content selector' in issue])
print(json.dumps(results))
`, [
    [origin, main],
    ['https://help.oathwallet.org/', main],
    ['https://articles.oathwallet.org/guide', main],
    [helpArticle, '<main><article><header><h1>Report a bug</h1></header></article></main>'],
    [helpArticle, '<main><article></article><h1>Report a bug</h1></main>'],
    [helpArticle, '<article><main><h1>Report a bug</h1></main></article>'],
    [origin, '<template>' + main + '</template><h1>Wallet backup</h1>'],
    [origin, '<main><h1>  </h1></main>'],
  ]);
  assert.deepEqual(failures.slice(0, 4), [[], [], [], []]);
  for (const [issue] of failures.slice(4, 6)) assert.match(issue, /"main article"/);
  for (const [issue] of failures.slice(6)) assert.match(issue, /"main"/);
});
