# What Is the Bitcoin White Paper? Satoshi’s Design Explained

Understand the Bitcoin white paper: double-spending, digital signatures, proof of work, confirmations and privacy, with practical lessons for wallet users.

The **Bitcoin white paper** is the nine-page document that introduced Bitcoin’s design: a way to make electronic payments without relying on a central operator to maintain the payment record. Written under the name **Satoshi Nakamoto**, it is titled **Bitcoin: A Peer-to-Peer Electronic Cash System**.

Satoshi announced the paper to a cryptography mailing list on **October 31, 2008**. The [original announcement](https://www.metzdowd.com/pipermail/cryptography/2008-October/014810.html) explains the ambition: a payment system whose operation would not depend on a trusted central party.

You can [read the original Bitcoin white paper as a free PDF](https://bitcoin.org/bitcoin.pdf). This guide explains its central problem, how the technical pieces fit together, which assumptions matter, and what those ideas mean when using a wallet such as Oath.

## What problem does the Bitcoin white paper solve?

Digital information is easy to copy. If a payment were simply a file saying “this is one bitcoin,” copying the file would not establish who could spend the value. A payment system needs a way to distinguish valid transfers from conflicting claims over the same funds.

Consider an illustrative example: Alice has one spendable output worth 100,000 satoshis and creates two transactions that both spend it, one paying Bob and another paying Carol. She might possess the correct signing key for both. The signatures can therefore be valid while the two payments cannot both be accepted in the same valid transaction history.

This is the **double-spending problem**. Bitcoin’s rules permit an output to be spent only once. Nodes independently check those rules, while proof of work helps them converge on a shared history when competing valid branches exist. The [Bitcoin developer guide to the blockchain](https://developer.bitcoin.org/devguide/block_chain.html) explains this relationship between transaction validation and agreement over the chain.

The distinction matters: authorization answers **“May this transaction spend these funds?”** Agreement over the ledger answers **“Which valid history are we following?”** A useful explanation of Bitcoin needs both.

## The payment process: authorize, validate, confirm

![Three parts of a Bitcoin payment: a wallet signs the transaction, nodes check the rules, and miners propose blocks that nodes validate. Confirmations accumulate as valid blocks extend the chain.](https://articles.oathwallet.org/assets/articles/editorials/bitcoin-white-paper-explained/bitcoin-payment-process.png)

This is a simplified explanation of roles, not a rigid three-server pipeline. A participant can perform more than one role, and validation happens repeatedly as transactions and blocks travel through the network.

A wallet prepares a payment and supplies the necessary authorization. Network participants relay transactions and blocks to peers. Miners assemble candidate blocks and perform proof of work. Full nodes check the blocks they receive before accepting them under their rules. The [peer-to-peer network guide](https://developer.bitcoin.org/devguide/p2p_network.html) describes how information propagates without one central transaction server.

That separation makes several everyday wallet states easier to understand. A transaction can be signed but not broadcast, broadcast but not included in a block, or included and then followed by additional blocks. An app showing “sent” is not, by itself, a statement about every later stage.

## Digital signatures: proving authority without revealing the key

A Bitcoin wallet manages signing material and helps you receive and spend funds. In a typical key-controlled payment, a digital signature lets other participants check that the transaction was authorized without learning the private key used to produce the signature.

The key is not sent to the recipient, a miner or a block explorer. The signed transaction contains information that the network can verify. This is why a public receiving address can be shared, while a private key or recovery phrase must remain protected.

The [wallet developer guide](https://developer.bitcoin.org/devguide/wallets.html) separates receiving information, signing and network communication. These functions can live in one app or be divided across components. A wallet interface is therefore not the same thing as the blockchain, and a displayed balance is not a bundle of coin files stored on your phone.

For a nontechnical introduction to that distinction, see [What is a crypto wallet?](https://articles.oathwallet.org/what-is-a-crypto-wallet).

## Hashes and timestamps: connecting the record

A cryptographic hash gives data a compact fingerprint. Bitcoin block headers refer to the previous block’s hash and contain a commitment to the block’s transactions through a Merkle root. Changing committed data changes the hashes that subsequent work depends on.

The connection between blocks establishes an ordered record with a cost to replacing its history. It does not establish a perfect global clock or prove the exact real-world moment when every payment was first seen. A block timestamp is a miner-supplied field subject to consensus constraints, not an independent timestamp for each transaction.

Bitcoin’s block header is **80 bytes**. Its fields include the previous block reference, Merkle root, time, encoded difficulty target and nonce. The [block-header reference](https://developer.bitcoin.org/reference/block_chain.html) documents these fields. Keep the size in perspective: a header is only a compact part of a block; it is not the entire transaction record or the full storage requirement of a node.

## Proof of work: making alternative histories expensive

Mining involves repeatedly hashing candidate block headers to find a result that meets the network’s target. A qualifying result is difficult to find but straightforward for other participants to check. Miners vary candidate data to keep searching; they are not solving a useful mathematical problem whose answer has value outside the protocol.

The target controls how difficult it is to produce qualifying work. Modern mining commonly uses specialized hardware. The white paper’s historical CPU terminology should not be read as a promise that each person, computer or installed wallet receives one equal vote.

Mining also does not grant permission to ignore transaction rules. Producing a low enough hash and constructing a valid block are both necessary. The [mining developer guide](https://developer.bitcoin.org/devguide/mining.html) explains candidate blocks, header construction and the mining process.

For a wallet user, this work happens on the network. Sending a normal Bitcoin payment does not require your phone to mine a block.

## What does “the longest chain” actually mean?

The useful modern interpretation is the **valid chain with the greatest accumulated proof of work**. Counting blocks alone can be misleading when difficulty differs. Counting connected nodes, app downloads or public opinions is not the chain-selection rule either.

Validation comes first. A chain containing a transaction that breaks the rules a full node enforces does not become acceptable to that node merely because a miner spent more energy on it. Among valid alternatives, accumulated work provides the comparison. See the [blockchain developer guide](https://developer.bitcoin.org/devguide/block_chain.html).

For the earlier Alice example, competing branches could temporarily include different conflicting payments. The payment’s position in the accepted history matters; having a valid signature alone cannot settle the conflict. This is why confirmation depth matters when assessing a payment.

## Confirmations: growing confidence, not a countdown guarantee

A transaction has **zero confirmations** before it is included in a block in the accepted chain. Inclusion gives it one confirmation. A subsequent block extending that chain gives it another, and the count grows as further blocks follow.

Bitcoin targets an average block interval of about ten minutes, but individual intervals vary. A payment may also wait before miners include it. “Six confirmations” therefore does not promise completion exactly one hour after you tap Send.

Waiting for more confirmations generally makes replacing a transaction’s history harder under the assumed network conditions. The appropriate waiting policy depends on the payment’s value, the receiver’s requirements and the risk being accepted. No fixed count removes every possible risk. The [payment-processing guide](https://developer.bitcoin.org/devguide/payment_processing.html) explains the distinction between unconfirmed payments and confirmation depth.

The white paper’s probability analysis models an attacker trying to catch up with an honest chain. Its results depend on assumptions about relative computing power and the race between the two branches. It is a mathematical model, not a live risk calculator or an unconditional guarantee for a particular payment.

## Miner rewards, transaction fees and the supply schedule

Bitcoin’s block reward combines the permitted **block subsidy** with transaction fees. These are different sources of value: the subsidy creates new bitcoin according to the issuance rules, while fees come from the transactions included in the block.

The white paper describes incentives and a transition toward fee support, but it does **not explicitly specify a 21 million coin cap**. The concrete issuance schedule belongs to the implementation and consensus rules.

Bitcoin Core’s [mainnet parameters](https://github.com/bitcoin/bitcoin/blob/0bc1e88dd332476e143eaee3c74911f4ce91f0a1/src/kernel/chainparams.cpp) set the subsidy-halving interval to **210,000 blocks** and the target block spacing to **600 seconds**. Its [subsidy calculation](https://github.com/bitcoin/bitcoin/blob/0bc1e88dd332476e143eaee3c74911f4ce91f0a1/src/validation.cpp) starts from 50 BTC and reduces the permitted subsidy over successive intervals. That schedule produces the limit commonly described as 21 million bitcoin.

Fees are not a guarantee of instant confirmation. For a practical explanation of the costs a wallet displays, read [Where crypto network fees actually go](https://articles.oathwallet.org/where-crypto-network-fees-actually-go).

## Inputs, outputs and change: what a Bitcoin payment moves

Bitcoin tracks **unspent transaction outputs**, usually shortened to **UTXOs**. A new transaction references earlier outputs as inputs and creates new outputs with their own spending conditions. A wallet’s available balance is derived from the outputs it can spend, rather than from a single account balance entry that is edited in place.

Here is an illustrative transaction, not a recommended fee:

- Input: **100,000 satoshis** from an earlier output.
- Payment output: **60,000 satoshis** to the recipient.
- Change output: **39,000 satoshis** back to a destination controlled by the sender.
- Fee: **1,000 satoshis**, the difference between input and output totals.

Change is the portion not paid to the recipient or used as the fee. Transactions can combine several inputs and create several outputs; there is no general two-output rule. The [transaction developer guide](https://developer.bitcoin.org/devguide/transactions.html) explains this model.

This also explains why inspecting a transaction in an explorer can show more than one destination even when you entered one recipient in the wallet.

## Merkle trees, lightweight verification and storage

A **Merkle tree** combines transaction hashes in a structure whose root commits to the transactions. A compact branch can demonstrate that a particular transaction belongs to that commitment without requiring every transaction in the block to be supplied with the proof.

That helps explain **simplified payment verification**, or **SPV**: a client can work with block headers and transaction-inclusion proofs while relying on additional assumptions about the network. An inclusion proof answers whether a transaction is committed to by a particular block. It does not independently establish that every transaction and every rule in the full history was valid.

A full node performs broader validation. A wallet that reads a service’s API is also not automatically an SPV client simply because it does not download the whole chain. The [operating-modes guide](https://developer.bitcoin.org/devguide/operating_modes.html) describes these different verification arrangements.

Storage is a separate question. A full node can validate history and then discard older raw block data it no longer needs to retain for normal operation. Bitcoin Core’s [pruning documentation](https://bitcoincore.org/en/releases/0.11.0/) describes this distinction. Pruning storage does not mean skipping validation, and modern block-file pruning should not be confused with reproducing the white paper’s proposed per-transaction storage scheme exactly.

## Privacy: public transactions, not automatic anonymity

Bitcoin’s payment record is public. Addresses do not inherently display a person’s legal name, but transactions, amounts and relationships can be analyzed. An address can become associated with someone through an exchange withdrawal, a public donation page or other information outside the blockchain.

Reusing an address makes some relationships easier to observe. Using a fresh address can reduce obvious reuse, but it does not erase transaction history or guarantee anonymity. Combining funds can also reveal relationships, although an observer’s inference is not always proof of common ownership.

The [Bitcoin privacy guide](https://bitcoin.org/en/protect-your-privacy) explains why public addresses and transaction visibility require care. Do not confuse digital signatures with encryption of the ledger: signatures prove authorization; they do not make the amount and destination invisible to everyone else.

For a wallet user, privacy includes what you share away from the chain. Posting a screenshot with a transaction ID or a public address can connect an otherwise pseudonymous record to your identity.

## What a majority-hash-power attack can and cannot do

A participant with sufficient mining power can threaten the ordering of recent history, exclude transactions from its own blocks and attempt to reverse its own earlier payments by building a competing chain. This is the concern commonly discussed as a **51% attack**.

Mining power alone does not supply another person’s private key or make an unauthorized signature valid. Nor does it force nodes enforcing existing rules to accept arbitrary coin creation. Those are different security boundaries. The [Bitcoin FAQ’s discussion of network attacks](https://bitcoin.org/en/faq#could-users-collude-against-bitcoin) explains the distinction.

For the same reason, “decentralized” does not mean “nothing can go wrong.” Users still depend on correct software, key protection and the assumptions of the network they are using. A strong consensus design does not repair a stolen recovery phrase or undo a valid payment you were deceived into authorizing.

## What changed after the white paper?

The paper is a design introduction, not a complete specification for every feature in a modern wallet. Reading it alongside later standards helps avoid projecting today’s interfaces back onto the original proposal.

**Hierarchical wallets:** [BIP32](https://bips.dev/32/) describes deriving a tree of keys from a seed. This helps explain how a wallet can manage many addresses without asking you to back up each private key separately.

**Recovery words:** [BIP39](https://bips.dev/39/) defines a widely used method for encoding entropy as mnemonic words and deriving a seed, including an optional passphrase. Recovery words are not instructions hidden in the white paper. A wallet must support the actual format being restored.

**SegWit:** [BIP141](https://bips.dev/141/) defines segregated witness, including how witness data is committed and how block weight is measured. It changes important transaction details beyond the paper’s introductory diagrams.

**Taproot:** [BIP341](https://bips.dev/341/) defines Taproot spending rules, combining key-based spending with commitments to possible script conditions. It is another later development, not a feature described in the 2008 text.

These documents serve different purposes. The white paper explains the original design argument; later specifications and the rules enforced by participating software determine the details of current operation.

## What the Bitcoin white paper means for Oath Wallet users

The most useful connection is practical: **your wallet authorizes an action, while the network decides whether and where that action is accepted.** Oath’s [security model](https://oathwallet.org/security) explains its own boundary: wallet credentials and signing operations are handled locally, while public network services provide information and broadcast signed transactions.

Local signing does not mean the app independently runs a Bitcoin full node or verifies every historical block. It also does not mean all wallet functionality is available without network services. Assess the wallet’s documented behavior separately from the general Bitcoin architecture.

### Receive on the correct Bitcoin network

In Oath, open **Bitcoin → Receive**, or select Bitcoin from **Home → Receive**. Check the active wallet, receiving address and network guidance before sharing the public address or QR code. See [Receive crypto with a QR code](https://help.oathwallet.org/articles/receive-crypto).

If address options are available for that wallet, choose a format the sender supports. Oath’s [Bitcoin address-type guide](https://help.oathwallet.org/articles/bitcoin-address-types) covers the available choices and the limits of different imported keys. Selecting an address format does not move funds to another network.

Ask the sending service to use the Bitcoin network supported by the destination. A token representing BTC on another blockchain is a different asset deployment; matching the ticker alone is insufficient.

### Review the payment, then check its status

Before authorizing a send, review the complete destination, amount and displayed network fee. Signing is the moment to decide whether the request matches your intention. A later confirmation cannot correct a recipient you approved incorrectly.

After broadcast, review History and, when needed, the transaction’s explorer record. Distinguish an app or provider still loading information from a transaction’s on-chain confirmation status. The [receiving guide](https://help.oathwallet.org/articles/receive-crypto) explains how to follow a receipt when confirmation or indexing is still pending.

### Protect recovery separately from app access

A phone passcode protects access to an installation; it is not a replacement for the wallet’s recovery material. Keep the recovery method appropriate to the wallet you created or imported, and never give recovery words or private keys to someone offering to “verify” a transaction.

If you use an encrypted Oath backup, preserve that file’s original password. Oath cannot reset it to decrypt an existing backup. The [backup-password guide](https://help.oathwallet.org/articles/backup-password) explains this requirement. Our [self-custody guide](https://articles.oathwallet.org/what-is-a-self-custody-wallet) covers signing authority, device access and recovery in more depth.

## Frequently asked questions

### Where can I read the original Bitcoin white paper?

The [Bitcoin paper page](https://bitcoin.org/en/bitcoin-paper) links to the original English PDF and translations. Reading the original alongside this guide is useful: pause at each diagram and identify what it proves, what data it uses and what assumptions remain.

### Was Bitcoin launched when the paper was published?

The paper was announced in October 2008. Bitcoin’s genesis block dates to **January 3, 2009**; its timestamp and construction are recorded in [Bitcoin Core’s mainnet parameters](https://github.com/bitcoin/bitcoin/blob/0bc1e88dd332476e143eaee3c74911f4ce91f0a1/src/kernel/chainparams.cpp). The publication and the running network are separate milestones.

### Do I need to understand the mathematics to use Bitcoin?

You do not need to calculate an attacker’s catch-up probability to use a wallet. Start with the distinctions that affect your decisions: public address versus private key, signing versus confirmation, recipient versus change, and app access versus recovery. The more technical sections explain why those distinctions exist.

### Is the white paper enough to choose a wallet?

Use it to understand the underlying payment design. Then examine a wallet’s actual signing model, supported networks, recovery process and service dependencies. A document about Bitcoin’s network cannot establish how a particular app protects your keys.

### Does the paper predict Bitcoin’s price?

It provides a technical design and security argument, not a forecast of investment returns. Understanding the mechanism is valuable on its own; it does not turn a future price into a known outcome.
