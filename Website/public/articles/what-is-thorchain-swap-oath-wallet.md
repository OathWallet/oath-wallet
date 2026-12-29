# What Is THORChain? How to Swap Crypto with Oath Wallet

Learn how THORChain swaps work and how to use Oath Wallet to review routes, fees, approvals, streaming swaps, refunds and destination payments.

THORChain is a decentralized exchange protocol that lets people swap native assets across different blockchains. A supported route can exchange Bitcoin on Bitcoin for Ether on Ethereum, with the output arriving on its own network. Oath Wallet provides the account and signing controls you use to authorize a compatible swap.

This guide explains what happens between those two networks, what RUNE does, and how to use Oath with a THORChain route. In Oath 5.1.7 (117), the built-in Swap screen can request THORChain quotes directly. A compatible THORChain dApp can also send a supported transaction request to Oath for your review. Check the actual route and receiving network in either flow.

The THORChain interface references were reviewed on December 3, 2026. The Oath instructions use the 5.1.7 (117) source checked on December 29, 2026.

## What is THORChain?

THORChain is both a blockchain network and infrastructure for exchanging assets across other networks. It uses liquidity pools and a distributed network of node operators to coordinate these exchanges. A swap interface builds the request; your wallet authorizes the source transaction; the protocol processes the exchange and sends the destination asset.

