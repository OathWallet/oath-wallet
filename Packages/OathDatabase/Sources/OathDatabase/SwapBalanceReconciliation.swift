import Foundation
import GRDB
import OathAnkr

extension OathDatabase {
    public func refreshEVMSwapBalance(_ job: SwapBalanceRefresh, client: EVMSendClient) async throws -> Bool {
        guard client.network.rawValue == job.networkID else { throw StoreError.conflictingIdentity }
        _ = try await prepareSwapBalanceRefresh(job)
        guard let value = try await client.swapBalancesAfterTransaction(owner: job.owner, reference: job.reference,
            hash: job.hash, requiresSuccess: job.side == "payout") else { return false }
        try Task.checkCancellation()
        try await commitEVMSwapBalance(job, native: value.native, asset: value.asset, height: value.height)
        return true
    }

    /// Both storage representations are observed by Home, token details and the
    /// swap picker. Updating only `balances` leaves dedicated EVM ledgers stale.
    func commitEVMSwapBalance(_ job: SwapBalanceRefresh, native: String, asset amount: String, height: UInt64) async throws {
        try Validation.amount(native); try Validation.amount(amount)
        guard SwapBalanceAdapter.forNetwork(job.networkID) == .evm, height <= UInt64(Int64.max) else { throw StoreError.invalidValue("swap balance height") }
        try await storageWrite { db in
            try Self.validateSwapBalanceRefresh(job, db: db)
            let now = Date.now.timeIntervalSince1970, height = Int64(height)
            let table: String? = switch job.networkID {
            case "arc": "arcHoldings"
            case "hyperevm": "hyperevmHoldings"
            case "robinhood": "robinhoodHoldings"
            default: IndexedEVMChain(rawValue: job.networkID) == nil ? nil : "indexedEVMHoldings"
            }
            let accounts = try AccountRecord.fetchAll(db, sql: """
                SELECT a.* FROM walletAccounts a JOIN wallets w ON w.id=a.walletID
                WHERE a.networkID=? AND lower(a.address)=lower(?) AND w.deletedAt IS NULL
                """, arguments: [job.networkID,job.owner])
            let assets = try AssetRecord.fetchAll(db, sql: "SELECT * FROM assets WHERE networkID=? AND reference IN ('native',?)",
                arguments: [job.networkID,job.reference])
            guard assets.contains(where: { $0.reference == "native" }), assets.contains(where: { $0.id == job.assetID }) else { throw StoreError.missingRecord }
            for account in accounts {
                for asset in assets {
                    let units = asset.reference == "native" ? native : amount
                    let previous = try Int64.fetchOne(db, sql: "SELECT blockHeight FROM balances WHERE accountID=? AND assetID=?",
                        arguments: [account.id,asset.id])
                    if previous.map({ $0 <= height }) ?? true {
                        try BalanceRecord(accountID: account.id, assetID: asset.id, networkID: job.networkID,
                            amountAtomic: units, observedAt: now, blockHeight: height, source: "rpc").upsert(db)
                    }
                    if let table {
                        // All four EVM token records share this metadata shape.
                        let detail = try JSONEncoder().encode(IndexedEVMToken(reference: asset.reference, name: asset.name,
                            symbol: asset.symbol, decimals: asset.decimals, logo: asset.logo))
                        try db.execute(sql: """
                            INSERT INTO \(table)(accountID,reference,assetID,detail,amountAtomic,observedAt,checkpoint,verified)
                            VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(accountID,reference) DO UPDATE SET
                                amountAtomic=excluded.amountAtomic,observedAt=excluded.observedAt,checkpoint=excluded.checkpoint
                            WHERE \(table).checkpoint<=excluded.checkpoint
                            """, arguments: [account.id,asset.reference,asset.id,detail,units,now,height,asset.reference == "native"])
                    }
                }
            }
        }
    }

