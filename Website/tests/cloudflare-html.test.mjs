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

test('the live audit retries one transport failure with fresh bytes and preserves HTTP and persistent failures',()=>{
 const checks=runLiveAudit(`
from types import SimpleNamespace
from unittest.mock import patch
ok=SimpleNamespace(returncode=0,stderr='',stdout='complete\\n200\\nhttps://oathwallet.org/\\n\\ntext/html')
results=[]
for code in (28,35,56):
    failed=SimpleNamespace(returncode=code,stderr='transport failure',stdout='partial')
    with patch.object(module.subprocess,'run',side_effect=[failed,ok]) as run, patch.object(module.time,'sleep'):
        result=module.fetch('https://oathwallet.org/')
        assert result[-1]=='complete' and run.call_count==2
        assert run.call_args_list[0]==run.call_args_list[1]
    with patch.object(module.subprocess,'run',return_value=failed) as run, patch.object(module.time,'sleep'):
        try: module.fetch('https://oathwallet.org/')
        except RuntimeError: pass
        else: raise AssertionError('persistent failure was accepted')
        assert run.call_count==2
    results.append(code)
for status in (403,404,429,503):
    response=SimpleNamespace(returncode=0,stderr='',stdout=f'error\\n{status}\\nhttps://oathwallet.org/\\n\\ntext/html')
    with patch.object(module.subprocess,'run',return_value=response) as run:
        assert module.fetch('https://oathwallet.org/')[0]==status and run.call_count==1
print(json.dumps(results))
`,[]);
 assert.deepEqual(checks,[28,35,56]);
});

test('crawler probes close timed-out reads, retry once with the same identity, and preserve HTTP failures',()=>{
 const result=runLiveAudit(`
from unittest.mock import patch
from urllib.error import HTTPError,URLError
spec=importlib.util.spec_from_file_location('crawler','scripts/check-search-crawlers.py')
crawler=importlib.util.module_from_spec(spec);spec.loader.exec_module(crawler)
class Response:
    status=200;headers={};url='https://oathwallet.org/'
    def __init__(self,fail=False): self.fail=fail;self.closed=False
    def __enter__(self): return self
    def __exit__(self,*args): self.closed=True
    def read(self):
        if self.fail: raise TimeoutError('read timeout')
        return b'complete'
first=Response(True);second=Response()
with patch.object(crawler.urllib.request,'urlopen',side_effect=[first,second]) as call,patch.object(crawler.time,'sleep'):
    assert crawler.get(Response.url,'Cloudflare-AI-Search')[2]=='complete'
    assert first.closed and second.closed and call.call_count==2
    assert call.call_args_list[0]==call.call_args_list[1]
for error,count in [(TimeoutError('timeout'),2),(URLError(TimeoutError('timeout')),2),(HTTPError(Response.url,403,'Denied',{},None),1)]:
    with patch.object(crawler.urllib.request,'urlopen',side_effect=error) as call,patch.object(crawler.time,'sleep'):
        try: crawler.get(Response.url,'Cloudflare-AI-Search')
        except type(error): pass
        else: raise AssertionError('failure was accepted')
        assert call.call_count==count
print(json.dumps({'passed':True}))
`,[]);
 assert.equal(result.passed,true);
});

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
