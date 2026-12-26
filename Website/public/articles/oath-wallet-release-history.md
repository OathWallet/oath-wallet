# Oath Wallet release history and current version

Oath Wallet 5.1.5, build 115: swap preparation and Activity, pending-send checks, navigation refinements, release notes and the official download link.

## Current release: 5.1.5 (115)

[Oath Wallet 5.1.5, build 115](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.5-build115) improves swap preparation, pending transaction handling and everyday navigation.

## What changed

**Start from the asset you already opened.** Asset Detail can open Swap with the selected wallet, account, asset and network carried into the draft. Review the receive asset and route before continuing.

**Return to a preparation or transfer.** Swap Activity is available directly from the editor. Preparations, paused routes and submitted transfers retain their own state and receipts. An older transfer does not replace the primary action for a new draft.

**Max accounts for more of the transaction.** Preparation reserves estimated fees, required account balances and supported bridge-account costs, including later route steps. A provisional full-balance estimate cannot become an executable order before those checks finish.

**Review a usable quote.** Supported temporary quote and simulation failures can trigger a rebuild or a different route before signing. High price impact and insufficient network funds have clearer messages. Changed terms still require review.

**Coordinate pending transactions.** Supported send and WalletConnect journals check earlier commitments before accepting another transaction. The checks use the relevant nonce, sequence, balance, account or inputs; unsigned work and unsupported overlaps remain blocked.

**Keep common actions within reach.** Send and receive controls remain available on Home and Asset Detail. Native buttons, full-screen activity navigation, backup-reminder timing and content-sized sheets have been refined.

Read the [release notes and completed checks](https://github.com/OathWallet/oath-wallet/blob/main/releases/5.1.5.md) and the [exact source record](https://github.com/OathWallet/oath-wallet/releases/download/v5.1.5-build115/5.1.5-source.json). Both version tags identify the same app source revision.

## Download and availability

Use the [official App Store listing](https://apps.apple.com/app/id6780187283) to check availability on your device and in your storefront. Website version and build labels identify the published Oath release; a source tag does not establish Apple approval or binary correspondence.

## Guides and source evidence

The website's current release references identify **5.1.5 (115)**. The [security page](https://oathwallet.org/security) pins its displayed source excerpts to this release. Historical app captures keep their original capture details.

Read the [Swap guide](https://help.oathwallet.org/articles/swap-assets), [transaction status](https://help.oathwallet.org/articles/transaction-status), [network fee requirements](https://oathwallet.org/networks/fees), [encrypted iCloud backup](https://oathwallet.org/features/icloud-wallet-backup) and [WalletConnect scope](https://oathwallet.org/features/walletconnect) for practical guidance.

[Earlier release records](https://github.com/OathWallet/oath-wallet/releases) retain their own changes and verification scope. Source checks, host tests, runtime tests and independent security reviews describe different evidence and should be read with their stated limits.

Source references updated December 26, 2026. For corrections, send the page URL and a description through [Oath support](https://help.oathwallet.org/). Never send recovery words, keys or backup passwords.
