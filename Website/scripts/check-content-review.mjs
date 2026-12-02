import {readFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const root = new URL('../', import.meta.url);
export async function fingerprint(source) {
  let content = await readFile(new URL(source.file, root), 'utf8');
  if (source.helpSlug) {
    const article = JSON.parse(content).articles.find(item => item.slug === source.helpSlug);
    if (!article) throw new Error(`Missing Help article ${source.helpSlug}`);
    content = JSON.stringify(article);
  }
  return createHash('sha256').update(content).digest('hex');
}

export async function reviewStatus(record, today = new Date().toISOString().slice(0,10)) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(record.reviewedOn) || ![30,90].includes(record.intervalDays)) {
    throw new Error(`Invalid review date or cadence for ${record.url}`);
  }
  const due = new Date(record.reviewedOn + 'T00:00:00Z');
  due.setUTCDate(due.getUTCDate() + record.intervalDays);
  const dueOn = due.toISOString().slice(0,10);
  const changed = [];
  for (const source of record.sources) {
    if (await fingerprint(source) !== source.sha256) changed.push(source.file);
  }
  return {url:record.url, owner:record.owner, dueOn, overdue:today >= dueOn, changed};
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  const registry = JSON.parse(await readFile(new URL('../content/reviews/transfer-pilot.json', import.meta.url),'utf8'));
  const results = await Promise.all(registry.pages.map(page => reviewStatus(page)));
  console.log(JSON.stringify({checkedOn:new Date().toISOString().slice(0,10), pages:results.length, needsReview:results.filter(r=>r.overdue || r.changed.length)},null,2));
  if (results.some(r=>r.overdue || r.changed.length)) process.exitCode = 1;
}
