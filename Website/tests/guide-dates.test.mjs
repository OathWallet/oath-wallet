import assert from 'node:assert/strict';
import test from 'node:test';
import {readFile} from 'node:fs/promises';
import slugs from '../content/current-guide-slugs.json' with {type:'json'};
import source from '../content/published-source-release.json' with {type:'json'};
import migrations from '../content/wallet-migrations.json' with {type:'json'};
import withdrawals from '../content/exchange-withdrawals.json' with {type:'json'};
import catalog from '../content/compatibility/catalog.json' with {type:'json'};

const read = path => readFile(new URL('../' + path, import.meta.url), 'utf8');
const longDate = day => new Date(day + 'T00:00:00Z').toLocaleDateString('en-US', {
  dateStyle: 'long', timeZone: 'UTC'
});

// The original vendor review and screenshot dates have separate provenance.
test('guide source dates and compatibility links match the published evidence', async () => {
  const lab = JSON.parse(await read('content/compatibility/' + catalog.latest + '.json'));
  const checks = [
    ...withdrawals.guides.map(({slug}) => [slug, withdrawals.reviewedOn, false]),
    ...migrations.guides.map(({slug}) => [slug, migrations.checkedAt, true]),
    ['what-is-thorchain-swap-oath-wallet', source.checked_on, false],
  ];
  for (const [slug, date, migration] of checks) {
    const ref = source.version + ' (' + source.build + ')';
    for (const path of ['content/articles/' + slug + '/article.md', 'public/articles/' + slug + '.md']) {
      const text = (await read(path)).replaceAll('**', '');
      const review = text.split('\n').find(line => line.includes(ref) && /[Cc]hecked |[Ss]ource references (?:were )?updated/.test(line));
      assert.ok(review?.includes(longDate(date)), path + ' reference date');
      if (migration) {
        assert.ok(text.includes('[Read the ' + longDate(lab.published) + ' results](https://oathwallet.org/compatibility/' + lab.edition + ')'), path);
      }
    }
  }
});

test('current guide bylines and source labels agree with the release date', async () => {
  const date = longDate(source.checked_on);
  for (const slug of slugs) {
    const page = 'public/articles/' + slug;
    const html = await read(page + '.html');
    const md = await read(page + '.md');
    assert.ok(md.includes('· Updated ' + date), page);
    assert.ok(html.includes('Source references updated ' + date) ||
      html.includes('class="eyebrow">Updated ' + date), page);
  }
});
