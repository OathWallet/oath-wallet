# Withdraw Bitcoin Cash from Kraken to Oath

Receive BCH from Kraken in Oath. Match the Bitcoin Cash network and CashAddr address, then trace the withdrawal to its on-chain payment.

Open **Bitcoin Cash Receive** in your intended Oath wallet and copy its address. In Kraken’s web interface, select **Portfolio → Withdraw**, choose **Bitcoin Cash (BCH)** and the **Bitcoin Cash** network, then paste the address and review the withdrawal. Account and regional availability determine whether Kraken offers the route to you. Follow the controls currently shown in your account. [Kraken’s withdrawal instructions](https://support.kraken.com/articles/360000672763-how-to-withdraw-cryptocurrencies-from-your-kraken-account)

## Match the BCH address and network

Oath’s Bitcoin Cash Receive screen provides your BCH destination. Check the active wallet before copying it. Keep the address format and its prefix exactly as shown. Kraken lists CashAddr addresses beginning with **bitcoincash:q** or **bitcoincash:p** as supported for Bitcoin Cash. If the address is rejected, compare it with Kraken’s current requirements and contact Kraken before changing any characters. [Oath Bitcoin Cash guide](https://oathwallet.org/networks/bitcoin-cash) · [Kraken address formats](https://support.kraken.com/articles/360001474826-supported-address-formats-for-cryptocurrency-withdrawal)

| Item | What to compare |
| --- | --- |
| Asset | Bitcoin Cash / BCH in Kraken and Oath |
| Network | Bitcoin Cash on the sending side and receiving side |
| Destination | The complete address from your selected Oath wallet |
| Recipient amount | The amount Kraken says will reach the destination after its withdrawal rules |

BTC uses the Bitcoin network. A request for a “Bitcoin address” needs clarification when the intended payment is BCH. A token carrying the BCH name on another network also has its own transfer rules. [Prepare a transfer](https://oathwallet.org/networks/choose-token-network)

## Review the withdrawal

Add or choose the destination in Kraken, enter your amount and compare the final destination and network with Oath. Read Kraken’s fee, minimum and available withdrawal balance before confirming. Complete any account security prompt through Kraken’s interface. These instructions cover the Kraken web interface. Kraken Pro and other products can use different navigation. [Kraken withdrawal steps and holds](https://support.kraken.com/articles/360000672763-how-to-withdraw-cryptocurrencies-from-your-kraken-account)

Use the final withdrawal screen for current amounts. Keep some BCH available if you plan to send onward from Oath because that later transfer has its own network fee. [Kraken fees and minimums](https://support.kraken.com/articles/360000767986-cryptocurrency-withdrawal-fees-and-minimums) · [Oath BCH fee guidance](https://oathwallet.org/networks/bitcoin-cash)

## Follow the payment to your receiving address

Open the withdrawal in Kraken’s activity. When it provides a public BCH transaction ID, use the explorer link in the record. Verify Bitcoin Cash, the confirmation state and the output paying your address. A batch transaction can contain several recipients, so compare your destination output and amount. Refresh the same Oath wallet after confirming delivery. [Understand transaction status](https://help.oathwallet.org/articles/transaction-status)

An exchange request reference helps Kraken locate its internal record. A blockchain transaction ID lets you inspect a broadcast transaction. If Kraken has provided only its internal reference, read the account notices, holds and withdrawal status. Check current service availability and contact Kraken through its official support if the withdrawal needs investigation. [Kraken status](https://status.kraken.com/) · [Kraken withdrawal help](https://support.kraken.com/articles/360000672763-how-to-withdraw-cryptocurrencies-from-your-kraken-account)

## A worked receipt example

Consider a synthetic withdrawal whose confirmation screen states that **0.25 BCH** will reach **your BCH address**. Those labels describe a comparison and provide no funding destination or fee quote.

| What the record shows | Your next check |
| --- | --- |
| Only an internal withdrawal reference | Read the withdrawal notices and status in Kraken |
| A public transaction ID with no confirmation | Track that same BCH transaction |
| A confirmed output of 0.25 BCH to your address | Refresh the matching Oath wallet and keep the public receipt |
| A different network or destination | Contact the relevant service about the original withdrawal |

The receiving address and transaction ID are enough to inspect the public payment. Recovery words and private keys stay in your wallet. For a confirmed payment that still appears missing, follow the [missing-transfer guide](https://help.oathwallet.org/articles/find-missing-transfer).

## Sources and next steps

Kraken documentation was reviewed on **December 2, 2026**. Oath source references were updated on **December 22, 2026** against [Oath 5.1.4 (114) receiving source](https://github.com/OathWallet/oath-wallet/blob/9559732751426383e6caa11bfc43b1084108a212/OathAtmosphere/Home/OathReceiveSheet.swift). The receipt is synthetic. Account eligibility and a funded Kraken withdrawal remain unverified. Confirm availability in your own account before proceeding.

[Get Oath for iPhone](https://apps.apple.com/us/app/oath-bitcoin-crypto-wallet/id6780187283) · [Receive BCH in Oath](https://oathwallet.org/networks/bitcoin-cash) · [Trace a missing transfer](https://help.oathwallet.org/articles/find-missing-transfer)
