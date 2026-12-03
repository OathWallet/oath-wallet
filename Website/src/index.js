import {handleMarkets,pricePaths} from './markets.js';
import {handleCompatibilityDownload} from './compatibility-downloads.js';
import compatibility from '../content/compatibility/catalog.json' with {type:'json'};
import {applyTheme} from './theme.js';
import {applyAppBanner} from './app-banner.js';
import {applyPublicLinks} from './public-links.js';
import {redirectMisroutedHelpLink} from './misrouted-help-links.js';
import {handleSecurityTxt} from './security-txt.js';
import {handleSearchVerification} from './search-verification.js';
import {handleArtwork} from './artwork-route.js';
import decisionGuides from '../content/decision-guides.json' with {type:'json'};
import { cachedTokens } from './tokens.js';
import { handleTransferPreparation } from './transfer-route.js';
import featureCatalog from '../content/features.json' with {type:'json'};
import networkCatalog from '../content/networks.json' with {type:'json'};
import { handleRetiredArticle } from './retired-articles.js';
import { handleAgentContent, addAgentDiscovery } from './agent-content.js';
import { handleHelp } from './help/index.js';
import { handleWalletLinks } from './wallet-links.js';
import { handleArticleHost, migrateArticleLinks, migrateSupportLinks } from './article-host.js';
import { handleAnalytics } from './analytics.js';
import { handleMCP } from './mcp.js';
import { articleRoutes } from './article-routes.js';
import { handleNewsletter, newsletterScheduled } from './newsletter.js';
import { handleRetiredTradingPages } from './retired-trading-pages.js';

const pageNames = new Set([...pricePaths.map(p=>p.slice(1)), ...compatibility.pages.map(p=>p.path.slice(1)), ...decisionGuides.pages.map(p=>p.path.slice(1)), 'ai', 'features', 'articles', 'support', 'press', 'terms', 'privacy', 'security', 'bug-bounty', 'about', 'networks', ...networkCatalog.networks.map(n => 'networks/' + n.slug), ...featureCatalog.features.map(f => f.path.slice(1))]);
const hstsPolicy = 'max-age=31536000; includeSubDomains; preload';

function compatibilityAlias(request) {
  const url=new URL(request.url);
  const old=/^\/compatibility\/2026-11-09(?:(\.html|\.md|\.json|\.csv)|\/)?$/.exec(url.pathname);
  if(url.hostname!=='oathwallet.org'||!old||!['GET','HEAD'].includes(request.method))return null;
  url.pathname='/compatibility/'+compatibility.latest+(old[1]==='.html'?'':old[1]||'');
  return Response.redirect(url.href,308);
}

