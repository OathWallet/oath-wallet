import Foundation
import GRDB
import OathAnkr

/// Called inside the same writer transaction that reserves the new plan.
/// A signature awaiting finality is not a lock on the entire sender. Only
/// compare the chain-specific resource that both transactions could consume.
enum PendingSendChecks {
    private static func prior<P: Decodable>(_ type: P.Type, db: Database, network: String, sender: String,
                                            normalize: (String) throws -> String, busy: any Error) throws -> [P] {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT id, senderAddress, state != 'queued' AND signedPayload IS NOT NULL AND transactionID IS NOT NULL AS committed
            FROM sends WHERE networkID=? AND state IN ('queued','signed','broadcast')
            """, arguments: [network])
        var plans: [P] = []
        while let row = try rows.next() {
            guard try normalize(row["senderAddress"]) == sender else { continue }
            let id: String = row["id"]
            guard row["committed"] as Bool, plans.count < 128,
                  let bytes = try Data.fetchOne(db, sql: "SELECT plan FROM \(network)SendPlans WHERE sendID=?", arguments: [id])
            else { throw busy }
            plans.append(try JSONDecoder().decode(type, from: bytes))
        }
        return plans
    }

    // Require a strictly newer, independently preflighted sequence. Never
    // rewrite a user-reviewed sequence or an externally supplied envelope.
    static func stellar(_ db: Database, sender: String, chain: String, sequence: Int64?) throws {
        let data = try Data.fetchAll(db, sql: """
            SELECT planData FROM walletConnectStellarSubmissions WHERE owner=? AND chain=?
            AND state IN ('signed','unknown','accepted')
            """, arguments: [sender, chain])
        for bytes in data {
            let tx = try JSONDecoder().decode(WalletConnectStellarReview.self, from: bytes).details
            guard let sequence, tx.source == sender, tx.sequence < sequence else { throw StellarSendError.busy }
        }
        if chain == "stellar:pubnet" {
            for p in try prior(StellarSendPlan.self, db: db, network: "stellar", sender: sender,
                               normalize: StellarIdentity.address, busy: StellarSendError.busy) {
                guard let sequence, p.sequence < sequence else { throw StellarSendError.busy }
            }
        }
    }

    static func ton(_ db: Database, sender: String, chain: String, sequence: UInt32) throws {
        let data = try Data.fetchAll(db, sql: """
            SELECT planData FROM walletConnectTonSubmissions WHERE owner=? AND chain=?
            AND state IN ('signed','accepted','unknown')
            """, arguments: [sender, chain])
        for bytes in data {
            let tx = try JSONDecoder().decode(WalletConnectTonPlan.self, from: bytes)
            guard tx.sequence < sequence else { throw TonSendError.busy }
        }
        if chain == "ton:-239" {
            for p in try prior(TonSendPlan.self, db: db, network: "ton", sender: sender,
                               normalize: TonIdentity.raw, busy: TonSendError.busy) {
                guard p.sequence < sequence else { throw TonSendError.busy }
            }
        }
    }

    static func xrpl(_ db: Database, sender: String, chain: String, sequence: UInt64) throws {
        let data = try Data.fetchAll(db, sql: """
            SELECT planData FROM walletConnectXrplSubmissions WHERE source=? AND chain=?
            AND state IN ('signed','unknown','accepted')
            """, arguments: [sender, chain])
        for bytes in data {
            let tx = try JSONDecoder().decode(WalletConnectXrplReview.self, from: bytes)
            guard let previous = tx.transaction["Sequence"].integer, previous > 0, previous < sequence
            else { throw XrplSendError.busy }
        }
        if chain == "xrpl:0" {
            for p in try prior(XrplSendPlan.self, db: db, network: "xrpl", sender: sender,
                               normalize: XrplIdentity.address, busy: XrplSendError.busy) {
                guard UInt64(p.sequence) < sequence else { throw XrplSendError.busy }
            }
        }
    }

    static func near(_ db: Database, _ plan: NearSendPlan) throws {
        // WalletConnect's NEAR journal contains access-key grants/revocations,
        // which can change who can sign. Keep those exclusive until resolved.
        guard try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM walletConnectNearSubmissions WHERE owner=? AND chain='near:mainnet'
            AND state IN ('signed','unknown','accepted'))
            """, arguments: [plan.sender]) == false else { throw NearSendError.busy }
        for p in try prior(NearSendPlan.self, db: db, network: "near", sender: plan.sender,
                           normalize: NearIdentity.address, busy: NearSendError.busy) {
            guard p.publicKey == plan.publicKey, p.nonce < plan.nonce else { throw NearSendError.busy }
        }
    }

    static func aptos(_ db: Database, _ plan: AptosSendPlan) throws {
        for p in try prior(AptosSendPlan.self, db: db, network: "aptos", sender: plan.sender,
                           normalize: AptosIdentity.address, busy: AptosSendError.busy) {
            guard p.sequence < plan.sequence else { throw AptosSendError.busy }
        }
    }

    static func thorchain(_ db: Database, _ plan: ThorchainSendPlan) throws {
        for p in try prior(ThorchainSendPlan.self, db: db, network: "thorchain", sender: plan.sender,
                           normalize: ThorchainIdentity.address, busy: ThorchainSendError.busy) {
            guard p.accountNumber == plan.accountNumber, p.sequence < plan.sequence else { throw ThorchainSendError.busy }
        }
    }

    static func polkadot(_ db: Database, _ plan: PolkadotSendPlan) throws {
        // accountNextIndex may include mempool entries while storage balances
        // are finalized. Reserve those amounts, fees and existential deposit.
        var native = try NearSendAmount.add(plan.reserve, plan.nativeDebit)
        var asset = plan.amount
        for p in try prior(PolkadotSendPlan.self, db: db, network: "polkadot", sender: plan.sender,
                           normalize: PolkadotIdentity.address, busy: PolkadotSendError.busy) {
            guard p.nonce < plan.nonce else { throw PolkadotSendError.busy }
            native = try NearSendAmount.add(native, p.nativeDebit)
            if p.reference == plan.reference, p.reference != "native" { asset = try NearSendAmount.add(asset, p.amount) }
        }
        guard !EVMSendAmount.less(plan.nativeBalance, native), !EVMSendAmount.less(plan.assetBalance, asset)
        else { throw PolkadotSendError.insufficientFunds }
    }

    static func solana(_ db: Database, _ plan: SolanaSendPlan) throws {
        let previous = try prior(SolanaSendPlan.self, db: db, network: "solana", sender: plan.sender,
                                 normalize: { $0 }, busy: SolanaSendError.busy)
        guard !previous.isEmpty else { return }
        guard plan.multisig == nil, plan.removal == nil else { throw SolanaSendError.busy }
        let message = try SolanaSendCrypto.message(plan)
        var available = plan.nativeBalance - plan.fee - (plan.reference == "native" ? plan.amount : 0)
        var remaining = Dictionary(uniqueKeysWithValues: plan.sources.map {
            ($0.address, ($0.balance ?? $0.amount) - $0.amount)
        })
        for p in previous {
            try p.validate(checkAge: false)
            guard p.multisig == nil, p.removal == nil, p.slot <= plan.slot,
                  try SolanaSendCrypto.message(p) != message else { throw SolanaSendError.busy }
            // A mint may span multiple SPL accounts. Only the observed
            // balance of the particular source can cover overlapping debits.
            if p.reference != "native", p.reference == plan.reference {
                for source in p.sources {
                    guard let left = remaining[source.address] else { continue }
                    guard source.amount <= left else { throw SolanaSendError.insufficientFunds }
                    remaining[source.address] = left - source.amount
                }
            }
            let debit = p.fee + (p.reference == "native" ? p.amount : 0)
            guard available >= debit else { throw SolanaSendError.insufficientFunds }
            available -= debit
        }
    }

    static func tron(_ db: Database, _ plan: TronSendPlan) throws {
        let previous = try prior(TronSendPlan.self, db: db, network: "tron", sender: plan.sender,
                                 normalize: TronIdentity.address, busy: TronSendError.busy)
        guard !previous.isEmpty else { return }
        // Compare the durable ID as well as the local debit. An expired plan
        // must never allow the exact same signed payload to be queued twice.
        let transactionID = "tron:" + (try TronSendCrypto.transactionHash(plan))
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM sends WHERE transactionID=?)",
                                arguments: [transactionID]) == false else { throw TronSendError.busy }
        var native = "0", asset = "0"
        for p in previous + [plan] {
            try p.validate(checkAge: false)
            guard p.removal == nil, p.multisig == nil, p.multisigSetup == nil, p.blockNumber <= plan.blockNumber else {
                throw TronSendError.busy
            }
            native = try EVMSendAmount.add(native, String(p.fee))
            if p.reference == "native" { native = try EVMSendAmount.add(native, p.amount) }
            else if p.reference == plan.reference { asset = try EVMSendAmount.add(asset, p.amount) }
        }
        guard !EVMSendAmount.less(String(plan.nativeBalance), native), !EVMSendAmount.less(plan.assetBalance, asset)
        else { throw TronSendError.insufficientFunds }
    }

    struct SuiInputs {
        var coins = Set<String>()
        var sends = [SuiSendPlan]()
        var hasExternal = false
        var hasUnknownDebit = false
    }

    private static func objects(_ review: WalletConnectSuiReview) throws -> Set<String>? {
        guard let bytes = review.request.transaction else { throw SuiSendError.changed }
        return try WalletConnectSuiTransaction(bytes, network: review.request.network, account: review.request.account,
                                               executing: true, now: review.createdAt).exclusiveInputIDs
    }

    static func suiInputs(_ db: Database, sender: String, chain: String) throws -> SuiInputs {
        var result = SuiInputs()
        let data = try Data.fetchAll(db, sql: """
            SELECT planData FROM walletConnectSuiSubmissions WHERE owner=? AND chain=? AND state IN ('signed','unknown')
            """, arguments: [sender, chain])
        result.hasExternal = !data.isEmpty
        for bytes in data {
            let review = try JSONDecoder().decode(WalletConnectSuiReview.self, from: bytes)
            if let ids = try objects(review) { result.coins.formUnion(ids) }
            else { result.hasUnknownDebit = true }
        }
        if chain == "sui:mainnet" {
            result.sends = try prior(SuiSendPlan.self, db: db, network: "sui", sender: sender,
                                     normalize: SuiIdentity.address, busy: SuiSendError.busy)
            for p in result.sends {
                try p.validate(checkAge: false)
                result.coins.formUnion((p.assetCoins + p.gasCoins).map(\.id))
            }
        }
        return result
    }

    static func sui(_ db: Database, _ review: WalletConnectSuiReview) throws {
        let prior = try suiInputs(db, sender: review.request.account, chain: review.request.network.walletConnectChain)
        guard prior.hasExternal || !prior.sends.isEmpty else { return }
        guard !prior.hasUnknownDebit, let inputs = try objects(review), inputs.isDisjoint(with: prior.coins)
        else { throw SuiSendError.busy }
    }

    static func sui(_ db: Database, _ plan: SuiSendPlan) throws {
        let prior = try suiInputs(db, sender: plan.sender, chain: "sui:mainnet")
        guard !prior.hasUnknownDebit,
              prior.coins.isDisjoint(with: (plan.assetCoins + plan.gasCoins).map(\.id)) else { throw SuiSendError.busy }
        guard !prior.sends.isEmpty else { return }
        // Address funds have no object ID. Reserve the gas budget and each
        // withdrawal against the address portion only, never the coin total.
        var native = plan.nativeAddressBalance ?? 0
        var token = plan.assetAddressBalance ?? 0
        for p in prior.sends + [plan] {
            if p.gasCoins.isEmpty {
                guard p.gasBudget <= native else { throw SuiSendError.insufficientGas }
                native -= p.gasBudget
            }
            if p.reference == "native" {
                guard p.withdrawal <= native else { throw SuiSendError.insufficientFunds }
                native -= p.withdrawal
            } else if p.reference == plan.reference {
                guard p.withdrawal <= token else { throw SuiSendError.insufficientFunds }
                token -= p.withdrawal
            }
        }
        let bytes = try plan.transactionBytes()
        guard try !prior.sends.contains(where: { try $0.transactionBytes() == bytes }) else { throw SuiSendError.busy }
    }
}
