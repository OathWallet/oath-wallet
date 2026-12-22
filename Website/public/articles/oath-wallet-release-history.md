# Oath Wallet release history and current version

Oath Wallet 5.1.4, build 114: account discovery, swap and bridge improvements, faster history, release notes and the official download link.

## Current release: 5.1.4 (114)

[Oath Wallet 5.1.4, build 114](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.4-build114) improves account discovery, swapping and bridging, transaction receipts and the way History loads account-specific activity.

## What changed

**Account discovery and Bitcoin-family accounts.** Find previously used accounts where discovery is supported, and manage additional Bitcoin, Bitcoin Cash, Litecoin and Dogecoin accounts. Account selection remains tied to the intended wallet and network.

**Swap and bridge preparation.** Asset selection follows the wallet's supported routes. Quote and fee estimates are clearer, temporary quote failures can recover automatically, and the first swap or bridge presents the feature terms before checkout.

**Transaction history and delivery.** Account-specific activity and prepared receipts can be reused when opening History or an asset. Bridge receipts distinguish a confirmed source transaction from delivery on the receiving network.

**Send results.** Send records retain their broadcast start time. The result sheet has a more compact layout, with clearer fee-adjustment messages and links to the relevant transaction.

**Balance and provider handling.** The release improves Bitcoin discovery, Solana balance reads, bridge-payout matching and supported EVM history and token metadata recovery. Wallet refresh and balance-period selection have also been refined.

Read the [release notes and completed checks](https://github.com/OathWallet/oath-wallet/blob/main/releases/5.1.4.md) and the [exact source record](https://github.com/OathWallet/oath-wallet/releases/download/v5.1.4-build114/5.1.4-source.json). Both version tags identify the same app source revision.

## Download and availability

Use the [official App Store listing](https://apps.apple.com/app/id6780187283) to check availability on your device and in your storefront. Website version and build labels identify the published Oath release; a source tag does not establish Apple approval or binary correspondence.

## Guides and source evidence

The website's current release references identify **5.1.4 (114)**. The [security page](https://oathwallet.org/security) pins its displayed source excerpts to this release. Historical app captures keep their original capture details.

Read the [Swap guide](https://help.oathwallet.org/articles/swap-assets), [transaction status](https://help.oathwallet.org/articles/transaction-status), [network fee requirements](https://oathwallet.org/networks/fees), [encrypted iCloud backup](https://oathwallet.org/features/icloud-wallet-backup) and [WalletConnect scope](https://oathwallet.org/features/walletconnect) for practical guidance.

[Earlier release records](https://github.com/OathWallet/oath-wallet/releases) retain their own changes and verification scope. Source checks, host tests, runtime tests and independent security reviews describe different evidence and should be read with their stated limits.

Source references updated December 22, 2026. For corrections, send the page URL and a description through [Oath support](https://help.oathwallet.org/). Never send recovery words, keys or backup passwords.
