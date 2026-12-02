# Website design conventions

Do not add northeast/up-right arrow decorations to website links, buttons, cards,
or other interface elements. This includes the Unicode character U+2197, encoded
HTML/CSS/JavaScript equivalents, and SVG/icon equivalents. Keep link labels clear
without this decoration. Applies to the main website, Help Center, articles,
newsletter screens, and all page generators. Preserve functional navigation and
download controls using other directions.

# Search indexing directives

Do not emit `noindex` or the equivalent robots `none` directive in HTML,
HTTP headers or generated website assets on any website host or route.
Preserve canonical links, genuine 404/410/503 responses, authentication,
no-store caching and wallet-link privacy controls. Indexing directives are
not access controls. Run the indexing-policy tests after website changes.

# Article preview design

Whenever publishing or updating an article, create its cover and sharing previews
in the same design language as the existing Oath articles. Inspect the current
Articles archive and at least two approved source covers before designing.
Preserve the established Oath blue background, white typography and approved
branding, generous spacing, and restrained editorial illustration. Adapt the
subject to the article while keeping the preview recognizable as part of the
same collection; do not introduce an unrelated visual template.

Use `content/article-covers.json` and existing `content/articles/*/cover.*` files
as references. Supply the article's `cover` and descriptive `cover_alt`, and
verify that the live archive card, article hero, Open Graph image and large
social-card preview use the intended artwork. Inspect readability and cropping
at desktop and narrow widths before reporting publication complete. See
`../.cursor/rules/article-previews.mdc` for the matching agent rule.