For a native BTC-to-ETH swap, the intended result is BTC leaving Bitcoin and ETH arriving on Ethereum. You do not first need to turn your BTC into an Ethereum token representing Bitcoin. You also do not need to deposit into a centralized exchange account to use the protocol. [THORChain’s introduction](https://docs.thorchain.org/what-is-thorchain-and-rune) describes that architecture and the role of its native token.

The distinctions matter when reading a quote. THORChain is the settlement protocol. A website is the interface you are visiting. Oath is the wallet reviewing and signing a supported request. Those are separate components, and each has its own compatibility limits and risks.

## How does a native cross-chain swap work?

Consider an illustrative exchange from native ETH on Ethereum to native BTC on Bitcoin. The amount and exchange rate are deliberately omitted: a usable quote must be obtained at the time of the swap.

1. You choose ETH as the source asset and BTC as the destination asset in a compatible interface.
2. The interface prepares a quote and the transaction instructions for the route you select.
3. You review and authorize the source transaction in your wallet.
4. THORChain observes the inbound payment, processes the exchange using its liquidity, and schedules the outbound payment.
5. BTC is sent to the Bitcoin receiving address specified in the request.

There are separate transactions and confirmations on the source and destination networks. One swap action in an interface does not mean that both chains settle at the same instant. The protocol’s [native swap overview](https://docs.thorchain.org/native-cross-chain-swaps) explains how assets move through RUNE-paired pools.

![A native ETH-to-BTC swap: Oath authorizes the Ethereum transaction, THORChain processes the exchange, and native BTC arrives at the specified Bitcoin address. The destination payment must be verified separately.](https://articles.oathwallet.org/assets/articles/editorials/what-is-thorchain-swap-oath-wallet/how-a-thorchain-swap-works.png)

### What is RUNE used for?

RUNE is THORChain’s native asset. It connects the protocol’s liquidity pools, is bonded by node operators as part of the network’s security model, and pays for native THORChain transactions. An exchange between two external assets can pass through RUNE internally without you buying or holding RUNE first. [THORChain’s RUNE documentation](https://docs.thorchain.org/what-is-thorchain-and-rune) explains these roles.

The gas asset you need depends on the transaction you submit. Sending ETH from Ethereum requires ETH for Ethereum fees. Sending native RUNE from THORChain requires enough RUNE for the amount and applicable fee. A token that shares a ticker on another network is not automatically the same asset. See [using THORChain and RUNE in Oath](https://help.oathwallet.org/articles/use-thorchain).

### Where are the assets during the swap?

THORChain uses protocol vaults controlled through threshold signing by groups of nodes. Nodes observe external networks and collectively authorize outgoing payments. Your Oath recovery phrase is not shared with those nodes.

However, once you authorize a deposit, the deposited funds are under the protocol’s execution rules while the swap is processed. Keeping your wallet keys does not mean the deposited amount remains freely spendable in your wallet. Distributed custody reduces reliance on a single operator; it does not eliminate software, validator or vault risk. Read the protocol’s [vault and threshold-signature overview](https://docs.thorchain.org/technical-documentation/technology/bifrost-tss-and-vaults).

## How Oath Wallet connects to THORChain

There are two paths to understand before starting.

**A compatible dApp with Oath as the signing wallet.** The dApp prepares the swap and asks Oath to authorize a supported transaction. Oath supports THORChain WalletConnect requests, including recognized native RUNE swap deposits, and recognized THORChain deposits on supported EVM networks. The review can show the input, destination network, receive estimate and transaction details when the request is understood. An unfamiliar or more complex request may instead appear as a protocol deposit or a general transaction. [Oath’s THORChain request guide](https://help.oathwallet.org/articles/walletconnect-thorchain) describes what to inspect.

**Oath’s built-in Swap screen.** Open **Wallet → Swap** to request a route for the assets and networks you select. Oath compares supported LI.FI and Uniswap quotes and can request native cross-chain quotes directly from THORChain. Supported THORChain pairs can include Bitcoin Cash, Litecoin, Dogecoin, XRP and RUNE, alongside compatible Bitcoin, EVM, Solana and Tron assets. Active pools, network conditions and account type determine availability. Inspect the route, minimum receive amount, fees and receiving account in the review. Oath prepares the native deposit and follows the destination payout or refund separately. See the [Oath Swap guide](https://help.oathwallet.org/articles/swap-assets).

For the built-in flow, choose the pay and receive assets in Swap, select an available THORChain route, review its terms and authenticate. Return to Activity to follow settlement. The steps below describe the separate dApp path. A website offering WalletConnect does not prove that every asset it lists can be signed by every connected wallet.

## Before you start

Prepare the source account and the receiving account before obtaining a quote:

- Use the current Oath app from the [official Oath website](https://oathwallet.org/), and confirm that you can access the intended wallet.
- Check the exact asset and network of the spendable balance. ETH on Ethereum and ETH on Base are separate balances with separate routes and fees.
- Leave the required native gas asset available on the source network. A token balance alone may not cover its transaction fee.
- Open **Receive** for the destination asset and network in Oath. Copy the address from that account, then compare it with the destination shown by the swap interface.
- Keep the amount above the interface’s current minimum and within an amount whose loss you could tolerate. A small first swap can help verify a workflow, but an amount below minimums may not be processed.

You should never enter a recovery phrase, private key or wallet-backup password into a swap website. Connecting and signing use the wallet’s existing account. If you need the fundamentals first, read [what a crypto wallet is](https://articles.oathwallet.org/what-is-a-crypto-wallet).

## How to swap on THORChain using Oath Wallet

### 1. Open a verified swap interface

Start at [thorchain.org](https://thorchain.org/) and follow its Swap link to [THORChain Swap](https://swap.thorchain.org/). Check the hostname before connecting. Avoid choosing a site solely because it appears in an advertisement or a message claiming to be support.

The official interface currently supports more than one underlying protocol. Its branding alone is therefore not enough to identify the route. For this guide, use a route that explicitly identifies THORChain in its quote or route details. If you cannot confirm the protocol, do not label that route a THORChain swap.

### 2. Connect the intended Oath account

In the interface checked for this guide, open **Wallet → Connect Wallet → WalletConnect**. Select only the chains you intend to use and that Oath supports for this connection, then choose **Connect WalletConnect** to open the connection dialog. The current WalletConnect chain selector includes Ethereum and THORChain; its available signing connections are narrower than the interface’s full asset catalog.

On a second screen, use Oath’s WalletConnect scanner to scan the connection QR. On the same phone, use the compatible Oath opening link if the connection dialog offers it. Review the website, requested networks and selected account in Oath before approving the session. See [connecting Oath to THORChain dApps](https://oathwallet.org/networks/thorchain).

Connecting creates a session; it does not authorize a swap. If Oath is not offered, the link does not open correctly, or the requested chain is unsupported, stop and use a documented compatible connection. Do not import your recovery phrase into the website to work around a connection problem.

### 3. Select the source and destination assets

Choose the asset you will spend, its network, and the amount. Then choose the asset you want to receive and its exact network. For example, native ETH on Ethereum to native BTC on Bitcoin is a cross-chain pair; wrapped BTC on an EVM chain is a different destination asset.

Use the destination address from the corresponding **Receive** screen in Oath. If the dApp requires a receiving-wallet connection that it cannot establish, do not substitute an address from another chain. Use the interface’s documented destination-address flow, if available, or choose a compatible interface.

A website may list an asset for receiving even when the connected wallet cannot sign transactions spending that asset. Check both sides of the route separately.

### 4. Review a fresh THORChain quote

Read the route before continuing. You should be able to identify:

- The source asset, source network and amount leaving your account.
- The output asset, destination network and receiving address.
- The execution protocol, including whether the route actually uses THORChain.
- The estimated output and the minimum receive or other price-protection condition.
- The source-network fee, route fees and any interface or affiliate fee disclosed.
- The quote expiry and estimated completion time.

An estimate is not a guaranteed receipt. A quote can expire before you sign, and pool conditions can change. Refresh the quote after changing the amount, recipient, route or protection settings. THORChain’s [swap integration guide](https://dev.thorchain.org/swap-guide/quickstart-guide.html) specifically warns against reusing expired transaction instructions.

### 5. Review the request inside Oath

Compare Oath’s request with the quote you just reviewed. Check the originating website, source account, network, amount and intended destination. For a recognized THORChain swap, inspect the receive asset, destination chain, estimated output and available protection details as well.

A protocol vault or router may appear as the source transaction’s recipient. That address can differ from the address where you receive the final asset. The swap instruction must still specify the correct ultimate destination. Do not approve merely because a familiar asset symbol or website name appears.

If Oath displays a general transaction or protocol deposit instead of a readable swap, treat the missing explanation as something to resolve. Do not infer a destination or guaranteed output that the review does not establish. Reject a request you cannot independently understand. Oath’s recognized-swap review is deliberately limited; it does not translate every possible memo or dApp instruction into a simple swap.

### 6. Authorize only the intended transactions

An ERC-20 token route may ask for a token approval before the swap transaction. These are separate authorizations. Check the token, spender and spending limit; an approval can remain active after a swap and may incur its own network fee. Native-asset routes may not require that token-approval step. The protocol’s [usage guide](https://docs.thorchain.org/how-to-use-thorchain) describes this distinction.

Review the final swap request again after any approval completes, especially if a new quote is presented. Authorize only when the amount, route and destination still match your intent. A successful approval alone does not mean a swap has started or finished.

### 7. Follow the swap through to the receiving transaction

Keep the interface’s swap reference and source transaction hash. Follow its progress view and the relevant Oath History entry. A confirmed source transaction proves the inbound transfer happened; it does not prove the destination payment arrived.

Use the interface’s transaction-tracking link, or a tracker linked from [THORChain’s official website](https://thorchain.org/), to follow processing and the outbound transaction. Verify that the destination transaction pays the expected address on the correct network. Then check the receiving account in Oath. A pending balance refresh is a different issue from a missing on-chain payment.

## Fees, price impact and minimum receive

A THORChain swap can involve several costs. The source-chain transaction uses that chain’s fee asset. The pool exchange has a liquidity fee. The protocol charges for the outbound payment, and the interface may add an affiliate or integrator fee. A token approval can add another source-chain transaction. Some costs are deducted from the output; others require a separate spendable balance. Review the complete quote and the wallet’s fee estimate together. [THORChain’s fee documentation](https://docs.thorchain.org/technical-documentation/technical-deep-dive/fees) explains the components.

**Price impact** is the effect of your trade on the pool’s exchange rate. A larger trade relative to available liquidity can produce a less favorable result. **Slippage tolerance** is the execution variation you permit under the interface’s protection settings. Raising tolerance may allow a worse outcome; it does not remove the trade’s price impact. [THORChain’s liquidity explanation](https://docs.thorchain.org/liquidity) describes the relationship between pool depth, trade size and execution.

**Minimum receive** is a protection condition attached to the swap request. It is different from the larger, prominently displayed estimate. Read the interface’s explanation of whether the amount is net of applicable fees and how it handles partial or refunded execution. Never assume a previewed receive amount is guaranteed simply because it appears in the wallet. [The swap guide](https://dev.thorchain.org/swap-guide/quickstart-guide.html) explains quote fields and output limits.

There is no permanent fee percentage or universal minimum amount that accurately describes every route. Network costs, liquidity and interface charges vary.

## What are streaming swaps?

Streaming lets the protocol divide a swap into smaller internal exchanges instead of executing the entire amount against a pool at once. This can reduce price impact, but execution may take longer and conditions can move during the process. Depending on the current queue and interface, streaming parameters may be selected automatically rather than through a visible toggle.

The user generally makes one inbound deposit for the stream; the protocol handles the internal pieces. Do not manually split and resend payments to imitate it. A stream can have a partial result: an executed portion may produce the destination asset while an unexecuted remainder is refunded. A complete accounting may therefore involve both an output payment and a refund. See [THORChain’s streaming-swap documentation](https://dev.thorchain.org/swap-guide/streaming-swaps.html).

## Why a swap may be delayed or refunded

A cross-chain swap has several stages: source-chain confirmation, observation by THORChain, any additional confirmation requirement, swap execution, outbound scheduling, and destination-chain confirmation. The amount, chains and network conditions affect timing. An estimated duration is not a deadline or service guarantee. [THORChain’s fees and wait-times guide](https://dev.thorchain.org/swap-guide/fees-and-wait-times.html) describes those stages.

If a valid inbound swap cannot execute under its conditions, the protocol may refund it. Refunds can incur fees, so the returned amount may be smaller than the deposit. Do not assume every incorrect transfer is refundable: wrong networks, stale vault addresses, malformed instructions or amounts below protocol thresholds can lead to loss. The [memo documentation](https://dev.thorchain.org/concepts/memos.html) explains why transaction instructions and minimum amounts matter.

When something appears stuck:

1. Check whether the source transaction exists and is confirmed on the source chain.
2. Use the swap tracker to identify the current stage rather than submitting another payment.
3. Check for an outbound transaction, a refund, or a partial result, and inspect each on the appropriate explorer.
4. If an output transaction is confirmed, compare its recipient with your intended Oath receiving address and refresh the correct account and network.
5. If you need help, provide the public transaction hash, selected networks and a description of the stage. Keep recovery words, private keys and backup passwords private.

Do not pay someone who promises to “unlock” a pending swap by receiving your recovery phrase or an extra recovery deposit.

## Important limits and risks

**Self-custody does not remove execution risk.** THORChain’s security relies on its software, node operators, economic incentives and external-chain integrations. Chains or swap operations can be paused. A decentralized protocol can still experience defects, attacks and operational disruption. Its [security and governance documentation](https://docs.thorchain.org/network-security-governance) explains the mechanisms, rather than a guarantee against loss.

**A memo can be an instruction, not a note.** In THORChain transactions it can specify the action, destination and limits. Let the compatible interface construct it, then review what you are authorizing. Do not reuse a memo or vault address from an old transaction, a tutorial, or a support message. Vault addresses change, and the [vault lifecycle documentation](https://docs.thorchain.org/technical-documentation/technology/bifrost-tss-and-vaults) warns that sending to an inactive vault can permanently lose funds.

**Disconnecting is different from revoking permission.** Ending a WalletConnect session does not reverse a confirmed swap and does not, by itself, revoke an on-chain token approval. Review any spending permissions separately when they are no longer needed.

**Public transactions are not private activity.** Wallet addresses and transaction records can link the source and destination of an exchange. Do not assume a cross-chain route hides your activity from observers.

## Frequently asked questions

### Do I need RUNE to swap ETH for BTC?

You generally do not need to hold RUNE just because THORChain uses it internally. You do need the source asset and enough of the source network’s fee asset. If you are spending native RUNE, account for the native THORChain fee too.

### Can I swap Bitcoin directly from Oath through WalletConnect?

Do not assume that from the presence of BTC in a dApp’s asset list. The interface’s supported WalletConnect signing chains and Oath’s supported request methods must both cover the source account. The official interface checked for this guide did not list Bitcoin in its WalletConnect chain selector. This guide therefore does not promise BTC-source WalletConnect signing through that path. Receiving BTC at your own Bitcoin address is a separate capability.

### Does every swap in Oath use THORChain?

No. Oath’s built-in Swap flow uses its documented quote providers and the route available for your chosen pair. Inspect the route details. To deliberately use a THORChain dApp, connect Oath through a supported connection and verify that the selected execution route identifies THORChain.

### Is THORChain the same as a bridge?

For the native swap described here, you exchange one asset for another asset on its own chain. You are not simply receiving a wrapped representation of the same asset on a new network. The protocol still needs cross-chain observation and vault infrastructure, so the absence of a wrapped token does not remove infrastructure risk.

### Can I cancel after signing?

Do not assume so. Before a transaction is submitted, you can reject the request. Once broadcast or deposited, cancellation depends on the transaction state and the protocol or interface’s actual supported behavior. Closing the website or disconnecting the wallet does not cancel an on-chain instruction.

### Why does Oath show a deposit instead of a swap?

The request may use a memo or transaction form that the readable swap decoder does not support. A generic review is not proof that the transaction is harmless or that the displayed source payment guarantees the output you expect. Resolve the instruction and destination before approving, or reject it.

### How do I know the swap is finished?

Verify the receiving transaction on the destination chain and the intended address. For a partial or refunded swap, account for any refund as well. A source confirmation, completed token approval or successful signature alone is insufficient.

## Continue with Oath

Keep the [Oath Swap guide](https://help.oathwallet.org/articles/swap-assets), [THORChain request review](https://help.oathwallet.org/articles/walletconnect-thorchain), and [THORChain network guide](https://oathwallet.org/networks/thorchain) available while preparing your first route. Start from a fresh quote, compare it with the request in Oath, and follow the exchange all the way to its destination payment.
