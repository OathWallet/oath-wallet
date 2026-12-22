# What is a crypto wallet? Keys, custody, and recovery explained

Learn how crypto wallets work, where your assets live, and how keys, recovery phrases, wallet types, network fees, and permissions fit together.

A crypto wallet is software, a device, or a combination of the two that helps you receive digital assets, inspect your balances, and authorize transactions on a blockchain. In a self-custody wallet, it manages the keys or signing arrangements that let you control those assets. In a custodial service, a provider controls that access for you.

That distinction matters more than the word “wallet.” Two apps can show the same balance and a similar Send button while giving you very different control, recovery options, and responsibilities.

This guide explains what a wallet actually does, how its keys and recovery work, and what to check before receiving, sending, or connecting to an app. You do not need to buy cryptocurrency to understand or set up a wallet.

## Where your crypto actually lives

Your phone does not contain a pile of digital coins. A blockchain maintains records that determine which assets can be spent and under which conditions. The wallet reads those records and helps you create authorized instructions to change them.

On Bitcoin, a wallet’s spendable balance comes from **unspent transaction outputs**, often shortened to UTXOs. A transaction spends earlier outputs and creates new ones, including change when needed. On Ethereum, the network maintains accounts and their ETH balances; token balances are typically tracked by smart contracts. The details differ, but in both cases the ledger exists independently of your wallet app. [Bitcoin transaction model](https://developer.bitcoin.org/devguide/transactions.html) · [Ethereum accounts](https://ethereum.org/en/developers/docs/accounts/)

Think of three separate things: **the blockchain records the assets, the signing arrangement controls spending, and the app provides the interface**. A broken screen or a deleted app does not erase the blockchain’s records. It can still leave you unable to use your assets if you lose every valid way to authorize a transaction.

![A wallet interface prepares a payment, a signer authorizes it without revealing the private key, and the blockchain validates and records it.](https://articles.oathwallet.org/assets/articles/editorials/what-is-a-crypto-wallet/how-a-wallet-works.png)

## Addresses, private keys, and recovery phrases

These terms describe different parts of a wallet. Keeping them separate helps prevent some of the most expensive mistakes.

### A receiving address tells the sender where to send

An address identifies a destination on a particular network. You can give the appropriate receiving address to someone paying you. Sharing an address does not normally give them permission to spend your assets, although it can expose your public transaction history.

A public key is part of the cryptography used to verify signatures. An address is the identifier people usually use for payments; it is not necessarily the public key itself. Different networks construct addresses differently. [Bitcoin wallet architecture](https://developer.bitcoin.org/devguide/wallets.html)

### A private key authorizes actions

A private key is secret information used to produce a digital signature. For a conventional key-controlled account, that signature lets the network verify an instruction without receiving the private key. Someone who obtains the key can generally produce valid signatures too. A password protecting your copy does not protect another copy that has already been stolen. [Ethereum keys and signatures](https://ethereum.org/en/developers/docs/accounts/)

Some accounts use several keys or programmable authorization rules. “One address, one private key” is a useful starting point for learning, but it does not describe every wallet.

### A recovery phrase can recreate a family of keys

Many wallets generate a recovery phrase, also called a seed phrase. In the widely used BIP39 format, the words encode randomly generated information from which a seed is derived. That seed can generate many keys and accounts. Twelve and 24 words are common; BIP39 also defines 15, 18, and 21 words. Other wallet formats use different recovery systems.

Let the wallet generate the phrase securely. A sentence you invent is not a safe substitute. Keep the words in their exact order, and never use a phrase printed in a tutorial or supplied by a stranger.

An optional **BIP39 passphrase** changes the wallet derived from the words. If you used one, the words alone will not restore that wallet. It is separate from an app’s unlock code, and a different passphrase produces different keys rather than a helpful “wrong password” message. [BIP39 specification](https://bips.dev/39/)

## Custodial and self-custody wallets

The central question is: **who can authorize a withdrawal?**

With a **custodial account**, such as a typical exchange balance, the provider manages the blockchain signing keys. You log in and ask it to move assets. Password recovery and account support may be available, but withdrawals depend on the provider’s systems, policies, and ability to honor them. An internal transfer between two customers may only update the provider’s own records.

With **self-custody**, you control the keys or the account’s authorization arrangement. You can authorize supported blockchain transactions without asking a custodian to release the funds. That also means protecting your recovery method and understanding what you approve. A wallet company cannot simply reset a conventional recovery phrase for you. [Ethereum’s wallet overview](https://ethereum.org/en/wallets/)

Self-custody does not remove every dependency. A wallet may use external services for balances, transaction broadcast, swaps, or prices. A token can have issuer controls, and a network can experience disruption. Custody describes control of your account; it does not guarantee the availability or value of everything you hold.

## Hot wallets, cold wallets, and hardware wallets

These describe how signing secrets are used and protected. They answer a different question from who has custody.

A **hot wallet** uses signing keys in an environment connected to the internet, commonly a phone, computer, or browser extension. It is convenient for frequent activity, but device malware, fake software, and malicious requests remain relevant risks.

A **cold wallet** keeps the signing secrets offline. An online device can prepare a transaction, an offline signer can authorize it, and an online device can broadcast the signed result. Cold storage refers to the keys, not to moving coins away from the blockchain.

A **hardware wallet** is a dedicated signing device designed to keep private keys isolated from the connected computer or phone. It can support a cold-storage arrangement, but it still depends on correct setup, protected recovery material, and careful review of what you sign. Hardware cannot make a harmful instruction safe merely because it was signed on a separate device. [How a hardware wallet signs transactions](https://trezor.io/learn/basics/what-is-a-hardware-wallet)

You can use more than one arrangement for different purposes. The useful comparison is the complete process: how transactions are reviewed, where signing happens, and how recovery would work after a device failure.

## Watch-only, multisignature, and smart wallets

A **watch-only wallet** uses public information to display activity without possessing the private keys needed to spend. Seeing a balance in an app is therefore not proof that the app can send it. A watch-only interface may work with a separate signer. [Separated wallet functions](https://developer.bitcoin.org/devguide/wallets.html)

A **multisignature wallet** requires a defined combination of approvals, such as two out of three signing keys. Its recovery plan must preserve the required keys and the information describing the wallet’s policy. Storing all signers together can undermine the separation you intended. [Bitcoin multisignature guidance](https://bitcoin.org/en/secure-your-wallet)

A **smart account** can apply programmable rules, such as multiple signers, spending restrictions, alternative recovery, or sponsored transaction fees. Some products use passkeys instead of exposing a traditional recovery phrase. Those features are implementation-specific: find out who can change the rules, what recovery depends on, and what happens if a service disappears. A familiar login screen does not by itself establish whether the account is custodial. [Ethereum account abstraction](https://ethereum.org/en/roadmap/account-abstraction/)

## What happens when you send crypto?

A normal blockchain transfer has several stages:

1. **Prepare.** The wallet builds an instruction using your selected account, network, destination, asset, and amount.
2. **Review.** You check the destination, network, expected effect, and fee. A contract interaction can do more than a simple payment.
3. **Authorize.** The relevant signer produces a signature or satisfies the account’s approval rules.
4. **Broadcast.** The signed instruction is submitted to the network, usually through a node or a service that provides node access.
5. **Confirm.** The network processes the transaction. The wallet updates its view from the resulting records.

Signing, broadcasting, and confirmation are different events. A transaction ID helps you look up the public record; it does not automatically prove that the intended recipient received the intended asset. Confirmation and finality rules vary by network. [Ethereum transaction lifecycle](https://ethereum.org/en/developers/docs/transactions/)

A pending transaction may sometimes be replaced under that network’s rules. Once a payment is confirmed, there is generally no wallet-company undo button. If something looks wrong, inspect the original transaction before sending again. Oath’s [transaction-status guide](https://help.oathwallet.org/articles/transaction-status) explains the distinctions, and the [missing-transfer guide](https://help.oathwallet.org/articles/find-missing-transfer) helps trace a payment from its public receipt.

## A practical example: receiving USDC on Base

Suppose a friend wants to send you **25 USDC on Base**. This illustrative example follows a simple payment from the receiving address to the public receipt.

First, your receiving wallet must support Base and the intended USDC version. You open the appropriate account’s Receive screen and share **your receiving address**. The sender selects Base, checks the destination, and verifies the token before confirming. Circle publishes different USDC identifiers for supported networks; a token’s name or logo alone is not enough to identify it. [Circle’s USDC contract directory](https://developers.circle.com/stablecoins/usdc-contract-addresses)

After the transfer, you inspect the transaction on Base and verify the token transfer to your address. A normal USDC transfer to an existing address does not require your phone to be online. Your wallet can read the updated balance later.

If you later send that USDC using a conventional account, you normally need **ETH on Base** for the network fee. ETH on Ethereum mainnet is a separate balance and does not automatically pay a Base fee. Some applications offer sponsorship or token-based fee payment; rely on that only when the actual transaction flow supports it. [Base network fees](https://docs.base.org/specifications/transactions/network-fees)

The USDC contract address identifies the token. It is not your personal receiving address. Never substitute a contract address for the address copied from your wallet.

## Match the asset, network, and destination

“Send USDT” or “send USDC” leaves an important question unanswered: **on which network?** The same ticker can refer to assets on different blockchains, including wrapped or bridged versions with different risks and support.

Before confirming, match the exact asset, network, receiving account, and full destination. An address with a familiar format does not prove that an exchange or wallet supports that deposit route. Switching the network displayed in an app does not move assets between blockchains. A bridge or a supported exchange route is a separate operation.

Some services also require a **destination tag or memo** to identify your account at a shared deposit address. Copy it exactly when the recipient requires one. A valid blockchain payment can still need manual crediting if that information is missing. Oath’s [transfer-preparation guide](https://oathwallet.org/networks/choose-token-network) and [tags and memos guide](https://help.oathwallet.org/articles/send-tags-and-memos) cover these checks.

A small first transfer can help test a route, but check minimum deposits and withdrawal fees first. It does not replace reviewing the destination and terms of the later transfer. Sending on an unsupported network can make funds inaccessible; a matching address does not guarantee that recovery will be possible.

## Why a wallet can be free while transactions cost money

An app’s download price and a blockchain’s transaction fee are separate. A wallet may be free to install while sending or interacting with a contract still incurs a network cost.

On Ethereum, **gas** measures execution work. The fee depends on the work performed and the applicable gas price; a transaction that executes and fails can still consume gas. A rejected request that never reaches execution is a different situation. [Ethereum gas and fees](https://ethereum.org/en/developers/docs/gas/)

On Bitcoin, transaction size and the selected fee rate matter; a transaction using many inputs can cost more than a simpler one. The displayed balance alone does not tell you the cost of spending it. [Bitcoin transactions and fees](https://developer.bitcoin.org/devguide/transactions.html)

Exchange withdrawal charges, swap service fees, bridge costs, and the price difference in an exchange quote may be separate from network fees. Read the final review screen and the provider’s terms. “No wallet fee” does not mean every operation is free.

## Back up the recovery method before relying on the wallet

Treat recovery as part of setup, not as something to investigate after losing a phone.

For a phrase-based wallet, preserve the original recovery words and any required passphrase. For a wallet file, retain the correct file and its decryption password. For multisignature or smart accounts, document the required signers, recovery rules, and any additional configuration. Importing an individual private key can create recovery requirements separate from the wallet’s main phrase.

Use the wallet’s own backup-verification process. Check that every intended wallet is covered, and retain enough nonsecret context to identify the original network and account type. Do not delete a working wallet as a way to test recovery.

Never enter recovery words into a website to connect a wallet, claim a reward, or “verify” an account. A legitimate restoration happens through the trusted wallet’s documented recovery process. For a hardware wallet, follow its device-specific instructions instead of typing its recovery words into an unrelated phone or browser app.

A protected offline copy and a deliberately encrypted backup are different from a screenshot, email, or plain-text cloud note. Keep any decryption password recoverable independently of the device holding the only copy. Oath’s optional [encrypted iCloud backup](https://oathwallet.org/features/icloud-wallet-backup) requires both the relevant backup file and its password; ordinary Apple Account access or an app unlock code does not replace them.

If your **device is lost**, recovery depends on the material and rules you preserved. If your **recovery phrase or key is exposed**, restoring it elsewhere recreates the same compromised authority. Changing an app password does not change those blockchain keys. The appropriate response depends on the compromise, but it can require moving remaining assets to a newly generated wallet from a trusted environment. Use the official [Oath Help Center](https://help.oathwallet.org/) for product-specific recovery instructions, and never send support your secrets.

## Connecting to an app is different from approving access

A decentralized application, or dapp, may ask to connect to your wallet, request a signature, or propose a transaction. Read each request on its own terms.

A basic connection can share your public address and let the app request actions. A **token approval** can authorize a spender to move a particular token up to an allowance. A **signature** can also carry consequential permission, even when signing itself has no network fee. “Sign to verify” is not a reliable description of what a request actually authorizes. [Ethereum scam prevention](https://ethereum.org/en/security/)

Check the requesting site, network, account, spender, amount, and any expiry or account-control change. If the wallet cannot explain the request well enough for you to understand it, stop rather than approve blindly.

Disconnecting a site does not cancel existing blockchain allowances. Revocation is a separate action and may require a transaction fee. It also cannot undo a completed theft or make a stolen private key safe again. [How token approval revocation differs from disconnecting](https://support.metamask.com/more-web3/learn/how-to-revoke-smart-contract-allowances-token-approvals/)

Unexpected tokens and NFTs are not a reason to visit a URL in their name or description. Anyone may be able to send an asset to a public address; its appearance in your wallet is not an endorsement.

## A wallet does not automatically make payments private

Public blockchains can expose addresses, transfers, and balances. An address may not contain your name, but a public post, exchange record, purchase, or repeated use can connect it to you. A wallet’s hidden-balance setting protects the view on your screen; it does not hide the blockchain record.

Where supported, fresh Bitcoin receiving addresses can reduce straightforward address reuse. They do not guarantee anonymity, and later spending can still link activity. [Bitcoin privacy guidance](https://bitcoin.org/en/protect-your-privacy)

Also read the wallet’s privacy policy. Balance providers, analytics services, and connected applications can introduce additional information flows. Self-custody and privacy are related concerns, but one does not automatically establish the other.

## How to choose and start using a wallet

Choose a wallet by the job you need it to do and the recovery process you can maintain. Start with these questions:

- **Support:** Does it support your exact asset, network, account type, and intended action? A visible token balance does not guarantee every operation is supported.
- **Control:** Who can authorize transactions, change account rules, or help recover access?
- **Review:** Can you understand the destination, asset, permissions, and total cost before approving?
- **Recovery:** What would you need if this device stopped working today? Can you keep those materials safely?
- **Evidence:** Are the documentation, release history, source code where available, and security disclosures clear? A public repository is useful evidence to inspect, not an automatic guarantee of safety.
- **Maintenance:** Is there a trustworthy official download route, a clear update process, and reachable support that never asks for your recovery secrets?

For your first setup, use the project’s verified website or official store listing. Create a wallet or follow the documented import process, enable the available device and app protections, and complete the backup checks. Then identify the exact receiving network before sharing an address. If you choose to fund it, begin with an amount you can afford to use for testing, taking fees and minimums into account.

Oath is a self-custody wallet for iPhone. Its [security page](https://oathwallet.org/security) explains the boundaries around local keys, signing, and optional backups. The [network guides](https://oathwallet.org/networks) describe supported receiving and fee requirements, and the [Help Center](https://help.oathwallet.org/) covers setup and everyday use. Start from the [official App Store listing](https://apps.apple.com/us/app/oath-bitcoin-crypto-wallet/id6780187283) when downloading it.

## Frequently asked questions

### Can someone steal my crypto with just my address?

A receiving address alone normally does not provide spending authority. It can reveal activity, attract unwanted tokens, or help someone target you with a convincing scam. Never confuse a public address with a private key or recovery phrase.

### Can I receive crypto while my wallet is closed?

For a normal on-chain transfer to a valid destination, yes. The network records the payment independently of the receiving app. Some payment systems, channels, and service-specific workflows have additional requirements, so check the particular product.

### Can I use the same wallet in two apps?

Compatible apps may access the same accounts using the same recovery material. This gives both installations access; it does not create separate funds or move anything on-chain. Differences in recovery format, account selection, or address derivation can lead to different accounts appearing. Oath’s [compatibility methodology](https://oathwallet.org/compatibility/methodology) explains why a successful import alone is not complete recovery evidence.

### Does creating another account isolate it from a stolen seed phrase?

No. If both accounts derive from the same compromised seed, changing the account label or selecting another account does not create an independent secret. A separately generated wallet has a separate recovery boundary.

### What happens if the wallet company closes?

For a conventional self-custody wallet, compatible software may restore access from your recovery material. It must support the relevant format, networks, accounts, and any additional policy. Product-specific backups, smart-account services, and custodial accounts can have different dependencies. Check your recovery route while the original wallet is still available.

### What if I lose both my device and my backup?

A conventional self-custody wallet may become permanently inaccessible if no valid signing or recovery route remains. Custodial services and some smart accounts have different recovery mechanisms, but those must actually exist for your account. Someone promising guaranteed recovery for an upfront payment deserves particular caution.

### Does a wallet protect me from a token losing value?

No. Key protection does not remove market risk, issuer restrictions, contract vulnerabilities, or network failures. A token displayed in a wallet is not a recommendation or a promise that it can be sold.

## Keep the three boundaries clear

Before you rely on any crypto wallet, know **who controls spending, how you would recover access, and exactly what you are authorizing**. Those answers make the interface easier to understand and give you a practical basis for comparing products.

Reviewed on **December 2, 2026**. The linked protocol specifications, network documentation, and product guides support the explanations above. Features and fees vary by wallet and network; use the current instructions and transaction details for the particular action you intend to take.
