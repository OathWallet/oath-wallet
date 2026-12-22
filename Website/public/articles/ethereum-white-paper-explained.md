# Ethereum White Paper Explained: Smart Contracts, Gas and ETH

Understand Ethereum’s white paper, smart contracts, accounts, the EVM and gas, plus what changed with proof of stake, rollups and modern wallets.

The **Ethereum white paper** is Vitalik Buterin’s proposal for a blockchain that can run programmable applications. Its central idea is to give developers a shared environment for defining rules, holding state and transferring value through **smart contracts**. The document is titled **A Next-Generation Smart Contract and Decentralized Application Platform**.

The dates describe different milestones. Vitalik circulated the proposal in **November 2013**; Ethereum.org presents the preserved white paper as the **2014** publication. Ethereum’s main network launched on **July 30, 2015**. The project’s [history of Ethereum](https://ethereum.org/ethereum-history-founder-and-ownership/) documents the early proposal and launch.

You can [read the Ethereum white paper free on Ethereum.org](https://ethereum.org/whitepaper/), which also links to the original PDF. Its ideas remain useful, but its mining, fee and other technical details should be read in their historical context. Ethereum.org explicitly notes that the original paper no longer describes the whole network as it operates today.

This guide explains the design in plain language, connects it to current Ethereum documentation, and shows why accounts, gas, contract permissions and network selection matter when using Oath Wallet.

## What was Ethereum trying to make possible?

The proposal extended the blockchain idea from agreeing on payments to agreeing on the results of programmable rules. Instead of creating a separate blockchain for every new application, developers could deploy contracts into a common execution environment.

The paper explored financial applications, token systems, identity and reputation, decentralized organizations, and other uses. Those examples describe a design space, not a guarantee that every proposed application is practical, secure or fully decentralized. See the original [Ethereum white paper](https://ethereum.org/whitepaper/).

An application might need to remember who owns an asset, which participants have voted, or whether a withdrawal condition has been met. These are changes to **state**: the information the system maintains between actions. The interesting question becomes: given the existing state and a valid instruction, what changes are allowed?

That framing also helps explain the relationship with Bitcoin. Bitcoin has its own programmable spending conditions; Ethereum’s proposal emphasized a general environment for stateful applications. For the earlier payment-consensus problem, read our [Bitcoin white paper guide](https://articles.oathwallet.org/bitcoin-white-paper-explained).

## Ethereum as a state machine

Think of **state** as the network’s current record of accounts, balances and contract data. A transaction asks to change that record. The protocol’s rules determine whether the request is valid and what result its execution produces.

The **Ethereum Virtual Machine**, or **EVM**, defines the execution environment for contract code. Implementations following the same rules should produce the same result from the same starting state, transaction and execution context. This consistency allows nodes to check proposed changes independently.

The EVM uses temporary working data, including a stack and memory, while a contract’s storage can persist between calls. A calculation disappearing from temporary memory is different from an accepted update to persistent contract storage. Ethereum’s [EVM documentation](https://ethereum.org/developers/docs/evm/) explains these boundaries.

For example, a contract could record whether a particular claim has already been redeemed. A later request can consult that stored fact and reject a second redemption. The record is part of the application’s rules, not just a label displayed by its website.

## Wallet, EVM and consensus: three different roles

![Three roles in Ethereum: a wallet authorizes a request, the EVM executes contract logic within gas limits, and consensus determines the accepted valid history. Signing, execution and finality are separate.](https://articles.oathwallet.org/assets/articles/editorials/ethereum-white-paper-explained/ethereum-execution-roles.png)

This illustration separates responsibilities; it is not a strict sequence of three servers. Execution and validation are performed by network software, and a wallet can also simulate a request before submitting it.

The **wallet** presents an action and handles its authorization. The **EVM** determines the result of executing the relevant code. The **consensus system** determines the accepted chain of valid blocks. Seeing a wallet approve a request does not, by itself, establish that the request succeeded, was finalized or was a good decision.

Ethereum’s [transaction documentation](https://ethereum.org/developers/docs/transactions/) describes signed instructions, their contents and their role in updating state. A transaction can include a destination, an ETH value, input data, a nonce and fee-related limits. A contract interaction may have zero ETH in its value field while still changing token balances or permissions.

That last point is important when reviewing a wallet prompt: **“0 ETH sent” does not necessarily mean “no assets or authority affected.”**

## Accounts: who controls an action?

Ethereum distinguishes **externally owned accounts**, often abbreviated **EOAs**, from **contract accounts**.

An EOA is controlled through private-key authorization. A contract account’s behavior follows its code, which may itself require particular owners, signatures or other conditions. A contract does not have a hidden private key that a support agent can reveal.

Account state includes an ETH balance, a nonce and commitments associated with code and storage. For ordinary EOA transactions, the nonce is a sequential counter: it helps distinguish transactions and prevents the same signed instruction from being executed repeatedly with the same nonce. The [account documentation](https://ethereum.org/developers/docs/accounts/) explains the fields and their differing meanings for account types.

Modern account behavior also needs a qualification. **EIP-7702** allows an EOA to authorize delegation to contract code. The old shorthand that every key-controlled account must always have no code is therefore incomplete. The [EIP-7702 specification](https://eips.ethereum.org/EIPS/eip-7702) defines the authorization and delegation mechanism. This is a later protocol development, not a feature to assume every wallet implements identically.

## What is a smart contract?

A **smart contract** is a program and its associated state on the blockchain. Calling a function can check conditions, update stored values, transfer assets or invoke another contract. The term describes executable rules; it does not establish that the code is intelligent, fair or legally sufficient for a particular agreement.

Contracts execute when an applicable transaction or call invokes them. They do not continuously watch the world and wake themselves up because a date arrived. A time condition can restrict when an action is allowed, but someone or some service still needs to trigger the action.

Developers commonly write contracts in languages such as Solidity or Vyper and compile them into code the EVM can execute. Deploying a contract also consumes network resources. Ethereum’s [introduction to smart contracts](https://ethereum.org/developers/docs/smart-contracts/) explains deployment and interactions.

### A simple example: a delayed withdrawal

Imagine an illustrative contract that holds funds for a beneficiary and stores a release time. A withdrawal request asks it to check three things: whether the requester is authorized, whether the required time has passed, and whether funds remain available.

If its checks permit the action, its logic can release the funds and update the record. If the request arrives too early, the contract can reject it. Reaching the release time alone does not broadcast a withdrawal transaction.

This is an explanation of the model, not deployable contract code or a recommendation to deposit funds. A real implementation needs careful handling of authorization, repeated withdrawals, external calls and failure conditions. The example shows why persistent state and conditional execution are useful together.

## Gas: why general programming needs limits

**Gas** measures the resources needed to execute operations. It is not a separate coin to buy. On Ethereum mainnet, fees are denominated in ETH; **gwei** is a smaller denomination, equal to one billionth of an ETH.

Execution needs a bound because a program can loop or demand expensive computation and storage. A transaction’s **gas limit** caps its permitted gas consumption. Different operations have different costs; storing persistent data is not equivalent to a simple arithmetic instruction.

The consumed gas and the effective price per gas determine the execution fee. An included transaction that reverts can still pay for work already performed. A wallet simulation that stops before broadcast is different from an on-chain execution failure. The [gas documentation](https://ethereum.org/developers/docs/gas/) explains the resource accounting.

**Turing-complete** describes a programming model capable of expressing general computation, given sufficient resources. Ethereum still imposes gas and other protocol limits. Expressive programming does not provide unlimited computation in one transaction.

### How modern fees differ from the early description

Modern Ethereum’s fee market includes a **base fee**, determined by the protocol, and a **priority fee**. The base-fee portion is burned; the priority-fee portion goes to the block proposer. Users can set limits on the price they will pay. A maximum price is not necessarily the effective price ultimately charged. [EIP-1559](https://eips.ethereum.org/EIPS/eip-1559) defines this fee mechanism.

For an illustrative mainnet execution, suppose a transaction consumes **50,000 gas** at an effective price of **12 gwei per gas**. The execution fee is **600,000 gwei**, or **0.0006 ETH**. These are made-up inputs for arithmetic, not a current quote, a recommended limit or a universal fee for contract interactions.

Layer 2 transactions can include other cost components, so do not apply this simplified example to every network’s total. Read [Where crypto network fees actually go](https://articles.oathwallet.org/where-crypto-network-fees-actually-go) for the broader distinctions.

## Ether, tokens and approvals are different things

**Ethereum** is the network and protocol; **ether**, usually written **ETH**, is its native asset. A token issued through a contract is a separate asset with rules defined by that contract. A token’s name or ticker does not establish its identity or safety.

The **ERC-20** standard gives fungible-token contracts a common interface for balances, transfers and allowances. An allowance can authorize a designated spender to move tokens within the approved amount. It is different from sending ETH and different from merely connecting a website to a wallet. The [ERC-20 specification](https://eips.ethereum.org/EIPS/eip-20) defines these operations.

For example, an approval can create authority that remains after you close the dApp. The spender, token contract, amount and network are therefore part of the decision. A successful approval transaction proves that the permission change was accepted; it does not certify the spender’s intentions.

Standard interfaces help wallets and applications work together. They do not guarantee that a token is backed by reserves, redeemable, free of administrator controls or valuable.

## Why contracts can work together

**Composability** means that one application can use existing components rather than recreate every function. A contract can call another contract, allowing an application to combine token operations, exchange logic or other supported functions within a larger workflow.

This is one reason a single user action can involve several contracts. The visible website is not necessarily the only component with a role in the transaction. Ethereum’s [composability guide](https://ethereum.org/developers/docs/smart-contracts/composability/) explains how developers build on existing contract interfaces.

The convenience also creates dependencies. If an application relies on another contract’s behavior, permissions or data, those dependencies become relevant to its own behavior. A familiar front end does not make every component behind it equally trustworthy.

## What a decentralized application includes

A **decentralized application**, or **dApp**, typically combines blockchain-based contract logic with a user interface. That interface helps prepare requests, display information and connect to a wallet. It may also use hosting, indexing, RPC or other services outside the blockchain.

Ethereum’s [dApp introduction](https://ethereum.org/developers/docs/dapps/) describes the relationship between contracts and front ends. It is useful to ask which parts of a specific product are decentralized and which remain operated by a provider.

The distinction matters during an outage or an attack. A website can display misleading information even when a contract continues to exist on-chain. Conversely, a website loading correctly does not establish that its underlying contracts are safe. Review the actual network, destination and requested action, not only the site’s branding.

## Oracles: how outside information reaches a contract

A contract cannot independently browse a website and decide the current market price or whether a real-world event occurred. Nodes need an agreed input when executing the same transaction; separate live web requests could produce inconsistent answers.

An **oracle** supplies external information in a form contracts can use. The data may come from one source or multiple sources, with different update rules, verification methods and trust assumptions. Ethereum’s [oracle documentation](https://ethereum.org/developers/docs/oracles/) explains this boundary.

For an illustrative delivery agreement, code could release funds when an accepted data source reports delivery. The blockchain can enforce the programmed response to that report. It does not, by itself, prove that the package reached the right person.

That is why “the contract executed correctly” and “the external information was correct” are separate claims. Automation preserves the importance of the inputs and rules chosen by the application.

## What changed after the original white paper?

### Proof of stake replaced mining

Ethereum launched with proof of work. **The Merge, completed on September 15, 2022, replaced it with proof of stake.** Reading the original mining discussion as instructions for Ethereum mainnet today would be incorrect. The [Merge documentation](https://ethereum.org/roadmap/merge/) explains the change and the continuity of existing accounts and history.

Today, validators stake ETH and participate in proposing and attesting to blocks. Network software checks transactions and the resulting state. Inclusion in a block and protocol finality are separate concepts; neither should be confused with the moment you approve a wallet request. Ethereum’s [proof-of-stake guide](https://ethereum.org/developers/docs/consensus-mechanisms/pos/) explains the consensus process.

You do not need to run a validator to use an Ethereum wallet. The move to proof of stake also did not require ordinary holders to exchange their ETH for a replacement “ETH2” coin.

### Rollups expanded the scaling approach

Rollups process transactions outside Ethereum’s base-layer execution and use Ethereum for parts of their security and settlement. Optimistic rollups, for example, batch transactions, publish data to mainnet and use a challenge process for disputed execution results. The [optimistic-rollup documentation](https://ethereum.org/developers/docs/scaling/optimistic-rollups/) explains that model and how it differs from validity-proof rollups.

A quick response from a rollup’s sequencer is not the same event as Ethereum finality or completion of a withdrawal to another network. Different systems have different confirmation, proof and exit rules. The [layer 2 overview](https://ethereum.org/layer-2/) is a starting point for understanding the ecosystem.

For a wallet user, the practical consequence is simple: **the exact network matters**. A balance on one network is not automatically spendable on another just because the receiving address looks the same.

### Fees, issuance and account behavior evolved

The current base-fee mechanism, staking-related issuance and account-delegation rules are later developments. Historical fee examples and monetary-policy projections in an early design document should not be treated as live network parameters.

ETH supply is affected by issuance and fee burning. Burning does not guarantee that total supply falls in every period. EIP-1559’s [discussion of supply](https://eips.ethereum.org/EIPS/eip-1559#eth-burn-precludes-fixed-supply) explains why future supply is not a fixed quantity implied by the burn mechanism.

## What the white paper does not guarantee

**Correct execution is not the same as correct application design.** A contract can faithfully execute a bug, a harmful permission or an economic rule that produces an unwanted outcome. Ethereum’s [smart-contract security guide](https://ethereum.org/developers/docs/smart-contracts/security/) explains why access controls, testing and careful design matter.

**A deployed application is not necessarily frozen forever in every respect.** Some systems use proxies or other patterns that let an authorized party change the logic users reach. The underlying code and the application’s upgrade arrangement are different questions. The [contract-upgrade documentation](https://ethereum.org/developers/docs/smart-contracts/upgrading/) explains these patterns. Ask who can upgrade the system, change permissions or pause an action.

**Public execution does not make personal information private.** Treat on-chain inputs and activity as public unless a specific, understood privacy mechanism changes that assumption. Do not put recovery words, private keys or confidential personal records into a contract call because an interface describes it as “verification.”

The white paper supplies a design argument. It does not audit a particular token, promise an application’s availability, predict ETH’s price or replace a wallet recovery plan.

## Applying these ideas in Oath Wallet

Oath’s [security model](https://oathwallet.org/security) explains its boundary: wallet credentials and signing operations are handled locally, while network services provide information and broadcast signed transactions. A wallet helps you interact with Ethereum; using it does not mean your phone independently validates the entire blockchain.

### Match the asset and network before receiving

In Oath, choose the intended wallet, tap **Receive** on Home and select the asset, or open Receive from that asset’s screen. Read the network guidance and the full public address before sharing it. Follow the [receiving guide](https://help.oathwallet.org/articles/receive-crypto).

If an exchange offers Ethereum, Base or another network for a withdrawal, select the network that matches the intended destination and asset deployment. Address appearance alone cannot make that decision for you. Receiving a token also does not automatically provide the network’s required fee asset for a later transaction.

### Separate connecting from authorizing

When using WalletConnect, open the dApp from a trusted address, review the website identity and approve only the intended wallet and networks. A connection permits the dApp to request actions; review each later signature or transaction separately. Oath’s [WalletConnect connection guide](https://help.oathwallet.org/articles/connect-dapp) explains the flow.

For a walkthrough with real Oath app screenshots, see [What is WalletConnect?](https://articles.oathwallet.org/what-is-walletconnect-oath-wallet-uniswap). A familiar protocol name does not remove the need to inspect the particular request.

### Review permissions after using an application

Open **Settings → Permissions**, confirm the selected wallet and inspect the relevant token or account permissions. Check the network, approved address and access scope. Revoking a supported on-chain permission requires a separate transaction and its network fee. The [permissions guide](https://help.oathwallet.org/articles/permissions) also explains scan-coverage limits.

Disconnecting a WalletConnect session does not automatically revoke existing allowances, and some previously signed permissions may remain usable. Read [Disconnect a dApp safely](https://help.oathwallet.org/articles/dapp-disconnect) before treating a disconnected website as a fully cleared permission history.

## Frequently asked questions

### Who wrote the Ethereum white paper?

Vitalik Buterin authored the proposal. Ethereum’s development and launch involved multiple co-founders and contributors; the author of a foundational document should not be confused with a sole owner of the network. The [project history](https://ethereum.org/ethereum-history-founder-and-ownership/) describes these roles.

### Is the Ethereum white paper still accurate?

It remains useful for understanding the original motivation and design. Use current documentation for fees, consensus, account behavior and other operational details. Ethereum.org preserves the paper as a historical reference and explicitly distinguishes it from Ethereum today.

### What is the difference between the white paper and Yellow Paper?

The white paper introduces the concept and its rationale. The **Yellow Paper**, originally by Gavin Wood, gives a more formal protocol description. Its [repository](https://github.com/ethereum/yellowpaper) currently warns that it is outdated, reflecting the specification through Shanghai and omitting Cancun changes. A more technical document is not automatically an up-to-date specification.

### Do I need to read the white paper to use Oath?

No. You can begin with the practical distinctions: account versus wallet, ETH versus a token, gas limit versus fee, connection versus permission, and inclusion versus finality. The white paper helps explain why those distinctions exist. Our [self-custody guide](https://articles.oathwallet.org/what-is-a-self-custody-wallet) covers the separate responsibility of protecting signing authority and recovery.

### Does using a smart contract remove all trust?

It can make particular rules verifiable and enforceable on-chain. You still need to understand the code, permissions, upgrade powers, external data and services involved in the application. The useful question is which dependencies the design removes and which it retains.
