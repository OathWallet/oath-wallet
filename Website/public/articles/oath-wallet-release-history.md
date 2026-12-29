# Oath Wallet release history and current version

Oath Wallet 5.1.7, build 117: direct THORChain swaps, native-asset routes, payout and refund tracking, persistent history, release notes and the official download link.

## Current release: 5.1.7 (117)

[Oath Wallet 5.1.7, build 117](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.7-build117) adds direct THORChain swap routes, native deposit preparation, destination payout and refund tracking, and persistent native swap history.

## What changed

**THORChain is part of the built-in Swap flow.** Direct quotes sit alongside the existing LI.FI and Uniswap integrations. Oath discovers THORChain markets independently and checks the current pool and network state before preparing a route.

**More native assets can take part.** Supported pairs can include Bitcoin Cash, Litecoin, Dogecoin, XRP and RUNE, together with supported Bitcoin, EVM, Solana and Tron assets. Availability comes from active pools and the current quote, rather than an asset name alone.

**The deposit matches the review.** Native transaction preparation binds the amount, memo and receiving account, checks current protocol-vault information and reserves applicable network costs. Authentication is bound to the exact reviewed transaction.

**Follow the destination payment or refund.** The source deposit, protocol processing and outbound payment have separate states. Oath checks the receiving transaction before marking a payout complete, and keeps refunds distinct from successful swaps.

**History survives an upgrade or restart.** Native signed deposits use the shared swap records. The database upgrade preserves existing journals and restores their Activity and History details without sending the transaction again.

**A system age check where required.** On supported iOS versions, Oath uses Apple’s age-declaration interface when the system reports that a declaration is required. If access is restricted, wallet backups remain available through the existing unlock and recovery checks. Oath does not store the shared age range or a birthdate.

**Sidebar actions stay together.** Add Wallet is now in the bottom toolbar with Preferences and Help.

Read the [release notes and completed checks](https://github.com/OathWallet/oath-wallet/blob/main/releases/5.1.7.md) and the [exact source record](https://github.com/OathWallet/oath-wallet/releases/download/v5.1.7-build117/5.1.7-source.json). Both version tags identify the same app source revision.

## Download and availability

Use the [official App Store listing](https://apps.apple.com/app/id6780187283) to check availability on your device and in your storefront. Website version and build labels identify the published Oath release.

## Guides and source evidence

The website's current release references identify **5.1.7 (117)**. The [security page](https://oathwallet.org/security) pins its displayed source excerpts to this release. Historical app captures keep their original capture details.

Read the [Swap guide](https://help.oathwallet.org/articles/swap-assets), [transaction status](https://help.oathwallet.org/articles/transaction-status), [network fee requirements](https://oathwallet.org/networks/fees), [encrypted iCloud backup](https://oathwallet.org/features/icloud-wallet-backup) and [WalletConnect scope](https://oathwallet.org/features/walletconnect) for practical guidance.

[Earlier release records](https://github.com/OathWallet/oath-wallet/releases) retain their own changes and verification scope. Source checks, host tests, runtime tests and independent security reviews describe different evidence and should be read with their stated limits.

Source references updated December 29, 2026. For corrections, send the page URL and a description through [Oath support](https://help.oathwallet.org/). Never send recovery words, keys or backup passwords.
