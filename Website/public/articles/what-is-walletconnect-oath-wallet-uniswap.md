# What Is WalletConnect? How to Use It with Oath Wallet

Learn how WalletConnect works and connect Oath Wallet to Uniswap with real app screenshots. Understand sessions, signatures, token approvals and disconnection.

WalletConnect lets a crypto wallet communicate with an application so you can connect an account, review requests and authorize supported actions from your wallet. With Oath, that can mean opening Uniswap in a browser, connecting your selected wallet, and reviewing a signature or transaction on your iPhone.

Current Oath guide references use **5.1.5 (115)**. The captured screens retain the version described above; labels and available options can differ from the installed app.

The distinction that matters is permission. **Connecting an account, signing a message, approving a token and submitting a swap are different actions.** Understanding each one makes the whole experience easier to follow.

This guide explains WalletConnect and walks through a Uniswap example using Oath. The screenshots are real captures of Oath's interface running in an iOS simulator, with synthetic balances and simulated requests. They were captured from the Oath 5.1.3 source with demo inputs. No live Uniswap connection, signature, token approval or swap was performed. The amounts, prices, fees and example address are for illustration; never send funds to an example address.

## What is WalletConnect?

WalletConnect is a communication protocol and network connecting compatible wallets and applications. An application can ask a wallet for public account information or send a supported signing request. The wallet presents the request and handles the user's response.

