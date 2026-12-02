// Publication date of the shared token-page content and metadata, not a claim
// that each token was reviewed. Advance when that shared content changes; never
// substitute the build/request clock, which would make every sync recrawl it.
export const tokenTemplateUpdated = '2026-12-02';

export function tokenPageUpdated(sourceUpdated, ...contentUpdates) {
  if (!sourceUpdated) throw new Error('Token catalog publication date is required');
  const dates = [tokenTemplateUpdated, sourceUpdated, ...contentUpdates].filter(value => value !== undefined);
  for (const date of dates) {
    if (typeof date !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(date) ||
        !Number.isFinite(Date.parse(date)) || new Date(date).toISOString().slice(0, 10) !== date) {
      throw new Error('Invalid token publication date');
    }
  }
  return dates.sort().at(-1);
}
