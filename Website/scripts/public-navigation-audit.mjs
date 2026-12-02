import assert from 'node:assert/strict';

export function verifyPublicNavigation(html, url) {
  // These two archive bindings are resolved by Dynamic Components. Ordinary
  // server-rendered navigation still needs an absolute URL for search ingestion.
  const navigation = url === 'https://articles.oathwallet.org/'
    ? html.replace(/\bhref=(["'])\{\{\s*(?:featured|a)\.href\s*\}\}\1/g, '')
    : html;
  assert.doesNotMatch(navigation, /<a\b[^>]*\bhref=["'](?![a-z][a-z\d+.-]*:|#|["'])[^"']+/i,
    url + ' relative navigation loses its host during search ingestion');
  assert.doesNotMatch(html, /<a\b[^>]*\bhref=["'][^"']*%7b%7b/i,
    url + ' escaped template binding creates a literal broken link');
}
