# Oath Wallet release history and current version

Oath Wallet 5.1.6, build 116: a refreshed wallet sidebar, clearer swap approvals and receipts, wider Bitcoin discovery, release notes and the official download link.

## Current release: 5.1.6 (116)

[Oath Wallet 5.1.6, build 116](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.6-build116) updates the wallet sidebar, swap review and receipts, and Bitcoin history discovery.

## What changed

**A wallet list you can recognize at a glance.** The wider sidebar shows the leading funded assets for each wallet or account. Hidden assets stay out of its artwork, and empty wallets retain their chosen color. Add Wallet is at the top; Preferences and Help stay in the bottom bar. Wallet reordering controls have been removed.

**Approval details belong in the review.** The pay amount, minimum receive and network fee appear together. When a supported token approval is needed, expand it to inspect the allowance, network and spender. Routes with approvals or multiple steps finish preparing their terms before authorization.

**The review becomes the receipt.** After authorization, the same sheet follows that transfer through progress and receipt details. You can close it after handoff and return through Activity. The Activity button shows how many items are still running.

**Progress says what is happening.** Swapping, Bridging, Confirming and Swapped distinguish the stages. Confirmation on the source chain remains separate from verified delivery at the destination. Supported routes move on promptly after a verified approval or intermediate payout, with saved terms checked again before another signature.

**Bitcoin discovery looks farther.** Bitcoin HD recovery now checks a 100-unused-address window on each receive and change branch, and revisits accounts previously scanned with a shorter window. Other supported UTXO networks keep their 20-address window. Addresses beyond an unused gap can still need additional recovery work.

**Small details are more consistent.** Wallet rows, leading asset artwork, the swap editor and receipt presentation have been refined. The new progress states include localized labels and respect reduced motion.

Read the [release notes and completed checks](https://github.com/OathWallet/oath-wallet/blob/main/releases/5.1.6.md) and the [exact source record](https://github.com/OathWallet/oath-wallet/releases/download/v5.1.6-build116/5.1.6-source.json). Both version tags identify the same app source revision.

## Download and availability

Use the [official App Store listing](https://apps.apple.com/app/id6780187283) to check availability on your device and in your storefront. Website version and build labels identify the published Oath release.

## Guides and source evidence

The website's current release references identify **5.1.6 (116)**. The [security page](https://oathwallet.org/security) pins its displayed source excerpts to this release. Historical app captures keep their original capture details.

Read the [Swap guide](https://help.oathwallet.org/articles/swap-assets), [transaction status](https://help.oathwallet.org/articles/transaction-status), [network fee requirements](https://oathwallet.org/networks/fees), [encrypted iCloud backup](https://oathwallet.org/features/icloud-wallet-backup) and [WalletConnect scope](https://oathwallet.org/features/walletconnect) for practical guidance.

[Earlier release records](https://github.com/OathWallet/oath-wallet/releases) retain their own changes and verification scope. Source checks, host tests, runtime tests and independent security reviews describe different evidence and should be read with their stated limits.

Source references updated December 27, 2026. For corrections, send the page URL and a description through [Oath support](https://help.oathwallet.org/). Never send recovery words, keys or backup passwords.
