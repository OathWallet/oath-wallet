# What Is the EVM? Ethereum Virtual Machine Explained

Learn how the Ethereum Virtual Machine runs smart contracts, uses gas and updates blockchain state—and what EVM compatibility means for your wallet.

**EVM stands for Ethereum Virtual Machine: the execution environment that runs smart contract instructions on Ethereum.** It gives participating execution nodes shared rules for calculating what a contract call does. Starting with the same state, transaction inputs, block context and protocol rules, they should calculate the same result. That property is called determinism. [Ethereum’s EVM documentation](https://ethereum.org/developers/docs/evm/)

For someone using a wallet, the practical questions are more familiar: Why does sending a token require a network fee? Why can a request show zero ETH while still moving tokens? Why does the same address appear on several networks? Understanding the EVM connects these questions without requiring you to become a smart contract developer.

This guide explains execution, contracts, gas, compatibility and the decisions to check when using supported EVM networks in Oath Wallet.

## What does the EVM actually do?

Think of the EVM as a precisely specified rulebook implemented in software, rather than a single computer somewhere on the internet. It processes contract instructions and computes changes to blockchain state: the account balances, contract data and other records that describe the network at a particular point.

The word “virtual” means the execution environment is defined independently of a particular physical processor. Different implementations must agree on the prescribed behavior. The important output is a reproducible result, not a rendered webpage or an application window. [Ethereum’s execution model](https://ethereum.org/developers/docs/evm/)

**Ethereum is the broader network; ETH is its native asset; the EVM is its contract execution environment.** These terms describe different things. There is no separate EVM coin you need to buy to activate a wallet.

## Execution, consensus and your wallet have different jobs

Your wallet helps you inspect and authorize a request. An execution client processes transactions and checks their effects. Ethereum’s proof-of-stake consensus coordinates the accepted chain and finality; validating nodes check proposed execution results. Running contract instructions does not, by itself, decide which competing block becomes part of the accepted history. [Ethereum’s proof-of-stake documentation](https://ethereum.org/developers/docs/consensus-mechanisms/pos/)

This distinction matters when a wallet says a transaction was submitted. Submission means a request was broadcast, not that its contract call succeeded or its block is finalized. A transaction can remain pending, be included with a failed execution, or be included successfully while still awaiting the confirmation policy relevant to its recipient.

Oath keeps wallet keys and signing local, while network providers supply information such as balances, history, fee estimates and transaction broadcasting. Using Oath is not the same as independently running a full Ethereum node. [Oath’s security model](https://oathwallet.org/security)

## How smart contract code reaches the EVM

A smart contract combines program logic with state at an address. Developers commonly write that logic in languages such as Solidity or Vyper. The contract does not run continuously simply because it has been deployed: execution is triggered by a transaction or a call made while processing one. [Introduction to smart contracts](https://ethereum.org/developers/docs/smart-contracts/)

The EVM executes **bytecode**, not the developer’s source text. A compiler translates source code into instructions the execution environment understands. Compiler output also commonly includes an **ABI**, or Application Binary Interface, which applications use to describe and call the contract’s functions. [Compiling smart contracts](https://ethereum.org/developers/docs/smart-contracts/compiling/)

For a conventional ABI-encoded function call, the input data begins with a four-byte function selector followed by encoded arguments. Those bytes might identify a transfer function, its recipient and its amount. A wallet or explorer uses a suitable interface description to make this information readable; a friendly function label alone is not proof that the target contract implements safe behavior. [Solidity’s ABI specification](https://docs.soliditylang.org/en/latest/abi-spec.html)

For example, “send 12 tokens” is a human description. The actual request identifies a particular contract on a particular chain and supplies encoded instructions. Choosing a different contract address can mean interacting with a completely different asset, even if both interfaces display the same token name.

## From a signed request to a state change

A typical contract interaction involves a destination, input data, any native ETH value, the account’s transaction nonce and gas-related limits. The nonce helps order transactions from an account. A signature authorizes the transaction; broadcasting places it into the network’s transaction-processing path. Contract creation is a separate case in which the transaction deploys code instead of calling an existing destination. [Ethereum transactions](https://ethereum.org/developers/docs/transactions/)

The instructions the EVM processes are called **opcodes**. Some perform arithmetic or comparisons; others read data, write state, call another contract, return a result or revert execution. A small user action can therefore expand into many low-level operations. [EVM opcode reference](https://ethereum.org/developers/docs/evm/opcodes/)

![A simplified EVM interaction: a wallet authorizes a contract request, execution processes bytecode within gas limits, and successful execution updates state. Transaction inclusion and finality are separate checks.](https://articles.oathwallet.org/assets/articles/editorials/ethereum-virtual-machine-evm-explained/evm-execution-flow.png)

The diagram is an explanatory illustration, not an app screenshot. It separates the request, execution and outcome; real transactions can involve several contracts and additional validation rules.

## State, storage, memory and the stack

These words describe different kinds of data:

- **State** is the network’s account and contract information at a particular point. Account records include a native balance, a nonce and references to code and storage. [Ethereum accounts](https://ethereum.org/developers/docs/accounts/)
- **Storage** holds a contract’s persistent data across calls and transactions, such as balances maintained by a token contract.
- **Memory** is temporary working space for a call.
- **The stack** holds short-lived working values used by instructions. EVM stack values are 256 bits wide, with a maximum depth of 1,024 items. [Solidity’s execution and data model](https://docs.soliditylang.org/en/latest/introduction-to-smart-contracts.html)

There is also **transient storage**, which can support coordination between calls during one transaction but is discarded at the transaction’s end. It should not be confused with either persistent contract storage or a call’s memory. [EIP-1153](https://eips.ethereum.org/EIPS/eip-1153)

For a wallet user, the useful distinction is between a temporary calculation and a committed change. A quoted balance or simulated result can be calculated without changing the chain. A successful included transaction can update the records that future transactions read.

## Why the EVM uses gas

Gas measures execution work. Different operations consume different amounts, and a transaction has a gas limit. This bounds the resources it can consume; a program cannot make the network execute an endless loop without running into a limit. [Ethereum gas documentation](https://ethereum.org/developers/docs/gas/)

Keep three quantities separate:

- **Gas limit:** the maximum execution budget supplied for the transaction.
- **Gas used:** the work actually charged under the applicable rules.
- **Gas price:** the amount paid per unit of gas.

On Ethereum, the native fee asset is ETH. Gwei is a denomination of ETH, not a separate token. A larger gas limit does not automatically mean the entire limit will be spent.

For ordinary Ethereum execution fees, the effective price combines the protocol’s base fee with a priority fee, subject to the transaction’s fee cap. The base fee is burned. A maximum fee setting is a cap, not necessarily the price ultimately charged. [EIP-1559](https://eips.ethereum.org/EIPS/eip-1559)

As an **illustrative calculation**, if a transaction uses 48,000 gas at an effective price of 3 gwei, its execution fee is 144,000 gwei, or **0.000144 ETH**. These invented values explain the arithmetic; they are not a current quote. Other EVM networks and rollups can have different fee components, so use the total estimate for the actual network and request. For more context, read [where network fees go](https://articles.oathwallet.org/where-crypto-network-fees-actually-go).

## What happens when execution fails?

A contract can reject an action with a revert, or execution can fail because its available gas runs out. A reverted call rolls back its state changes, but computation already performed still matters for fees. A failed transaction included on-chain can therefore cost gas even though the intended token transfer did not happen. [Gas and transaction failures](https://ethereum.org/developers/docs/gas/)

A failure inside a nested call does not always imply the entire outer transaction fails: calling code can handle some failures. Read the overall transaction receipt and relevant application result instead of assuming every internal error represents a fully failed transaction. [Solidity message calls](https://docs.soliditylang.org/en/latest/introduction-to-smart-contracts.html)

By contrast, a failed simulation or gas estimate that never becomes an included transaction does not itself charge an on-chain transaction fee. The useful first question is **“Was a transaction actually included?”**, followed by its status and the network on which it ran. [JSON-RPC call and estimation methods](https://ethereum.org/developers/docs/apis/json-rpc/)

## A token transfer explained with a concrete example

Imagine a fictional, simple ERC-20 token called EXAMPLE. Mina holds 40 EXAMPLE and wants to send 12 to Sami. Assume this demonstration token has no transfer tax, rebasing mechanism or special restrictions.

Mina’s wallet constructs a call to the **token contract**, asking it to transfer 12 units as displayed by that token’s decimals. The contract checks its rules and updates its records: Mina has 28, and Sami’s balance increases by 12. A standard ERC-20 transfer also emits a Transfer event. This is an illustration of contract-managed balances, not a real transaction. [ERC-20 specification](https://eips.ethereum.org/EIPS/eip-20)

The transaction’s native ETH **value can be zero** while its input data instructs the contract to move tokens. Mina still needs the applicable network fee unless a separately supported sponsorship arrangement covers it. Reading “0 ETH” on its own is therefore insufficient: inspect the contract, network, token amount and requested operation.

The wallet’s token row is a view of those records. It does not contain the tokens inside a local file. Changing phones, switching interfaces or hiding the row does not rewrite the contract’s balances. Our [crypto wallet guide](https://articles.oathwallet.org/what-is-a-crypto-wallet) explains that distinction in more detail.

## Reading data is different from changing it

Applications can use **eth_call** to execute a call against a selected block’s state without publishing a transaction or retaining state changes. A common use is asking a token contract for an account’s balance. The request can still consume a node provider’s computing resources; it simply does not charge the user an on-chain transaction fee. [Ethereum JSON-RPC API](https://ethereum.org/developers/docs/apis/json-rpc/)

A simulation is useful evidence about a proposed action under the state and assumptions used. It is not a promise about later inclusion: balances, prices, permissions and transaction ordering may change before execution. A successful preview also cannot establish whether a website or investment is trustworthy.

Contracts can emit **events**, which applications and indexers use to track activity. Events have a defined encoding, but an event label is still data produced by a contract. Confirm the emitting address and network instead of treating a familiar event name as independent authentication. [ABI event encoding](https://docs.soliditylang.org/en/latest/abi-spec.html)

## How contracts work together—and how they can change

One contract can call another, allowing an application to combine token transfers, exchange logic and other components. This is called **composability**. A single wallet confirmation may consequently initiate several linked operations. Inspect the intended overall outcome and permissions, not merely the first contract’s display name. [Smart contract composability](https://ethereum.org/developers/docs/smart-contracts/composability/)

Deployment also does not guarantee an application’s behavior is permanently fixed. An upgradeable application can use a proxy that delegates execution to another implementation contract while retaining its state. An authorized upgrade can change which implementation is used. Understanding who can upgrade an application is therefore part of understanding its trust model. [Smart contract upgrade patterns](https://ethereum.org/developers/docs/smart-contracts/upgrading/)

Modern account behavior needs similar care. **EIP-7702 allows an externally owned account to delegate execution to contract code through an authorization.** The older shortcut “an account controlled by a private key can never have code” is no longer reliable. Such authorizations can affect account control, so they deserve careful review. This protocol capability does not imply every wallet supports every delegation workflow. [EIP-7702](https://eips.ethereum.org/EIPS/eip-7702)

## What does EVM-compatible mean?

An **EVM-compatible** network supports Ethereum-style contract execution sufficiently for relevant contracts and tooling to work there. This makes it easier to reuse development tools and application designs. **EVM equivalence** usually describes a closer match to Ethereum’s execution behavior, but neither label alone tells you every detail of a chain. Check its documented compatibility and supported protocol version. [EVM compatibility in rollups](https://ethereum.org/developers/docs/scaling/optimistic-rollups/)

Compatibility does not make two deployments one application instance. A contract on one chain has that chain’s state and dependencies. Deploying similar code elsewhere does not copy its balances, liquidity or permissions automatically.

Nor does the label mean every EVM chain is an Ethereum layer 2. A sidechain can run compatible contracts while using its own consensus and security assumptions. [Ethereum’s sidechain documentation](https://ethereum.org/developers/docs/scaling/sidechains/)

An Ethereum rollup instead executes transactions outside the base layer while using Ethereum for specified settlement and data-availability functions. Optimistic and validity-proof designs verify results differently, and real systems also have upgrade, sequencing and withdrawal assumptions to examine. **Execution compatibility and settlement security answer different questions.** [Ethereum layer 2 guide](https://ethereum.org/layer-2/learn/)

## Why the same address does not mean the same network

An address is only part of the destination. The same-looking address can appear on several EVM networks while balances, contracts and permissions remain separate. Copying an address does not select the sending network or bridge assets between chains. [Oath’s receiving guide](https://help.oathwallet.org/articles/receive-crypto)

Chain IDs help distinguish networks in replay-protected transaction signatures. They do not merge account state or make a transfer arrive on whichever chain the recipient happens to be viewing. [EIP-155](https://eips.ethereum.org/EIPS/eip-155)

Before a transfer, agree on **the asset, network and receiving address**. For tokens, verify the intended token contract too. A familiar ticker or logo cannot establish that an asset on another chain is the same issuer’s token. Oath’s guide to [checking custom tokens](https://articles.oathwallet.org/add-custom-token-without-trusting-name-symbol) explains how names and symbols can mislead.

## Using supported EVM networks in Oath Wallet

### Receive on the intended network

Choose the correct active wallet, then open **Home → Receive** and select the asset, or open **Receive** from its asset screen. Read the network guidance and full address before sharing the public address or QR. The QR identifies an address; the sender must still select the right network. Receiving does not require sharing recovery words or signing a transaction. [Receive crypto in Oath](https://help.oathwallet.org/articles/receive-crypto)

### Review a dApp connection and each later request

Open the intended dApp from a trusted address and choose **Connect wallet → WalletConnect**. Use Oath’s Home scanner for a QR on another screen, or the offered Oath link on the same device. Check the website identity, selected wallet, requested networks and methods before accepting.

A connection shares approved public accounts and enables requests; it does not authorize every subsequent action. Review later signatures and transactions individually. Support depends on the network and method actually implemented, so a portfolio asset being visible does not guarantee every dApp operation is supported. [Connect a dApp in Oath](https://help.oathwallet.org/articles/connect-dapp)

### Separate a connection from spending permission

An ERC-20 allowance can let a specified spender move tokens through the contract’s transferFrom mechanism, within the applicable allowance and contract rules. Approving a spender and sending a token directly are different actions. [ERC-20 approvals](https://eips.ethereum.org/EIPS/eip-20)

In Oath, open **Settings → Permissions**, verify the selected wallet, then inspect **Token access**, **Collectible access** or **Account control**. Read the network, full contract address and scope. Supported revocations are transactions with network fees; check their results and the scan’s coverage afterward. Unknown signatures and custom privileges cannot all be discovered, so an empty list does not prove that no access exists. [Review permissions in Oath](https://help.oathwallet.org/articles/permissions)

Disconnecting a WalletConnect session is separate from revoking on-chain allowances. A previously signed permit may also remain usable until it expires or is appropriately invalidated. Manage both the connection and the permissions you granted. [Disconnect a dApp safely](https://help.oathwallet.org/articles/dapp-disconnect)

## What the EVM cannot guarantee

Deterministic execution means agreement about what the code does. It does not mean the code is correct, fair or free of exploitable mistakes. Contract access controls, dependencies and economic assumptions still require scrutiny. An audit can provide useful evidence within its scope, but cannot promise that an application has no vulnerabilities. [Smart contract security](https://ethereum.org/developers/docs/smart-contracts/security/)

The EVM also cannot independently discover every real-world fact. Contracts that need outside information, such as market prices, rely on **oracles** to make that data available on-chain. Their source quality, update behavior and trust assumptions affect the application even when execution follows the rules perfectly. [Ethereum oracle documentation](https://ethereum.org/developers/docs/oracles/)

For users, the practical habit is to identify what a request authorizes and what still depends on someone else: the website, token issuer, administrator, oracle, bridge or network. A technically valid signature can authorize an unwanted outcome.

## Frequently asked questions

### Is the EVM the same as Ethereum?

No. The EVM is the execution environment. Ethereum also includes networking, consensus, accounts and other protocol rules. Other networks can implement compatible execution without becoming Ethereum mainnet.

### Is EVM a token, wallet or blockchain?

The term describes a virtual machine. It is not a requirement to buy a token called EVM, and it does not identify which wallet or network you are using. Always inspect the specific asset and chain.

### Does zero ETH value mean a transaction cannot move assets?

No. A contract call can move tokens or grant spending authority while transferring zero native ETH to the destination. The input data and contract behavior matter.

### Does EVM compatibility make every dApp safe to use?

No. Compatibility concerns execution and tooling. It does not certify contract security, issuer reliability, bridge safety or the suitability of a permission request.

### Where should I start if I am new to Ethereum?

Read our [Ethereum white paper guide](https://articles.oathwallet.org/ethereum-white-paper-explained) for the original design ideas, the [self-custody guide](https://articles.oathwallet.org/what-is-a-self-custody-wallet) for keys and recovery, and the [WalletConnect walkthrough](https://articles.oathwallet.org/what-is-walletconnect-oath-wallet-uniswap) for reviewing a real app connection. Together, they explain what the network executes and what you authorize.
