// Publication date of the shared token-page content and metadata, not a claim
// that each token was reviewed. Advance when that shared content changes; never
// substitute the build/request clock, which would make every sync recrawl it.
export const tokenTemplateUpdated = '2026-12-02T14:31:15.000Z';

export function tokenPageUpdated(sourceUpdated, ...contentUpdates) {
  if (!sourceUpdated) throw new Error('Token catalog publication date is required');
  const dates = [tokenTemplateUpdated, sourceUpdated, ...contentUpdates].filter(value => value !== undefined);
  for (const date of dates) {
    if (typeof date !== 'string' || !/^\d{4}-\d{2}-\d{2}(?:T\d{2}:\d{2}:\d{2}\.\d{3}Z)?$/.test(date) ||
        !Number.isFinite(Date.parse(date)) ||
        (date.length===10?new Date(date).toISOString().slice(0,10):new Date(date).toISOString()) !== date) {
      throw new Error('Invalid token publication date');
    }
  }
  return dates.reduce((latest,date)=>Date.parse(date)>Date.parse(latest)?date:latest);
}
