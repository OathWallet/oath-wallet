const subdomains = new Set(['help.oathwallet.org', 'articles.oathwallet.org', 'news.oathwallet.org']);
// Fixed publication revision, never the request time: sitemap crawlers need to
// refetch the changed navigation once, while later content dates stay intact.
export const publicLinksUpdatedAt = '2026-12-02T13:11:00.000Z';

// Multi-host search ingestion can resolve relative links against its primary
// source domain. Keep each public document's navigation tied to its own host.
export async function applyPublicLinks(request, response) {
  const url = new URL(request.url);
  if (request.method !== 'GET' || !subdomains.has(url.hostname) || !response.ok) return response;

  const type = response.headers.get('Content-Type') || '';
  const sitemap = url.pathname === '/sitemap.xml' && type.includes('xml');
  // News serves even its public sitemap with no-store. Keep that header while
  // updating public crawl metadata; private HTML still bypasses rewriting.
  if (!sitemap && /(?:no-store|private)/i.test(response.headers.get('Cache-Control') || '')) return response;
  if (!sitemap && (!type.includes('text/html') || typeof HTMLRewriter === 'undefined')) return response;

  const headers = new Headers(response.headers);
  headers.delete('Content-Length');
  headers.delete('ETag');
  if (sitemap) {
    const xml = (await response.text()).replace(/<url>[\s\S]*?<\/url>/g, entry => {
      const previous = entry.match(/<lastmod>([^<]*)<\/lastmod>/)?.[1];
      if (Date.parse(previous) >= Date.parse(publicLinksUpdatedAt)) return entry;
      const updated = `<lastmod>${publicLinksUpdatedAt}</lastmod>`;
      return previous === undefined ? entry.replace('</url>', updated + '</url>')
        : entry.replace(/<lastmod>[^<]*<\/lastmod>/, updated);
    });
    return new Response(xml, {status: response.status, headers});
  }
  return new HTMLRewriter().on('a[href]', {element(element) {
    const href = element.getAttribute('href')?.trim();
    // Dynamic Components resolves these bindings in the browser. URL parsing
    // would escape the braces and turn the expression into a literal 404 link.
    if (href?.includes('{{')) return;
    // Preserve same-page controls and explicit URLs, including app/mail links.
    if (!href || href.startsWith('#') || /^[a-z][a-z\d+.-]*:/i.test(href)) return;
    try {
      const target = new URL(href, url);
      if (['https:', 'http:'].includes(target.protocol)) element.setAttribute('href', target.href);
    } catch { /* Leave malformed author-provided links intact for the link audit. */ }
  }}).transform(new Response(response.body, {status: response.status, statusText: response.statusText, headers}));
}
