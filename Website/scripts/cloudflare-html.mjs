// Cloudflare AI Labyrinth inserts an empty, hidden nofollow link with a changing
// ID. Ignore only this observed edge-owned element when comparing Git content.
// Unknown attributes, visible text, other hosts and other paths remain intact.
// https://developers.cloudflare.com/bots/additional-configurations/ai-labyrinth/
export function stripCloudflareLabyrinth(html, origin) {
  return html.replace(/<a href="(https:\/\/[a-z0-9.-]+\/cdn-cgi\/content\?id=[A-Za-z0-9._-]{1,1024})" aria-hidden="true" rel="nofollow noopener" style="display: none !important; visibility: hidden !important"><\/a>/g,
    (element, href) => new URL(href).origin === origin ? '' : element);
}

// The edge adds four consecutive Search for Agents tags inside the head.
// Compare the rest of the asset exactly, including any unexpected tags.
export function stripAgentSearchTags(html, origin) {
  return html.replace(/<head\b[^>]*>[\s\S]*?<\/head>/i, head => {
    const instructions = head.match(/<meta name="agent:instructions" content="[^"<>]{1,512}">/);
    if (!instructions) return head;
    const tags = [
      instructions[0],
      `<meta name="agent:endpoint" content="${origin}/.well-known/search?q={query}">`,
      '<meta name="agent:method" content="GET">',
      '<meta name="agent:documentation" content="https://developers.cloudflare.com/ai-search/how-to/search-for-agents/">',
    ].join('');
    return head.replace(tags, '');
  });
}