export default {
  async scheduled(_event, env, ctx) { ctx.waitUntil(newsletterScheduled(env)); },
  async fetch(request, env, ctx) {
    const themePath = new URL(request.url).pathname;
    let analytics = null;
    if (themePath === '/_events') {
      try { analytics = await handleAnalytics(request, env); }
      catch { analytics = new Response(null, {status: 503, headers: {'Cache-Control': 'no-store'}}); }
    }
    let response;
    const special = analytics || await handleMarkets(request,env,ctx) || compatibilityAlias(request) || handleRetiredTradingPages(request) || (['/theme.js','/theme.css'].includes(themePath) ? await env.ASSETS.fetch(request) : null) || handleSecurityTxt(request) || await handleSearchVerification(request, env) || handleRetiredArticle(request) || await handleTransferPreparation(request, env) || await handleAgentContent(request, env) || handleWalletLinks(request) || redirectMisroutedHelpLink(request) || await handleHelp(request, env) || await handleArticleHost(request, env);
    const newsletter = special || await handleNewsletter(request, env);
    if (newsletter) {
      response = newsletter;
    } else {
      response = await serveRequest(request, env, ctx);
      if (response.ok && response.headers.get('Content-Type')?.includes('text/html')) {
        const headers = new Headers(response.headers); headers.delete('Content-Length'); headers.delete('ETag');
        const html = migrateSupportLinks(migrateArticleLinks(await response.text()));
        response = new Response(request.method === 'HEAD' ? null : html, { status:response.status, headers });
      }
      if (response.ok && response.headers.get('Content-Type')?.includes('text/html') && typeof HTMLRewriter !== 'undefined') {
        response = new HTMLRewriter().on('head', {element(el) { el.append('<link rel="stylesheet" href="/newsletter.css"><script src="/newsletter.js" defer></script>', {html:true}); }}).transform(response);
      }
    }
    if (response.ok && response.headers.get('Content-Type')?.includes('text/html')
      && !response.headers.get('Cache-Control')?.includes('no-store')
      && ['oathwallet.org','help.oathwallet.org','articles.oathwallet.org'].includes(new URL(request.url).hostname)
      && typeof HTMLRewriter !== 'undefined') {
      response = new HTMLRewriter().on('head', {element(el) {
        el.append('<script src="/visitor-events.js" defer></script>', {html:true});
      }}).transform(response);
    }
    response = await applyTheme(request, response);
    response = await applyAppBanner(request, response);
    response = await applyPublicLinks(request, response);
    response = addAgentDiscovery(request, response);
    if(request.method==='HEAD')response=new Response(null,response);
    // Cover assets, redirects, API responses and 404s with the same HTTPS policy.
    if (new URL(request.url).protocol !== 'https:') return response;
    const secured = new Response(response.body, response);
    secured.headers.set('Strict-Transport-Security', hstsPolicy);
    return secured;
  }
};

