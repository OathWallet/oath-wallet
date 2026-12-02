import help from './help/content.json' with {type: 'json'};
import {articleRoutes} from './article-routes.js';

const guides = new Set(help.articles.map(article => article.slug));
const collections = new Set(help.categories.map(category => category.id));
const mainHosts = new Set(['oathwallet.org', 'www.oathwallet.org']);
const mainNavigation = new Set(['features', 'support', 'press', 'terms', 'privacy', 'security', 'about', 'networks']);

// Older search passages resolved Help links against the main source host. Keep
// those published links useful while the corrected absolute links are recrawled.
export function redirectMisroutedHelpLink(request) {
  if (!['GET', 'HEAD'].includes(request.method)) return null;
  const url = new URL(request.url);
  const main = mainHosts.has(url.hostname);
  const archive = url.hostname === 'articles.oathwallet.org';
  if (!main && !archive) return null;
  const match = /^\/articles\/([a-z0-9-]+)(\.md|\.html)?\/?$/.exec(url.pathname)
    || (archive && /^\/([a-z0-9-]+)(\.md|\.html)?\/?$/.exec(url.pathname));
  if (match && guides.has(match[1]) && !mainNavigation.has(match[1])
    && !Object.hasOwn(articleRoutes, '/articles/' + match[1])) {
    return Response.redirect('https://help.oathwallet.org/articles/' + match[1]
      + (match[2] === '.md' ? '.md' : '') + url.search, 308);
  }
  const collection = main && /^\/collections\/([a-z0-9-]+)(\.md|\.html)?\/?$/.exec(url.pathname);
  if (collection && collections.has(collection[1])) {
    return Response.redirect('https://help.oathwallet.org/collections/' + collection[1]
      + (collection[2] === '.md' ? '.md' : '') + url.search, 308);
  }
  return null;
}
