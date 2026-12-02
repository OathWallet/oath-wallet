# Maintained transfer guidance

The Oath team owns this content. `transfer-pilot.json` records the responsible editorial role, distinct task, primary sources, example, source fingerprint and next review for each maintained page. Exchange instructions have a 30-day review interval; protocol instructions have 90 days. Review immediately after a material provider, protocol or released-app change.

Run `npm run check:content-review` before editing this cohort and before commissioning another batch. The command reports overdue reviews and source changes. A date passing does not automatically remove a useful guide from the website. Recheck its primary sources, instructions, example and related links, then update the record with the actual review date and fingerprint. Never advance a date merely to clear a warning.

The December 2 release adds four English pages. Six additional incident questions are addressed on existing Help pages. A new URL must give the reader a distinct diagnosis or next action. The exchange research matrix is a screening record, not a list of promised routes. Availability in provider documentation or a public API does not verify an individual account, region, live withdrawal or credited transfer.

## Measuring the cohort

The first complete UTC observation day is December 3, 2026. Review discovery and canonical selection after 28 complete days (December 31), relevant impressions and useful actions after 56 days (January 28), and an insufficient sample after 84 days (February 25). Preserve the pre-release Search Console export and record intervening edits. Group the new pages with their existing owners, and compare with the untouched Aptos, Solana, Sui and Stellar network guides. These are observational comparisons, not randomized controls.

Use `scripts/transfer-pilot-report.sql` through an authorized connection to obtain page-level aggregates. It reads the existing event schema and does not export session identifiers. Host-scoped sessions cannot join a journey across hosts. A store click is an outbound action, not an installation. Search Console query/page exports and documented helpful resolutions are separate evidence sources. A blocked event or missing search row remains unknown.

Before expanding, look for at least three of the four new pages indexed, two of the three detailed guides each receiving 20 relevant nonbranded impressions in days 29–56, and one attributable outbound App Store click or three documented helpful resolutions. These thresholds are editorial decision rules, not traffic forecasts. Keep future observations pending until the period is complete.

## Translation and compatibility gates

The localization candidates are four network guides (Bitcoin Cash, TRON, Ethereum and Solana) and two Help articles (transaction status and tags/memos), in Indonesian and German. Country totals alone do not establish language demand. Confirm relevant language queries, aggregate support or storefront evidence and a native wallet-terminology reviewer before publishing. Each approved edition needs translated content and navigation, a stable self-canonical URL, reciprocal self-inclusive hreflang, a language switcher, an owner and source-change tracking. Do not publish an untranslated placeholder.

Rabby, Phantom and Sparrow remain compatibility research candidates. Extend the existing versioned Lab only for a distinct reproducible fixture, with pinned app/source versions and an explicit evidence level. Existing Solana path vectors already compare Phantom-style and Trust Wallet-style derivation. That is not evidence that an installed Phantom import was tested. Preserve historical editions and never promote reference-library results to installed-wallet or funded-transfer results.