    /// A successful HTTP request is insufficient. A complete committed inventory
    /// must cover this exact transaction and token, including genuine zeroes.
    public func swapBalanceIsCurrent(_ job: SwapBalanceRefresh, refreshedAfter: Date) async throws -> Bool {
        try await pool.read { db in
            try Self.validateSwapBalanceRefresh(job, db: db)
            if SwapBalanceAdapter.forNetwork(job.networkID) == .utxo {
                // A balance-only UTXO scan already verifies history and raw
                // transactions; it need not wait for separate activity indexing.
                return try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM bitcoinWallets w JOIN bitcoinHistory h ON h.accountID=w.accountID
                    JOIN bitcoinTransactions t ON t.accountID=h.accountID AND t.txid=h.txid
                    WHERE w.accountID=? AND h.txid=? AND h.height>0 AND w.tipHeight>=h.height
                        AND w.failure IS NULL AND w.lastSuccess>=?)
                    """, arguments: [job.accountID,job.hash,refreshedAfter.timeIntervalSince1970]) == true
            }
            guard let tx = try TransactionRecord.fetchOne(db, sql: "SELECT * FROM transactions WHERE networkID=? AND hash=?",
                arguments: [job.networkID,job.hash]), ["confirmed", "failed"].contains(tx.state),
                job.side != "payout" || tx.state == "confirmed" else { return false }
            let since = max(refreshedAfter.timeIntervalSince1970, tx.timestamp)
            let table: String, sync: String, version: String?
            switch SwapBalanceAdapter.forNetwork(job.networkID) {
            case .solana: (table,sync,version) = ("solanaHoldings","solanaSync","slot")
            case .tron: (table,sync,version) = ("tronHoldings","tronSync",nil)
            case .sui: (table,sync,version) = ("suiHoldings","suiSync","checkpoint")
            case .stellar: (table,sync,version) = ("stellarHoldings","stellarSync","checkpoint")
            case .ton: (table,sync,version) = ("tonHoldings","tonSync",nil)
            case .aptos: (table,sync,version) = ("aptosHoldings","aptosSync",nil)
            case .near: (table,sync,version) = ("nearHoldings","nearSync","blockHeight")
            case .xrpl: (table,sync,version) = ("xrplHoldings","xrplSync","checkpoint")
            case .polkadot: (table,sync,version) = ("polkadotHoldings","polkadotSync","checkpoint")
            case .thorchain: (table,sync,version) = ("balances","thorchainSync","blockHeight")
            default: throw StoreError.invalidValue("missing swap balance adapter")
            }
            let ownerClause = job.networkID == "solana" ? " AND h.owner=? AND s.owner=h.owner" : ""
            let heightClause = version == nil ? "" : " AND h.\(version!)>=?"
            let failureClause = ["thorchain", "polkadot"].contains(job.networkID) ? "" : " AND s.failure IS NULL"
            if job.networkID == "aptos" {
                guard let height = tx.blockHeight,
                    try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM aptosSync WHERE accountID=? AND ledgerVersion>=?)",
                        arguments: [job.accountID,height]) == true else { return false }
            }
            let holdingClause = job.networkID == "near" ? " AND h.failure IS NULL" : ""
            var args: StatementArguments = [job.accountID,since,job.reference]
            if job.networkID == "solana" { args += [job.owner] }
            if version != nil {
                guard let height = tx.blockHeight else { return false }
                args += [height]
            }
            let references = try Set(String.fetchAll(db, sql: """
                SELECT a.reference FROM \(table) h JOIN assets a ON a.id=h.assetID
                JOIN \(sync) s ON s.accountID=h.accountID\(failureClause)
                WHERE h.accountID=? AND h.amountAtomic IS NOT NULL AND h.observedAt>=? AND a.reference IN ('native',?)\(ownerClause)\(heightClause)\(holdingClause)
                """, arguments: args))
            return references.contains("native") && references.contains(job.reference)
        }
    }
}
