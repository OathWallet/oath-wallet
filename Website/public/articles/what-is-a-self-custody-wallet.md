# What Is a Self-Custody Wallet? Keys, Recovery and Security

Understand self-custody wallets, how they differ from exchanges, and how to protect your keys, plan recovery and get started safely with Oath Wallet.

A **self-custody wallet** is a crypto wallet in which you control the keys or authorization rules used to access your assets, rather than relying on a custodian to approve withdrawals. It is often called a **non-custodial wallet**. With that control comes responsibility for keeping your signing credentials secure and maintaining a recovery method that works.

The important question is practical: **who can authorize a transaction, and what would let you regain access if your phone disappeared?** A balance on a screen does not answer either question.

This guide explains how self-custody works, how it differs from an exchange account, what it can and cannot protect, and how to prepare a wallet in Oath. For a broader introduction to addresses, networks and wallet types, read [What is a crypto wallet?](https://articles.oathwallet.org/what-is-a-crypto-wallet).

## What does a self-custody wallet actually control?

Your crypto assets are recorded on their blockchain. The wallet is the tool you use to view accounts and authorize actions involving them; the coins are not files stored inside the app. A public receiving address identifies where someone can send an asset on the appropriate network. A private key provides signing authority for the accounts it controls. [Ethereum's wallet introduction](https://ethereum.org/wallets/) explains this separation between an account and its interface.

In a conventional wallet, the app prepares a transaction, presents it for review and uses the relevant private key to sign it when you approve. The signed transaction can then be broadcast to the network. Network validation and confirmation are separate from signing: approving a request does not guarantee that it will be accepted or completed.

Some accounts use a single signing key; others enforce multiple signatures or programmable authorization rules. Ethereum, for example, distinguishes accounts controlled through keys from contract accounts controlled by code. That is why custody should be assessed through the actual spending and recovery rules, not just the appearance of an app. See [Ethereum's account documentation](https://ethereum.org/developers/docs/accounts/).

In Oath, wallet credentials and signing operations are handled locally. Public blockchain services are still used for information such as balances, fees and transaction history, and for broadcasting signed transactions. Local signing does not mean the entire product operates without network services. Oath documents these boundaries in its [security model](https://oathwallet.org/security).

## Self-custody vs. a custodial exchange account

With a **custodial account**, a provider controls the underlying keys and operates the withdrawal process. You sign in to its service and ask it to send assets. Account recovery may be available through the provider, but access also depends on its operations, policies and ability to meet its obligations.

With **self-custody**, you manage the credentials or authorization arrangement. You can authorize a supported transaction without asking a custodian to release the funds. You must also protect the recovery material: a support team cannot simply reset a lost private key.

These choices concentrate risk differently. A custodian can suffer an outage, security failure or insolvency. A self-custody user can lose a backup, expose a key or approve a harmful transaction. Consider the recovery process you can maintain and the provider dependencies you understand. The SEC's [crypto custody investor bulletin](https://www.investor.gov/introduction-investing/general-resources/news-alerts/alerts-bulletins/investor-bulletins/crypto-asset-custody-basics-retail-investors-investor-bulletin-0) describes these tradeoffs and questions to ask a custodian.

For an Oath user moving assets from an exchange, creating a wallet does not withdraw the exchange balance. You first obtain the correct Oath receiving address, then use the exchange's withdrawal flow with the matching asset and network. The withdrawal must reach that on-chain address. Our [Bitcoin withdrawal guide](https://articles.oathwallet.org/withdraw-bitcoin-kraken-to-oath-iphone) shows how to distinguish an exchange withdrawal status from a blockchain payment.

## App access, spending authority and recovery are different

It helps to separate three jobs that can otherwise look like one password problem.

![Three separate responsibilities in a self-custody wallet: access protects the app, authority authorizes transactions, and recovery restores control after device loss.](https://articles.oathwallet.org/assets/articles/editorials/what-is-a-self-custody-wallet/self-custody-controls.png)

**Access** controls who can open and use the wallet on a particular device. In Oath, the app passcode and available biometric controls help protect that access. They do not replace a recovery backup.

**Authority** determines which keys or rules can approve an action on-chain. Someone who obtains sufficient signing credentials may be able to act from a different device, without knowing the passcode on your phone.

**Recovery** gives you a way to reconstruct access when the original installation is unavailable. For a supported Oath wallet, this might use its recovery phrase and any required passphrase, or an encrypted backup file and that file's password. The required material depends on how the wallet was created or imported.

This distinction explains two common surprises: a locked phone is not a backup, and an intact backup does not undo a transaction you authorized. Oath's [app security controls](https://help.oathwallet.org/articles/security-settings-access) and [backup-password guide](https://help.oathwallet.org/articles/backup-password) cover the separate credentials.

### Recovery phrase and private key

Many wallets use a recovery phrase, also called a seed phrase, to regenerate their keys. BIP39 is one common format, with supported phrase lengths including 12 and 24 words. It encodes generated randomness; making up a memorable sentence is not an equivalent way to create a secure wallet. The [BIP39 specification](https://bips.dev/39/) defines the format.

A separately imported private key is different. It may represent a particular account on a particular network and is not automatically covered by an unrelated wallet's recovery phrase. Oath's [recovery-phrase guide](https://help.oathwallet.org/articles/view-recovery-phrase) notes that a private-key import does not have a phrase to display. Keep the recovery method appropriate to each wallet you actually use.

### Optional passphrase

A BIP39 passphrase participates in deriving the wallet. Changing its capitalization, spacing or value can produce a different wallet, often with an empty balance. It is not merely a password that unlocks the same account, and a valid derivation is not proof that you entered the intended value. Keep the original phrase and exact passphrase recoverable. [BIP39](https://bips.dev/39/) explains why every passphrase produces a valid seed.

In Oath, **Add Passphrase** is a deliberate operation with format-specific eligibility. Read [Oath's passphrase instructions](https://help.oathwallet.org/articles/add-passphrase) before using it. Adding a passphrase does not transfer funds from the original wallet to the newly derived one.

### Encrypted-backup password

Oath's optional iCloud backup uses a separate password to encrypt an eligible wallet's recovery file on the device. Restoring that file requires its original password. Your app passcode, a passkey or Apple Account access alone cannot decrypt it.

Choose a strong, unique password that remains recoverable if the phone is lost. If different backup files use different passwords, preserve the correct pairing. Changing a password for a new backup does not change the password of an older file. Oath cannot reset the encryption password of an existing backup. See [Understand your backup password](https://help.oathwallet.org/articles/backup-password).

## Is self-custody the same as a cold wallet?

No. Custody describes who controls authorization. Hot and cold describe how signing material is exposed to connected devices.

A mobile self-custody wallet can keep keys under your control while running on an internet-connected phone. A hardware wallet is designed to isolate signing keys in a dedicated device while another interface prepares transactions and communicates with the network. The hardware still needs secure setup, recovery and careful transaction review. [Trezor's hardware-wallet explanation](https://trezor.io/learn/basics/what-is-a-hardware-wallet) describes this separation.

Treat importing a hardware wallet's recovery phrase into a regular phone app as a change to your security arrangement: the keys are now available in another environment. It does not preserve the original hardware-only isolation. For an Oath import, review the [supported recovery formats](https://help.oathwallet.org/articles/import-recovery-phrase), including the original network and account details, before proceeding.

You do not need to buy a hardware device to meet the definition of self-custody. The useful decision is which signing and recovery arrangement fits your intended use and the risks you can manage.

## Can a self-custody wallet work without a seed phrase?

Some wallet designs use smart accounts with backup signers, recovery rules or other programmable controls. Multisignature arrangements can require a threshold of approvals. The user experience may therefore look different from a wallet with one recovery phrase. Ethereum's [account-abstraction overview](https://ethereum.org/roadmap/account-abstraction/) explains how smart accounts can implement more flexible authorization and recovery.

The label alone is insufficient. Ask who holds the signing capabilities, who can change the recovery rules, whether an administrator can replace a signer, and what happens if a required service becomes unavailable. A system should be evaluated against those documented powers. An email sign-in, passkey or phrase-free interface does not by itself establish who has custody.

These are general wallet design patterns, not a list of features every Oath account provides. Use the recovery flow documented for your specific Oath wallet. Adding complexity without understanding the recovery policy can make a wallet harder to recover.

## What self-custody does not protect you from

Control over signing is valuable, but it does not remove every layer of risk.

### A harmful signature or spending permission

A dapp connection, message signature, token approval and swap are separate actions. In Oath, connecting through WalletConnect shares approved public account information and enables supported requests. Later requests still require careful review. A signature can have financial consequences even when it does not immediately charge a network fee.

An on-chain token allowance can permit a contract to transfer tokens within its rules. Disconnecting a WalletConnect session does not revoke that allowance. Revocation is a separate action on the relevant network and may require a fee. Our [WalletConnect guide with real Oath screens](https://articles.oathwallet.org/what-is-walletconnect-oath-wallet-uniswap) explains connection, approval, signatures and disconnection individually.

### Token issuer and protocol controls

Holding a token in your own wallet does not remove controls built into that token. For example, Circle documents that it can blocklist addresses for USDC and EURC in specified circumstances, preventing transfers involving those addresses. That is distinct from knowing the wallet's private key, and it is not a reversal of an already completed transaction. See [Circle's blocklisting explanation](https://help.circle.com/support/en/understand-circle-s-stablecoin-blocklisting-process?id=support_article_view&sysparm_article=KB0011513).

### Network mistakes and service dependencies

The asset, network and destination must match. A familiar token symbol or an address that looks identical across networks is not enough. Oath's receiving screen identifies the selected asset and network; read those details before sharing the address. [Receive crypto with a QR code](https://help.oathwallet.org/articles/receive-crypto) explains the checks.

Network providers can also be unavailable or return incomplete information. A loading balance, stale price or delayed history entry should be investigated using the correct account and network. It does not justify exposing recovery words to a website promising to “synchronize” a wallet. Oath support can help investigate public transaction information, but recovery secrets must stay private.

### Device compromise and phishing

Install wallet software from its verified source, keep the device updated, and examine the actual destination and permission before approving. Never send a recovery phrase or private key to a person claiming to provide support. Avoid photographing a phrase or storing an unencrypted copy in email, chat or cloud notes. A malicious request can arrive behind familiar branding. Ethereum's [security and scam-prevention guidance](https://ethereum.org/security/) covers these threats.

Self-custody also does not guarantee an asset's price, liquidity or redemption. Choosing a custody arrangement and evaluating an asset are separate decisions.

## How to start using self-custody with Oath Wallet

The steps below follow Oath's published 5.1.5 help documentation. Labels and available options can vary with the installed version and wallet type; follow the matching Help Center instructions if your screen differs.

### 1. Choose whether you are creating or recovering a wallet

Use the [official Oath download link](https://apps.apple.com/app/id6780187283). On Welcome, choose **Create a new wallet** to generate a new wallet, set and confirm the app passcode, and complete the wallet's name and appearance.

If you already have a wallet, use the appropriate **Import** or **Restore** path instead. Creating a wallet with the same name does not recover the old accounts. See [Create your first wallet](https://help.oathwallet.org/articles/create-wallet).

An import reconstructs supported accounts; it does not move their assets to a new address. If your intention is to replace compromised credentials, importing those same credentials is not a remedy. A genuinely new wallet has a new recovery setup and different addresses.

### 2. Protect access to the app

Review **Settings → Passcode & Face ID**, including the available biometric and locking controls. Keep a secure device passcode as well. Hiding balances can improve discretion when another person can see the screen, but it is not a substitute for access protection or recovery.

Avoid changing or disabling controls simply to troubleshoot an unrelated balance or network issue. Oath's [security settings guide](https://help.oathwallet.org/articles/security-settings-access) explains access to these controls.

### 3. Prepare recovery before funding

For a phrase-based wallet, privately review the recovery material through **Settings → Wallets → your wallet → View Recovery Phrase** after authentication. Preserve the words in order and any required original passphrase. Do not paste them into a website, send them to support, or include them in a screenshot.

Oath supports several import formats, but they are not interchangeable. BIP39, Electrum and aezeed have different recovery requirements and supported account scopes. Follow the [import guide](https://help.oathwallet.org/articles/import-recovery-phrase) for the format you actually have. A successful import should reproduce the intended public addresses on the intended network.

For optional encrypted iCloud recovery, use the wallet's **Back Up to iCloud** control or **Settings → Backup → Back Up All Wallets**. Keep the file password recoverable independently of this phone. In Oath 5.1.5, Electrum and aezeed wallets are excluded from iCloud backup, and the all-wallet operation covers eligible active wallets rather than Recently Deleted wallets. It creates separate files for eligible wallets. Read [Back up all wallets](https://help.oathwallet.org/articles/backup-all-wallets).

Check each result. Preparing, uploading and waiting states do not establish a completed backup. A completed upload also does not prove you remember the correct password. Oath's [backup status guide](https://help.oathwallet.org/articles/backup-status) explains what to verify.

### 4. Verify the receiving account and exact network

Select the intended wallet, tap **Receive**, and choose the asset. Read the network guidance and compare the full address before sharing it. If the screen offers an address-type or derivation selector, use the intended account format.

For a withdrawal from an exchange, its selected withdrawal network must match Oath's receiving network. Check any destination-specific requirements, withdrawal fee and minimum. If you choose to fund the wallet, a small initial transfer can help check the route where fees and minimums make that practical; it does not verify the recovery backup. Follow the [receiving guide](https://help.oathwallet.org/articles/receive-crypto).

### 5. Review the first outgoing request on its own terms

Before approving a transfer or dapp request, inspect the selected account, network, destination, asset, amount, fee and any permission. Leave enough of the network's required fee asset for the operation. Check the resulting transaction status and explorer record when available; a signature or broadcast acknowledgement alone is not final confirmation.

Keep the backup process separate from transaction approval. A legitimate dapp connection or routine transfer does not require entering recovery words into a browser.

## Build a recovery plan that survives losing your phone

Write down what you would need if the current installation were unavailable: the recovery method, required credentials, original wallet format and relevant network or account details. Store secrets securely and separately from ordinary troubleshooting notes. A wallet name or balance screenshot is not recovery material.

For Oath's encrypted-file method, confirm that the relevant file exists and that you can recover its password. The [iCloud restore guide](https://help.oathwallet.org/articles/restore-icloud) explains that files are restored individually and that Apple Account access alone is insufficient. Keep a supported independent recovery method where appropriate to your wallet.

Protect backup availability as well as secrecy. Consider physical loss, damage and the possibility that one location becomes inaccessible. More copies introduce more places to secure. Bitcoin.org's [wallet-security guidance](https://bitcoin.org/en/secure-your-wallet) discusses complete backups and avoiding a single point of failure.

If you perform a recovery rehearsal, follow the wallet's documented process in a trusted environment. Preserve the working wallet while you verify the intended public addresses. Do not delete the app, erase a phone or remove the original wallet merely to find out whether a backup works. Avoid entering recovery material into additional devices casually; every new exposure changes the security picture.

Loss and compromise require different responses. A lost phone with an intact recovery method may allow recovery of the original wallet. A phrase or private key known to someone else remains compromised after restoration. Changing an app passcode cannot take that knowledge away. Stop interacting with suspicious sites and use a trusted recovery environment to assess the affected accounts and permissions.

## Questions to ask before choosing a self-custody wallet

- **What controls spending?** Identify the keys, signers or account rules, including any provider or administrator powers.
- **What restores access?** Understand the exact backup format, credentials and services required. Confirm that it covers each wallet you use.
- **What happens if the provider disappears?** Check whether a documented, compatible recovery path exists beyond one installation or hosted service. Do not assume every phrase or backup file works in every app.
- **Does it support your actual assets and networks?** Check the network and token identity, not just the ticker. Oath publishes its [network coverage](https://oathwallet.org/networks).
- **Can you understand an approval?** Look for readable account, destination, amount, fee and permission details.
- **What security evidence is available?** Read the scope and date of published reviews. Public source, a successful build, an independent audit and proof that a distributed binary matches the source are different forms of evidence. Oath explains its current position in [the security documentation](https://oathwallet.org/security).

A wallet that fits your needs should make both an ordinary payment and an extraordinary recovery understandable before you depend on it.

## Frequently asked questions

### Is a self-custody wallet the same as a non-custodial wallet?

The terms are commonly used for the same broad idea: the wallet provider does not hold the signing authority as your custodian. For any particular product, check the actual signing, backup and recovery arrangement rather than relying on the label.

### Can Oath recover my wallet if I lose everything?

Oath support cannot replace missing recovery credentials or reset the encryption password of an existing backup file. Recovery depends on retaining a supported method and its required material. If you still have access, review and verify recovery before replacing the phone or removing the app.

### Does an iCloud backup make my wallet custodial?

A cloud location alone does not determine custody. For Oath's supported encrypted backups, the file is encrypted on the device and requires its separate password to restore. Cloud access and file availability remain dependencies for that recovery route. Keep that distinction in mind when planning an independent backup.

### Can I use the same wallet in more than one app?

Compatible software may reconstruct the same accounts from the correct recovery material, format, passphrase and derivation settings. An import does not move the coins or disable the earlier installation. It creates another place where signing credentials need protection. Check the intended public addresses before relying on the result.

### Is self-custody anonymous?

No. A public address can expose on-chain activity, and sharing it with a website or payment recipient can associate that activity with you. Oath's local signing model does not make public blockchain records private.

### Does a free wallet mean free transactions?

No. Using a wallet and executing a blockchain transaction are separate. Network fees, exchange withdrawal charges and protocol fees depend on the operation. Review the actual quote and the asset required to pay the fee before approving.

### Can I reverse a mistaken transfer by restoring my wallet?

Restoring access does not roll back the blockchain. It reconstructs the ability to use the supported accounts. Recovery is protection against losing access, not a cancellation mechanism for a completed payment.

Self-custody works best when control and preparation go together: know what can authorize spending, preserve what can restore access, and review each action before you sign.
