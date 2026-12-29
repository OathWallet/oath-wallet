# Swap and Bridge Crypto Directly in Oath Wallet

Oath Wallet supports token swaps and bridging. Learn how to compare routes, review fees and minimum receive, and follow a swap through to its destination.

Oath Wallet now supports swapping and bridging directly in the app. In version 5.1.7, build 117, the Swap tab lets you choose what to pay, what to receive and which networks to use, then review the transaction before authenticating.

A swap can be a straightforward exchange between two tokens on the same network. A cross-network route can involve an exchange, a bridge and a final exchange on the receiving network. Those extra steps affect the fees, the time involved and how you check that the transfer has finished.

We’ve brought these actions into one flow, with route comparison, a Max amount that accounts for network costs, and progress you can follow in History. Here’s how each part works.

## Swap tokens on the same network

For a same-network swap, choose the asset you hold and the supported asset you want to receive, keeping the network the same on both sides. Oath prepares the available quote for that selection and amount.

The asset’s network is part of its identity. A token with the same name or ticker on another network can be a different asset, with a different contract and different liquidity. Check the full selection on both sides before continuing.

## Bridge between supported networks

For bridging, choose a different receiving network. Oath looks for a supported route between your selected assets and networks. Depending on the pair, that route may include a swap before the bridge, a swap after it, or both.

For example, selecting Ethereum on the pay side and Base on the receive side asks for a cross-network route. The receiving network determines where the resulting asset will be available, so choose the network you intend to use after the transfer.

Providers, liquidity, account type and network conditions all affect availability. The route returned for your selection is what matters.

## Compare the available quotes

Oath compares available LI.FI and Uniswap quotes for supported same-network swaps. Supported cross-network routes can use LI.FI, which can combine exchanges and bridges, or direct THORChain quotes for compatible native assets. THORChain markets are checked independently of the other providers.

In 5.1.7 (117), supported THORChain pairs can include Bitcoin Cash, Litecoin, Dogecoin, XRP and RUNE, alongside supported Bitcoin, EVM, Solana and Tron assets. The active pools and current quote determine which pair is available. Oath prepares the native deposit and follows the destination payment or refund as a separate step.

The quote shows the proposed exchange for the amount you entered. Review the receive amount alongside the fees and route steps. Quotes can change as prices, liquidity and network costs change, so use the current review when deciding whether to continue.

You can read more about the underlying services in the official [Uniswap swap documentation](https://developers.uniswap.org/docs/get-started/concepts/traders/swaps) and [LI.FI routing overview](https://docs.li.fi/introduction/use-cases/wallets).

## Review what you’re authorizing

Before confirming, check the details that define the transaction:

- The asset, amount and network you’re paying from.
- The asset and network you expect to receive on.
- The minimum receive amount.
- The receiving address.
- Any approval limit, network fees and additional route steps.

The estimated receive amount and the minimum receive amount serve different purposes. The estimate describes the quoted outcome. The minimum is a limit included in the terms you review. Prices can move between quoting and execution, which is why that limit deserves attention.

Some tokens require a permission or approval step before the exchange can execute. An on-chain approval has its own network cost. It authorizes the specified spending permission; the exchange is a separate step in the route.

Oath asks you to authenticate the reviewed terms. If the route or payout limit changes, another review is required. Take that opportunity to check the new details before authorizing them.

## Use Max while leaving room for costs

The balance shown in a wallet and the amount available to exchange can differ. Sending or swapping a native asset also requires enough of that asset to cover the network fee. Some networks have account funding or rent requirements, and a route may have further costs to reserve.

Oath’s Max calculation accounts for the estimated network costs and required balances when preparing the amount. This includes gas, applicable account rent and costs associated with outstanding route steps.

These are estimates made during preparation. Review the final amount and fees before confirming, especially if you’ve changed the asset, network or route.

## Follow the transfer through to the destination

A cross-network route can continue after its first transaction is confirmed. The bridge or receiving exchange may still be processing, so the source transaction is one part of the progress to follow.

Oath checks the receiving transaction before presenting a verified payout. Pending, completed, partial, failed and refunded outcomes remain distinct. That distinction helps you understand what actually happened to the route.

If a route reports a partial outcome, inspect the asset, amount and network received. If it reports a refund, check the corresponding details. A route that takes longer than expected should be checked in its existing record before you start another transfer.

## Keep the related transactions together in History

A swap may produce several records: an approval, the source transaction and a receiving transaction on another network. Oath groups related steps with the swap while keeping their individual transaction hashes, amounts, fees and status available to inspect.

Route and submission records are retained across reopening the app. History gives you a place to return to the exchange and check its progress, rather than reconstructing it from separate transactions.

## Start a swap in Oath

1. Open **Swap** and select the wallet and account you intend to use.
2. Choose the pay asset, receive asset and exact network on each side.
3. Enter an amount, or use **Max** to prepare an amount that accounts for the required costs.
4. Review the quote, minimum receive amount, recipient, approval limit and fees.
5. Confirm and authenticate the terms you intend to authorize.
6. Follow the route’s progress and open **History** to inspect its transactions and outcome.

For the step-by-step instructions, see [Swap assets and follow a cross-network route](https://help.oathwallet.org/articles/swap-assets). The [5.1.7 release notes](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.7-build117) cover the rest of this update, and our guide to [where network fees go](https://articles.oathwallet.org/where-crypto-network-fees-actually-go) explains the costs behind an on-chain transaction.