WalletConnect supports multiple blockchain ecosystems, but a particular connection depends on the networks and actions implemented by both the application and the wallet. Its infrastructure routes encrypted communications between them. It does not replace the blockchain that processes a transaction. See the official [WalletConnect network overview](https://docs.walletconnect.com/network).

In our example, the responsibilities are separate:

- **Oath Wallet** holds your wallet locally and presents the account, permission and transaction reviews.
- **The Uniswap web app** provides the interface where you select assets and request a swap.
- **WalletConnect** carries the connection proposal, requests and responses between the application and wallet.
- **The selected blockchain** records an on-chain approval or swap when a valid transaction is submitted and processed.

WalletConnect is therefore not a wallet you import funds into, and a connection is not a deposit. You do not give Uniswap your Oath recovery phrase to use it. If you are new to keys and accounts, start with [What is a crypto wallet?](https://articles.oathwallet.org/what-is-a-crypto-wallet).

## How a WalletConnect connection works

There are three useful concepts: pairing, a session and a request.

**Pairing starts the conversation.** The application presents a WalletConnect QR code or link. Your wallet opens it so the two sides can begin communicating. A pairing QR is different from a receiving-address QR: it contains connection information, including cryptographic material used for that pairing. Keep an active pairing QR or link private; do not post it in a support chat or on social media. The protocol's [pairing URI specification](https://specs.walletconnect.com/2.0/specs/clients/core/pairing/pairing-uri) describes these fields.

**A session defines the approved connection.** The proposal identifies the application and requested accounts, networks and methods. Methods are the kinds of requests an application wants to make, such as asking for a message signature or sending a transaction. Some networks or methods may be required; others may be optional.

**A request asks for a particular action.** After the session is established, the application can send requests within that session's capabilities. In Oath, you review later signing and transaction requests independently. The session can remain available until it is disconnected or expires; its lifecycle is separate from the individual requests. WalletConnect documents [session approval, requests and disconnection](https://docs.walletconnect.com/wallets/ios/usage) as distinct operations.

For example, connecting an Ethereum account allows an application to learn the approved public address and ask for supported actions. It does not mean you have approved a particular USDC allowance or accepted a swap price.

## What can a connected application see or do?

An application receives the public accounts you approve for the session. Public blockchain activity associated with those addresses can be looked up, including balances and transaction history. Connecting can therefore associate that activity with your visit to a website, even though you have not given the website your private key.

The application can also request actions supported by the session. Treat each request as a new decision. An expected website name does not establish that the requested amount, destination, contract or permission is appropriate.

Oath's connection review shows website details and available verification information. WalletConnect's [Verify service](https://docs.walletconnect.com/wallets/features/verify) combines domain information with threat intelligence to help identify suspicious connections. A matching-domain indicator is useful context; it is not a guarantee that every contract, token or transaction associated with the site is safe. An encrypted connection protects communication, but it cannot make a harmful request beneficial.

In the screenshots below, **Uniswap (demo)** and the matching website status are simulated inputs. They illustrate where to look in Oath; they are not evidence of a live verification check.

## Before connecting Oath to Uniswap

Open the current Oath app and select the wallet you intend to use. A wallet name is a convenient label; the account address and network establish which on-chain account is involved. Check them whenever more than one wallet or account is available.

For an Ethereum transaction, keep enough ETH available for the network fee. A USDC balance alone does not pay a conventional Ethereum transaction's gas. Fees and token availability depend on the network and operation, so review the actual estimate when you transact. Connecting by itself does not submit an Ethereum transaction.

Our demonstration wallet shows **0.5 ETH and 250 USDC**, with a synthetic total of **$1,150**. That total uses an illustrative ETH price, not a current market quote. The balances are populated in the app's demo environment; the image is a capture of Oath's rendered Home screen.

![Real Oath Home screen showing Demo wallet with synthetic balances of 0.5 ETH and 250 USDC and an illustrative total of 1,150 US dollars.](https://articles.oathwallet.org/assets/articles/editorials/what-is-walletconnect-oath-wallet-uniswap/oath-demo-wallet.png)

**Demo screen — prepare your wallet.** Select the intended wallet and network before starting. The scanner control at the top of Home is used when the WalletConnect QR is displayed on another screen. This wallet has no signing keys or real funds behind the illustrated balance.

Open the [official Uniswap web app](https://app.uniswap.org/) from a trusted bookmark or a carefully checked address. For this example, the hostname is **app.uniswap.org**. A copied logo or a similarly spelled domain is not enough to identify a site. You can use Oath with the web app without importing your wallet into the separate Uniswap Wallet app.

## Step 1: Start the connection in Uniswap

In the Uniswap web app, choose **Connect**, then **WalletConnect** when needed to find your wallet. The exact chooser can change as the web app evolves.

If Uniswap is open on a computer or another screen, display its WalletConnect QR and scan it with Oath's Home scanner. If it is open in the browser on the same iPhone, choose Oath from the available wallet options and open the offered app link. You do not need to point your phone's camera at its own display.

Unlock Oath if prompted. The connection proposal should appear in Oath. These paths follow [Uniswap's connection instructions](https://support.uniswap.org/hc/en-us/articles/8121191796749-How-to-connect-a-wallet-to-the-Uniswap-web-app) and [Oath's WalletConnect help guide](https://help.oathwallet.org/articles/connect-dapp).

If the handoff does not arrive, return to the connection chooser and start a fresh attempt. Avoid collecting multiple old QR codes and pending proposals. Never enter recovery words into a web page to repair a connection.

## Step 2: Review the connection in Oath

Oath presents the application identity, selected wallet, networks, connection permissions and website details. Read this screen before choosing **Connect wallet**.

![Real Oath WalletConnect consent screen for simulated Uniswap demo, showing app.uniswap.org, Demo wallet, Networks, Connection permissions, Website details and Connect wallet and Reject buttons.](https://articles.oathwallet.org/assets/articles/editorials/what-is-walletconnect-oath-wallet-uniswap/oath-uniswap-connection.png)

**Demo screen — review the proposal.** This is Oath's actual consent interface with a simulated Uniswap request. The website status is also simulated. No session was created with the live Uniswap site.

Work through the fields deliberately:

1. **Website:** Check the origin and any verification warning. Confirm that you started the connection from the intended site.
2. **Wallet:** Choose the wallet whose public account you want to share. Do not assume the first available wallet is the right one.
3. **Networks:** Open the network list. Approve the networks you need where the proposal allows a choice. If a required network or method is unsupported, use a supported flow rather than trying to force acceptance.
4. **Connection permissions:** Read the kinds of requests the application wants to make. Permission to ask for a signature is distinct from your approval of a particular message.
5. **Decision:** Connect only when the proposal matches your intention; otherwise reject it.

Oath's portfolio coverage and its WalletConnect capabilities are separate. A network appearing in your portfolio does not establish that every application, transaction format or WalletConnect method on that network is supported.

## Step 3: Return to Uniswap and check the account

After a successful connection in normal use, return to the Uniswap browser tab. Confirm that it shows the intended account and network before choosing assets or entering an amount. If the address is abbreviated, open the account details to compare it properly.

![Real Oath WalletConnect result screen displaying a simulated connected state for Uniswap demo and explaining that requests still require review.](https://articles.oathwallet.org/assets/articles/editorials/what-is-walletconnect-oath-wallet-uniswap/oath-uniswap-connected.png)

**Demo screen — connection state.** This capture demonstrates Oath's connected-state interface. It was produced locally for the guide and does not record a live session. A real connected state establishes communication; it does not establish that a trade or approval has happened.

If Uniswap shows a different balance from Oath, first compare the account, network and token contract. USDC on Ethereum and USDC on another network are separate balances. The same address can appear across EVM networks without those networks sharing a balance.

## Step 4: Understand the next request before approving it

An application can ask for several different things during a single visit. The wording on the website is only part of the context; inspect the request Oath actually displays.

### A message signature or sign-in request

A signature can establish that you control an address. A structured Sign-In with Ethereum message includes details such as the requesting domain, address, chain ID, nonce and issuance time, with optional expiration information. Check that the site and purpose match your action. The [Sign-In with Ethereum specification](https://eips.ethereum.org/EIPS/eip-4361) defines this authentication format.

Do not assume every signature request is a harmless login. Typed data can encode a spending permission or other authorization. A request may require no immediate network fee and still have consequences. Oath's [signature review guide](https://help.oathwallet.org/articles/dapp-signatures) explains how to examine the domain, message and permission details.

### An on-chain token approval

For a standard ERC-20 token, an approval gives a particular spender an allowance. It is usually a separate on-chain transaction, with a network fee. The spender may be a contract involved in the swap flow rather than the website itself. An approval does not, by itself, establish that a swap completed. See [Uniswap's explanation of approval transactions](https://support.uniswap.org/hc/en-us/articles/8120520483085-What-is-an-approval-transaction).

Our example shows a **25 USDC** allowance against a synthetic **250 USDC** balance. It uses the Ethereum USDC token and the Permit2 spender as demonstration inputs. It illustrates a bounded permission, not a recommended trading amount or a claim about the allowance Uniswap will request for your transaction.

![Real Oath approval review screen with mock Ethereum USDC data, a 25 USDC spending limit, Uniswap Permit2 as the spender and an illustrative network fee.](https://articles.oathwallet.org/assets/articles/editorials/what-is-walletconnect-oath-wallet-uniswap/oath-usdc-approval.png)

**Demo screen — a separate spending permission.** This is Oath's real approval review with synthetic request data. No approval was signed or broadcast. Review the token, network, spender and allowance before proceeding in a real session.

Check the contract identity as well as the symbol. Token names can be copied. Consider how much access the application needs, whether an existing allowance is already sufficient, and whether the wallet and application support using a smaller limit. An unlimited allowance can expose more than the amount of the swap you intend to make.

### A Permit2 signature

Permit2 separates an on-chain token allowance to the Permit2 contract from the signed authorization used by a protocol. That authorization can specify a spender, amount and time limit. Review those details even when the signature itself has no network fee.

The two layers are important: expiration of a particular signed permission does not mean the underlying ERC-20 allowance has disappeared. A malicious signature can misuse an existing allowance. [Uniswap's Permit2 documentation](https://support.uniswap.org/hc/en-us/articles/39683402190733-What-is-a-Permit2-approval) describes both the flow and its risks; [Oath's Permit2 guide](https://help.oathwallet.org/articles/permit2-access) explains the different forms of access and invalidation.

### The swap transaction

When you choose assets and an amount in Uniswap, review the quote before asking the wallet to act. A flow may include a token approval, a permit signature and the swap transaction, depending on the assets, route and existing permissions. Native-asset and already-approved flows may require different steps.

For each transaction, check the selected wallet and network, assets involved, amount being spent, receiving details, available minimum-output information, network fee and any warnings. Oath can provide a readable review for recognized operations; unfamiliar contract calls may require technical inspection. If you cannot explain what a request authorizes, reject it and investigate. Use the [Uniswap swap instructions](https://support.uniswap.org/hc/en-us/articles/8370549680909-How-to-swap-tokens-with-the-Uniswap-web-app) and [Oath's dApp swap guide](https://help.oathwallet.org/articles/dapp-swap) for the full review flow.

Submission is another stage, not proof of completion. Follow the transaction status on the correct network and verify the result before treating the swap as settled. This article's example stops at simulated reviews and does not demonstrate a completed trade.

## How to disconnect WalletConnect in Oath

Open **Settings → WalletConnect**, or **Permissions → Connected DApps**, and select the intended session. Check the website, accounts and networks, disconnect it, and verify that it is no longer active. Oath's [disconnect guide](https://help.oathwallet.org/articles/dapp-disconnect) describes the process.

Disconnecting ends that communication session. It does not erase information the application has already received, cancel a transaction already submitted to a blockchain, or revoke an on-chain token allowance.

For spending access, separately inspect **Permissions → Token access** or **Collectible access**, as appropriate. Revoking on-chain access is a blockchain action and may require a fee. Signed permissions can have their own expiration or invalidation rules; do not assume one disconnect button reverses every earlier authorization. Uniswap also explains [how to check wallet approvals](https://support.uniswap.org/hc/en-us/articles/17523327223437-Checking-your-wallet-s-approvals).

## Common WalletConnect problems and what to check

### The QR code has expired or the proposal will not open

Close the old connection attempt and generate a fresh proposal from the application. Open the newest QR or app link and keep the original browser tab available. A connection QR is not a permanent receiving address.

### Oath opens, but the website still appears disconnected

Check whether you approved the connection or only opened the wallet. Return to the original browser tab and confirm the selected account. If the session is stale, disconnect it and reconnect from the trusted site. Updating the application and wallet can resolve compatibility problems; [Uniswap's troubleshooting guide](https://support.uniswap.org/hc/en-us/articles/18674038953613-Approval-transaction-troubleshooting) includes stale connections among the checks.

### The network or action is unsupported

Support must exist in both the wallet and application for the requested network and method. Choosing an unrelated network does not make an unsupported request valid. Check Oath's current help information and the application's supported flow.

### The wallet has tokens but cannot pay the fee

Check the native fee asset on the exact network. For the conventional Ethereum example in this guide, that is ETH on Ethereum. A balance on another chain does not automatically cover it. Avoid spending the entire native balance if a later operation will need gas.

### A request appears unexpectedly or asks for too much access

Reject it. Check the original tab, domain, selected account and intended action before starting again. Do not approve a surprising signature simply to make an error disappear. Be especially careful when a website describes a request as verification while the wallet shows a token permission.

### A transaction is pending, but the website asks you to retry

Inspect the existing transaction first. A dropped browser connection does not necessarily mean the transaction failed. Blindly repeating approvals or swaps can create additional transactions and costs. Use the transaction hash and correct network to establish what happened.

## WalletConnect frequently asked questions

### Is WalletConnect the same as Oath Wallet?

No. Oath is the wallet in this example. WalletConnect is the connection protocol and network used to communicate with a compatible application.

### Does connecting let Uniswap spend all my tokens?

A session connection is distinct from a token allowance or signed spending authorization. Review later requests carefully, and remember that permissions granted previously can still exist. Connecting is not a substitute for inspecting your existing approvals.

### Does WalletConnect require my recovery phrase?

No. Connecting an existing Oath wallet to a website does not require entering its recovery phrase or private key on that website. A page asking for recovery words to synchronize, validate or repair WalletConnect is not part of this flow.

### Does connecting cost gas?

The connection proposal itself is not an Ethereum transaction. On-chain actions such as approvals, swaps and revocations normally have network costs. An off-chain signature can have no immediate gas charge while still granting a consequential permission.

### Can I connect on the same iPhone?

Yes, when the application offers a compatible Oath app link through its connection chooser. Open Oath, review the proposal, then return to the browser. A QR displayed on a separate screen is the other common path.

### Is WalletConnect required for every swap in Oath?

No. This guide covers connecting to an external application such as Uniswap. Oath's built-in Swap flow is a separate experience. Use the instructions for the flow you actually opened.

### Does a matching website status guarantee safety?

No. Domain verification helps establish context. It does not replace checking the action, contract, amount and permission, and it cannot guarantee the outcome of a transaction.

### Does disconnecting revoke token approvals?

No. End the session when you are finished, and review spending permissions separately. On-chain allowances and signed authorizations have different lifecycles.

## Keep each decision visible

WalletConnect makes it possible to use a browser application while reviewing its requests in Oath. The useful habit is to pause at each boundary: identify the website, choose the account and network, understand the requested permission, and verify the outcome of any transaction.

For a shorter in-app reference, keep [Connect a dApp with WalletConnect](https://help.oathwallet.org/articles/connect-dapp), [Review a dApp signature](https://help.oathwallet.org/articles/dapp-signatures) and [Disconnect a dApp](https://help.oathwallet.org/articles/dapp-disconnect) nearby. The connection gives you a way to respond. The review is where you decide what to authorize.