async function serveRequest(request, env, ctx) {
  const url = new URL(request.url);
  const isProductionHost = url.hostname === 'oathwallet.org' || url.hostname === 'www.oathwallet.org';
  // Upgrade on the same host before applying the canonical www redirect.
  if (isProductionHost && url.protocol !== 'https:') {
    url.protocol = 'https:';
    return Response.redirect(url.href, 301);
  }
  if (url.hostname === 'www.oathwallet.org') {
    url.hostname = 'oathwallet.org';
    return Response.redirect(url.href, 301);
  }

  if (isProductionHost && /^\/(?:newsletter(?:\.html)?\/?|news\/(?:index\.html)?)$/.test(url.pathname)) {
    if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, {status:405, headers:{Allow:'GET, HEAD'}});
    return Response.redirect('https://news.oathwallet.org/' + url.search, 308);
  }

  const compatibilityDownload = await handleCompatibilityDownload(request, env);
  if (compatibilityDownload) return compatibilityDownload;
  const artwork = await handleArtwork(request, env, ctx);
  if (artwork) return artwork;
  const tokens = await cachedTokens(request, env, ctx);
  if (tokens) return tokens;
  // Search Console found this historical asset folder as a 404. The public
  // press page is its useful destination; individual downloads stay intact.
  if (/^\/assets\/press\/2026-10\/?$/.test(url.pathname)) return Response.redirect('https://oathwallet.org/press',308);

  // The Help Center replaced this page. A redirect transfers the old URL's
  // signals; serving different content with the Help Center canonical did not.
  if (/^\/support(?:\.html|\/)?$/.test(url.pathname)) {
    return Response.redirect('https://help.oathwallet.org/' + url.search, 308);
  }

  if (url.pathname === '/index.html') {
    url.pathname = '/';
    return Response.redirect(url.href, 308);
  }

  if (url.pathname === '/mcp' || url.pathname === '/mcp/') return handleMCP(request, env);

  const articlePath = url.pathname.replace(/\/$/, '').replace(/\.html$/, '');
  const article = articleRoutes[articlePath];
  if (article) {
    const canonical = typeof article === 'string' ? articlePath : article.redirect;
    if (url.pathname !== canonical) {
      url.pathname = canonical;
      return Response.redirect(url.href, 308);
    }
    url.pathname = article;
    return env.ASSETS.fetch(new Request(url, request));
  }

  if (/^\/networks\/ton(?:\/|\.html)?$/.test(url.pathname)) { url.pathname = '/networks/gram'; return Response.redirect(url.href, 308); }

  const page = url.pathname.replace(/^\//, '').replace(/\/$/, '').replace(/\.html$/, '');
  if (pageNames.has(page)) {
    if (url.pathname !== `/${page}`) {
      url.pathname = `/${page}`;
      return Response.redirect(url.href, 308);
    }
    // Resolve the file internally; the visitor stays on the clean URL.
    url.pathname = `/${page}.html`;
    return env.ASSETS.fetch(new Request(url, request));
  }

  if (url.pathname === '/') {
    url.pathname = '/index.html';
    return env.ASSETS.fetch(new Request(url, request));
  }

  const asset = await env.ASSETS.fetch(request);
  if (url.pathname === '/404.html') {
    const headers=new Headers(asset.headers);
    headers.set('Cache-Control','no-store');
    return new Response(request.method==='HEAD'?null:asset.body,{status:404,headers});
  }
  if (asset.ok && url.pathname === '/sitemap.xml') {
    // Keep only canonical main-site URLs. Article editions belong to their
    // own sitemap, including articles authored directly on the new subdomain.
    const xml=(await asset.text()).replace(/<url>[\s\S]*?<\/url>/g, block => {
      const location = block.match(/<loc>([^<]+)<\/loc>/)?.[1];
      if (!location) return '';
      const pageURL = new URL(location);
      return pageURL.origin === 'https://oathwallet.org'
        && (pageURL.pathname === '/' || (pageNames.has(pageURL.pathname.slice(1))
          && !['/articles', '/support'].includes(pageURL.pathname))) ? block : '';
    });
    return new Response(xml,{headers:{'Content-Type':'application/xml'}});
  }
  if (asset.ok && url.pathname === '/robots.txt') return new Response((await asset.text())+'\nSitemap: https://help.oathwallet.org/sitemap.xml\nSitemap: https://articles.oathwallet.org/sitemap.xml\nSitemap: https://news.oathwallet.org/sitemap.xml\n',{headers:{'Content-Type':'text/plain'}});
  if (asset.ok && /\.(md|json|txt)$/.test(url.pathname)) {
    const headers=new Headers(asset.headers); headers.delete('Content-Length'); headers.delete('ETag'); headers.set('Access-Control-Allow-Origin','*');
    if(url.pathname.endsWith('.md')) { headers.set('Content-Type','text/markdown; charset=utf-8'); headers.set('Link', `<https://oathwallet.org${url.pathname === '/index.md' ? '/' : url.pathname.slice(0,-3)}>; rel="canonical"`); }
    if (/^\/assets\/press\/[^/]+\/[^/]+\.txt$/.test(url.pathname)) { headers.set('Link','<https://oathwallet.org/press>; rel="canonical"'); }
    return new Response(request.method === 'HEAD' ? null : migrateArticleLinks(await asset.text()),{status:asset.status,headers});
  }
  const response = new Response(asset.body, asset);
  if (asset.ok && /\.(md|txt|json|xml)$/.test(url.pathname)) {
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Cache-Control', 'public, max-age=3600');
    if (url.pathname.endsWith('.md')) {
      response.headers.set('Content-Type', 'text/markdown; charset=utf-8');
      const canonicalPath = url.pathname === '/index.md' ? '/' : url.pathname.slice(0, -3);
      if (canonicalPath === '/' || pageNames.has(canonicalPath.slice(1)) || typeof articleRoutes[canonicalPath] === 'string') {
        response.headers.append('Link', `<https://oathwallet.org${canonicalPath}>; rel="canonical"`);
      }
    }
  }
  return response;
}
