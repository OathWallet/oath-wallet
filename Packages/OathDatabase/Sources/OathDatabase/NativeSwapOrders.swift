import Foundation
import GRDB
import OathAnkr

/// Asset identity and a local-currency unit price captured at review. Symbols alone never identify a payout.
public struct NativeSwapReceiptAsset: Codable, Hashable, Sendable {
    public let network, reference, symbol: String
    public let decimals: Int
    public let unitPrice: Decimal?
    public init(network: String, reference: String, symbol: String, decimals: Int, unitPrice: Decimal? = nil) {
        self.network = network; self.reference = reference; self.symbol = symbol
        self.decimals = decimals; self.unitPrice = unitPrice
    }
}

public struct NativeSwapReceiptFee: Codable, Hashable, Sendable {
    public let asset: NativeSwapReceiptAsset
    public let amount: String
    public init(asset: NativeSwapReceiptAsset, amount: String) { self.asset = asset; self.amount = amount }
}

/// Display values captured with the user's reviewed payment. Older orders may have none.
public struct NativeSwapReceiptDetails: Codable, Hashable, Sendable {
    public let amount: String
    public let decimals: Int
    public let fiat: Decimal?
    public let currency: String
    public let estimatedSeconds: TimeInterval?
    public let sourceAsset, destinationAsset: NativeSwapReceiptAsset?
    public let expectedReceive: String?
    public let maximumFees: [NativeSwapReceiptFee]?

    public init(amount: String, decimals: Int, fiat: Decimal?, currency: String, estimatedSeconds: TimeInterval?,
                sourceAsset: NativeSwapReceiptAsset? = nil, destinationAsset: NativeSwapReceiptAsset? = nil,
                expectedReceive: String? = nil, maximumFees: [NativeSwapReceiptFee]? = nil) {
        self.amount = amount
        self.decimals = decimals
        self.fiat = fiat
        self.currency = currency
        self.estimatedSeconds = estimatedSeconds
        self.sourceAsset = sourceAsset; self.destinationAsset = destinationAsset
        self.expectedReceive = expectedReceive; self.maximumFees = maximumFees
    }
}

public struct NativeSwapOrder: FetchableRecord, Decodable, Identifiable, Hashable, Sendable {
    public let id, walletID, accountID, network, tool, stage, pay, receive: String
    public let source, destination: UInt64
    public let hash, outcome, chainState: String
    public let recipientAccountID, payReference, receiveReference: String?
    public let routeID, routeFee: String?
    public let routeLeg: Int?
    public let payout: NativeSwapPayout?
    public let failureReason: NativeSwapFailureReason?
    public let receiptDetails: NativeSwapReceiptDetails?
    public let createdAt: TimeInterval
    public let settledAt: TimeInterval?
    public let signedAt: TimeInterval?
    public let transactionID: String?
    public let chainUpdatedAt: TimeInterval?
    public let progress: String?

    /// The same transaction can include an exchange, its pay asset and an incidental fee.
    public func preferredHistoryItem(in items: [ChainHistoryItem]) -> ChainHistoryItem? {
        items.first { $0.entry.direction == "swap" || $0.entry.direction.hasPrefix("bridge") }
            ?? items.first { $0.holding.reference == payReference } ?? items.first
    }

    /// Older releases stored a provider's delivery status without the executed payout.
    public var verifiedOutcome: String {
        if stage == "swap", payout == nil, ["complete", "partial", "refunded"].contains(outcome) { return "pending" }
        return outcome
    }
}

public struct NativeSwapHistoryReceipt: Equatable, Sendable {
    public let order: NativeSwapOrder
    public let indexed: ChainHistoryItem?
}

/// A wallet-wide activity snapshot. A route and its approval/swap journals are
/// one operation; the journals are never also returned as standalone transfers.
public struct NativeSwapActivitySnapshot: Equatable, Sendable {
    public let routes: [NativeSwapRouteReceipt]
    public let orders: [NativeSwapOrder]
}

public enum NativeSwapFailureReason: String, Codable, Hashable, Sendable, DatabaseValueConvertible {
    case outOfGas = "OUT_OF_GAS"
    case slippage = "SLIPPAGE_EXCEEDED"
    case allowance = "INSUFFICIENT_ALLOWANCE"
    case balance = "INSUFFICIENT_BALANCE"
    case expired = "EXPIRED"
}

public struct NativeSwapPayout: FetchableRecord, Codable, Hashable, Sendable {
    public let network, reference, symbol, amount, hash: String
    public let decimals: Int
    public let recipient: String?

    public init(_ payout: BridgePayout) {
        network = payout.asset.networkID
        reference = payout.asset.reference
        symbol = payout.asset.symbol
        decimals = payout.asset.decimals
        amount = payout.amount
        hash = payout.hash
        recipient = payout.recipient
    }
}

extension OathDatabase {
    public func trackNativeSwap(id: String, walletID: String, accountID: String, network: String,
                                source: UInt64, destination: UInt64, tool: String, stage: String, pay: String, receive: String,
                                payReference: String? = nil, receiveReference: String? = nil, recipientAccountID: String? = nil,
                                routeID: String? = nil, routeLeg: Int? = nil, routeFee: String? = nil,
                                receiptDetails: NativeSwapReceiptDetails? = nil) async throws {
        guard id.hasPrefix("swap:"), DAppEVMRequestID.isValid(id), ["resetAllowance", "approve", "swap"].contains(stage),
              source <= Int64.max, destination <= Int64.max, !tool.isEmpty, tool.utf8.count <= 100 else { throw StoreError.invalidValue("swap tracking") }
        try await storageWrite { db in
            guard let owner = try AccountRecord.fetchOne(db, key: accountID), owner.walletID == walletID, owner.networkID == network else { throw StoreError.missingRecord }
            if let routeID {
                guard let routeLeg, (0..<16).contains(routeLeg), let routeFee,
                      try String.fetchOne(db, sql: "SELECT state FROM nativeSwapRoutes WHERE id=? AND walletID=?",
                                          arguments: [routeID, walletID]) == "active" else { throw StoreError.invalidValue("swap route") }
                try Validation.amount(routeFee)
            } else if routeLeg != nil || routeFee != nil { throw StoreError.invalidValue("swap route") }
            try db.execute(sql: """
                INSERT INTO nativeSwapOrders(id,walletID,accountID,network,source,destination,tool,stage,pay,receive,createdAt,
                                             payReference,receiveReference,recipientAccountID,routeID,routeLeg,routeFee,receiptDetails)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET tool=excluded.tool,receive=excluded.receive,routeFee=excluded.routeFee,
                    payReference=COALESCE(excluded.payReference,nativeSwapOrders.payReference),
                    receiveReference=COALESCE(excluded.receiveReference,nativeSwapOrders.receiveReference),
                    recipientAccountID=COALESCE(excluded.recipientAccountID,nativeSwapOrders.recipientAccountID),
                    receiptDetails=COALESCE(excluded.receiptDetails,nativeSwapOrders.receiptDetails)
                WHERE nativeSwapOrders.walletID=excluded.walletID AND nativeSwapOrders.accountID=excluded.accountID
                    AND nativeSwapOrders.routeID IS excluded.routeID AND nativeSwapOrders.routeLeg IS excluded.routeLeg
                    AND NOT EXISTS (SELECT 1 FROM signedNativeSwapOrders j WHERE j.id=excluded.id)
                """, arguments: [id, walletID, accountID, network, Int64(source), Int64(destination), tool, stage, pay, receive,
                                 Date.now.timeIntervalSince1970, payReference, receiveReference, recipientAccountID, routeID, routeLeg, routeFee,
                                 try receiptDetails.map { try JSONEncoder().encode($0) }])
        }
    }

    // EVM creates its pending transaction row on signature commit. Only submittedAt
    // proves that a source node accepted it. This projection also reads existing journals.
    private static let receiptRows = """
        (SELECT o.id,o.walletID,o.accountID,o.network,o.tool,o.stage,o.pay,o.receive,o.source,o.destination,
                o.hash,o.outcome,o.recipientAccountID,o.payReference,o.receiveReference,o.payout,o.failureReason,o.createdAt,o.signedAt,o.settledAt,o.progress,o.routeID,o.routeLeg,o.routeFee,o.receiptDetails,
                t.id AS transactionID,t.updatedAt AS chainUpdatedAt,
                CASE WHEN o.chainState IN ('pending','signed','broadcast','reorged') AND s.id IS NOT NULL
                     THEN CASE WHEN e.submittedAt IS NOT NULL OR a.submittedAt IS NOT NULL THEN 'submitted' ELSE 'signed' END
                     ELSE o.chainState END AS chainState
         FROM signedNativeSwapOrders o
         LEFT JOIN sends s ON s.id=o.id AND s.walletID=o.walletID AND s.accountID=o.accountID AND s.networkID=o.network
         LEFT JOIN evmSendPlans e ON e.sendID=s.id
         LEFT JOIN arcSendPlans a ON a.sendID=s.id
         LEFT JOIN transactions t ON t.networkID=o.network AND t.hash=o.hash)
        """
    private static let receiptTables = ["nativeSwapOrders", "nativeSwapTronSubmissions", "sends", "transactions", "assets",
        "walletConnectSolanaSubmissions", "walletConnectStellarSubmissions", "walletConnectSuiSubmissions",
        "walletConnectBitcoinSubmissions", "evmSendPlans", "arcSendPlans"]
    private static let receiptByID = "SELECT * FROM \(receiptRows) WHERE walletID=? AND id=?"

    /// Review creation precedes authentication. Only the new signature's journal callback
    /// starts its execution clock. Never infer a historical signature time when reopening.
    public func markNativeSwapSigned(id: String) async throws {
        let signedAt = Date.now.timeIntervalSince1970
        try await storageWrite { db in
            try db.execute(sql: """
                UPDATE nativeSwapOrders SET signedAt=? WHERE id=? AND signedAt IS NULL AND
                EXISTS(SELECT 1 FROM signedNativeSwapOrders s WHERE s.id=nativeSwapOrders.id)
                """, arguments: [signedAt, id])
        }
    }

    /// Observed provider progress is not a settlement. Persist it so reopening cannot hide a refund in progress.
    public func setNativeSwapProgress(id: String, progress: String?) async throws {
        guard progress == nil || ["refunding", "waiting", "unavailable"].contains(progress) else { throw StoreError.invalidValue("swap progress") }
        try await storageWrite { db in
            try db.execute(sql: "UPDATE nativeSwapOrders SET progress=? WHERE id=? AND outcome='pending' AND progress IS NOT ?",
                           arguments: [progress, id, progress])
        }
    }

    public func observeNativeSwapOrder(walletID: String, id: String) -> AsyncThrowingStream<NativeSwapOrder?, Error> {
        stream(observing: Self.receiptTables) { db in
            let statement = try db.cachedStatement(sql: Self.receiptByID)
            return try NativeSwapOrder.fetchOne(statement, arguments: [walletID, id])
        }
    }

    private static let activityRoutes = """
        SELECT r.* FROM nativeSwapRoutes r WHERE r.walletID=? AND (
            r.state IN ('active','paused') OR EXISTS (
                SELECT 1 FROM signedNativeSwapOrders o WHERE o.walletID=r.walletID AND o.routeID=r.id
                  AND (o.outcome='pending' OR (o.stage='swap' AND o.payout IS NULL AND o.outcome IN ('complete','partial','refunded'))))
            OR r.id IN (SELECT id FROM nativeSwapRoutes WHERE walletID=? ORDER BY createdAt DESC LIMIT 30))
        """

    public func observeNativeSwapActivity(walletID: String) -> AsyncThrowingStream<NativeSwapActivitySnapshot, Error> {
        stream(observing: Self.receiptTables + ["nativeSwapRoutes"]) { db in
            let hasActivity = try db.cachedStatement(sql: """
                SELECT EXISTS(SELECT 1 FROM nativeSwapRoutes WHERE walletID=?) OR
                       EXISTS(SELECT 1 FROM nativeSwapOrders WHERE walletID=?)
                """)
            guard try Bool.fetchOne(hasActivity, arguments: [walletID, walletID]) == true else {
                return NativeSwapActivitySnapshot(routes: [], orders: [])
            }
            // Keep every unresolved operation, plus a bounded recent history.
            // Home asset/account filters do not restrict execution progress.
            let routes = try NativeSwapRouteRecord.fetchAll(db,
                sql: Self.activityRoutes + " ORDER BY r.createdAt DESC", arguments: [walletID, walletID])
            let rows = try NativeSwapOrder.fetchAll(db, sql: """
                WITH activityRoutes AS (\(Self.activityRoutes))
                SELECT * FROM \(Self.receiptRows) WHERE walletID=? AND (
                    routeID IN (SELECT id FROM activityRoutes)
                    OR (routeID IS NULL AND (outcome='pending' OR
                        (stage='swap' AND payout IS NULL AND outcome IN ('complete','partial','refunded')) OR id IN (
                            SELECT id FROM signedNativeSwapOrders WHERE walletID=? AND routeID IS NULL ORDER BY createdAt DESC LIMIT 30))))
                ORDER BY routeLeg,createdAt,id
                """, arguments: [walletID, walletID, walletID, walletID])
            let grouped = Dictionary(grouping: rows.compactMap { row in row.routeID.map { ($0, row) } }, by: { $0.0 })
            return NativeSwapActivitySnapshot(routes: routes.map {
                NativeSwapRouteReceipt(route: $0, actions: grouped[$0.id, default: []].map(\.1))
            }, orders: rows.filter { $0.routeID == nil })
        }
    }

    // Joining the chain journals closes the gap between committing the signature and returning it to the sheet.
    // Unsigned reviews never appear in history. Retain signed orders with the wallet.
    public func nativeSwapOrders(walletID: String, id: String? = nil) async throws -> [NativeSwapOrder] {
        try await pool.read { db in
            if let id {
                let statement = try db.cachedStatement(sql: Self.receiptByID)
                return try NativeSwapOrder.fetchAll(statement, arguments: [walletID, id])
            }
            let statement = try db.cachedStatement(sql: "SELECT * FROM \(Self.receiptRows) WHERE walletID=? ORDER BY createdAt DESC LIMIT 50")
            return try NativeSwapOrder.fetchAll(statement, arguments: [walletID])
        }
    }

    public func nativeRouteOrders(walletID: String, routeID: String) async throws -> [NativeSwapOrder] {
        try await pool.read { db in
            try Self.routeOrders(db, walletID: walletID, routeID: routeID)
        }
    }

    /// Page all unresolved signed orders, including legacy "complete" rows without
    /// payout evidence. Active routes have their own execution worker; paused routes
    /// still need settlement reads. Do not limit recovery to the newest 50 receipts.
    private static let unresolvedOrder = "(o.outcome='pending' OR (o.stage='swap' AND o.payout IS NULL AND o.outcome IN ('complete','partial','refunded')))"
    private static let needsSettlement = """
        \(unresolvedOrder)
        AND (o.routeID IS NULL OR NOT EXISTS(SELECT 1 FROM nativeSwapRoutes r WHERE r.id=o.routeID AND r.state='active'))
        """

    public func waitForPendingNativeSwap(walletID: String) async throws {
        let work = stream { db in
            // Dynamic observation is intentional: until a candidate exists, only a change to
            // the order journal can wake us. Balance, price and unrelated chain writes cannot.
            let candidate = try db.cachedStatement(sql: """
                SELECT EXISTS(SELECT 1 FROM nativeSwapOrders o WHERE o.walletID=? AND \(Self.unresolvedOrder))
                """)
            guard try Bool.fetchOne(candidate, arguments: [walletID]) == true else { return false }
            let statement = try db.cachedStatement(sql: """
                SELECT EXISTS(SELECT 1 FROM signedNativeSwapOrders o WHERE o.walletID=? AND \(Self.needsSettlement))
                """)
            return try Bool.fetchOne(statement, arguments: [walletID]) == true
        }
        // The initial observation also covers signatures committed between the empty page and subscription.
        for try await pending in work where pending { return }
    }

    public func pendingNativeSwapOrders(walletID: String, afterID: String? = nil) async throws -> [NativeSwapOrder] {
        try await pool.read { db in
            try NativeSwapOrder.fetchAll(db, sql: """
                SELECT o.* FROM \(Self.receiptRows) o WHERE o.walletID=? AND (? IS NULL OR o.id>?)
                  AND \(Self.needsSettlement)
                ORDER BY o.id LIMIT 32
                """, arguments: [walletID, afterID, afterID])
        }
    }

    private static func routeOrders(_ db: Database, walletID: String, routeID: String) throws -> [NativeSwapOrder] {
        try NativeSwapOrder.fetchAll(db, sql: "SELECT * FROM \(receiptRows) WHERE walletID=? AND routeID=? ORDER BY routeLeg,createdAt",
                                     arguments: [walletID, routeID])
    }

    public func observeNativeRouteReceipt(walletID: String, routeID: String) -> AsyncThrowingStream<NativeSwapRouteReceipt?, Error> {
        stream(observing: Self.receiptTables + ["nativeSwapRoutes"]) { db in
            guard let route = try NativeSwapRouteRecord.fetchOne(db, sql: "SELECT * FROM nativeSwapRoutes WHERE id=? AND walletID=?",
                                                                  arguments: [routeID, walletID]) else { return nil }
            return try NativeSwapRouteReceipt(route: route, actions: Self.routeOrders(db, walletID: walletID, routeID: routeID))
        }
    }

    public func observeUnindexedSwapOrders(walletID: String) -> AsyncThrowingStream<[NativeSwapOrder], Error> {
        stream(observing: Self.receiptTables + ["walletAccounts", "settings", "visibleActivity"]) { db in
            var sql = """
                SELECT o.* FROM \(Self.receiptRows) o WHERE walletID=? AND NOT EXISTS (
                    SELECT 1 FROM transactions t JOIN visibleActivity a ON a.transactionID=t.id
                    WHERE t.networkID=o.network AND t.hash=o.hash AND a.accountID IN (o.accountID,o.recipientAccountID))
                """
            var args: StatementArguments = [walletID]
            if let ids = try Self.homeAccountIDs(db, walletID: walletID) {
                guard !ids.isEmpty else { return [] }
                sql += " AND accountID IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"
                args += StatementArguments(ids.sorted())
            }
            return try NativeSwapOrder.fetchAll(db, sql: sql + " ORDER BY createdAt DESC LIMIT 100", arguments: args)
        }
    }

    public func nativeSwapOrder(for entry: HistoryEntry, walletID: String) async throws -> NativeSwapOrder? {
        try await pool.read { db in
            try NativeSwapOrder.fetchOne(db, sql: """
                SELECT * FROM \(Self.receiptRows) WHERE walletID=? AND network=? AND hash=?
                    AND (accountID=? OR recipientAccountID=?) LIMIT 1
                """, arguments: [walletID, entry.networkID, entry.hash, entry.accountID, entry.accountID])
        }
    }

    /// Resolve a signed journal link to the same indexed transaction used by normal History.
    /// An unsigned review or a signature awaiting indexing never becomes invented activity.
    public func observeNativeSwapTransaction(walletID: String, id: String, currency: String) -> AsyncThrowingStream<ChainHistoryItem?, Error> {
        stream(observing: Self.receiptTables + Self.historyObservationTables + Self.receiptEvidenceTables) { db in
            try Self.nativeSwapHistoryReceipt(db, walletID: walletID, id: id, currency: currency)?.indexed
        }
    }

    public func observeNativeSwapHistoryReceipt(walletID: String, id: String, currency: String) -> AsyncThrowingStream<NativeSwapHistoryReceipt?, Error> {
        stream(observing: Self.receiptTables + Self.historyObservationTables + Self.receiptEvidenceTables) { db in
            try Self.nativeSwapHistoryReceipt(db, walletID: walletID, id: id, currency: currency)
        }
    }

    private static func nativeSwapHistoryReceipt(_ db: Database, walletID: String, id: String, currency: String) throws -> NativeSwapHistoryReceipt? {
        guard let order = try NativeSwapOrder.fetchOne(db, sql: receiptByID, arguments: [walletID, id]) else { return nil }
        guard let transactionID = order.transactionID else { return .init(order: order, indexed: nil) }
        let items = try readChainHistory(db, walletID: walletID, networkID: order.network,
            accountID: order.accountID, assetID: nil, currency: currency, before: nil, limit: 100,
            search: "", filter: .init(), localeIdentifier: "en_US_POSIX", transactionID: transactionID)
        let selected = order.preferredHistoryItem(in: items)
        return .init(order: order, indexed: selected.map { preparingReceipt(db, item: $0, currency: currency) })
    }

    /// A confirmed same-chain exchange can be fully indexed before the route provider knows its hash.
    /// Match the journal, both accounts and both asset identities to the existing execution projection.
    public func indexedSwapPayout(for order: NativeSwapOrder) async throws -> NativeSwapPayout? {
        guard order.stage == "swap", order.source == order.destination else { return nil }
        return try await pool.read { db in
            guard let payout = try NativeSwapPayout.fetchOne(db, sql: """
                SELECT a.networkID AS network, output.reference, output.symbol, output.decimals, h.received AS amount, t.hash
                FROM signedNativeSwapOrders o
                JOIN transactions t ON t.networkID=o.network AND t.hash=o.hash AND t.state='confirmed'
                JOIN indexedSwapHistoryActivity h ON h.transactionID=t.id AND h.direction='swap' AND h.walletID=o.walletID
                    AND h.accountID=o.accountID AND COALESCE(h.outputAccountID,h.accountID)=COALESCE(o.recipientAccountID,o.accountID)
                JOIN walletAccounts a ON a.id=COALESCE(h.outputAccountID,h.accountID) AND a.walletID=o.walletID AND a.networkID=o.network
                JOIN assets input ON input.id=h.assetID
                JOIN assets output ON output.id=h.outputAssetID AND output.networkID=o.network
                WHERE o.id=? AND o.walletID=? AND h.received IS NOT NULL AND h.received<>'0'
                    AND CASE WHEN o.payReference IS NULL THEN input.symbol=o.pay COLLATE NOCASE ELSE input.reference=o.payReference END
                    AND CASE WHEN o.receiveReference IS NULL THEN output.symbol=o.receive COLLATE NOCASE ELSE output.reference=o.receiveReference END
                """, arguments: [order.id, order.walletID]) else { return nil }
            // The route continues in the provider's units; History and EVM RPC
            // evidence use ledger units. Arc's native USDC uses both 6 and 18.
            guard let expected = order.receiptDetails?.destinationAsset,
                  expected.network == payout.network, expected.reference == payout.reference,
                  expected.decimals != payout.decimals, expected.reference == "native",
                  try String.fetchOne(db, sql: "SELECT family FROM networks WHERE id=?", arguments: [payout.network]) == "evm"
            else { return payout }
            let amount = try HistoryAtomicScale.amount(payout.amount, from: payout.decimals, to: expected.decimals)
            let recipient = try String.fetchOne(db, sql: "SELECT address FROM walletAccounts WHERE id=? AND walletID=?",
                arguments: [order.recipientAccountID ?? order.accountID, order.walletID]) ?? ""
            return NativeSwapPayout(.init(asset: .init(id: payout.network + ":" + payout.reference,
                networkID: payout.network, reference: payout.reference, name: payout.symbol, symbol: payout.symbol,
                decimals: expected.decimals), recipient: recipient, hash: payout.hash, amount: amount))
        }
    }

    public func settleNativeSwap(id: String, outcome: String, payout: NativeSwapPayout? = nil,
                                 failureReason: NativeSwapFailureReason? = nil) async throws {
        guard ["complete", "partial", "refunded", "failed"].contains(outcome) else { throw StoreError.invalidValue("swap outcome") }
        if let payout {
            try Validation.amount(payout.amount)
            guard outcome != "failed", payout.amount != "0", (0...255).contains(payout.decimals),
                  !payout.symbol.isEmpty, !payout.hash.isEmpty else { throw StoreError.invalidValue("swap payout") }
        }
        let payload = try payout.map { try JSONEncoder().encode($0) }
        try await storageWrite { db in
            if let payout { try Self.storeSwapPayoutAsset(payout, db: db) }
            try db.execute(sql: """
                UPDATE nativeSwapOrders SET outcome=?, payout=COALESCE(payout,?), failureReason=?,settledAt=COALESCE(settledAt,?),progress=NULL
                WHERE id=? AND (stage<>'swap' OR ?='failed' OR ? IS NOT NULL) AND
                    (outcome='pending' OR (stage='swap' AND payout IS NULL AND outcome IN ('complete','partial','refunded')))
                """, arguments: [outcome, payload, outcome == "failed" ? failureReason?.rawValue : nil,
                                 Date.now.timeIntervalSince1970, id, outcome, payload])
        }
    }

    private static func hasSwapSignature(_ id: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM sends s LEFT JOIN transactions t ON t.id=s.transactionID
                    WHERE s.id=? AND (s.signedPayload IS NOT NULL OR t.hash IS NOT NULL))
                OR EXISTS (SELECT 1 FROM walletConnectSolanaSubmissions WHERE id=?)
                OR EXISTS (SELECT 1 FROM walletConnectBitcoinSubmissions WHERE id=?)
                OR EXISTS (SELECT 1 FROM walletConnectStellarSubmissions WHERE id=?)
                OR EXISTS (SELECT 1 FROM walletConnectSuiSubmissions WHERE id=?)
                OR EXISTS (SELECT 1 FROM nativeSwapTronSubmissions WHERE id=?)
            """, arguments: [id, id, id, id, id, id]) == true
    }

    public func hasNativeSwapSignature(id: String) async throws -> Bool {
        try await pool.read { try Self.hasSwapSignature(id, in: $0) }
    }

    @discardableResult
    public func discardUnsignedSwap(id: String) async throws -> Bool {
        try await storageWrite { db in
            guard try !Self.hasSwapSignature(id, in: db) else { return false }
            try db.execute(sql: "DELETE FROM nativeSwapOrders WHERE id=?", arguments: [id])
            return true
        }
    }

    public func journalTronSwap(id: String, signed: TronSignedSwap) async throws {
        try signed.validate()
        let bytes = try JSONEncoder().encode(signed)
        try await storageWrite { db in
            guard let address = try String.fetchOne(db, sql: """
                SELECT a.address FROM nativeSwapOrders o JOIN walletAccounts a ON a.id=o.accountID AND a.walletID=o.walletID
                JOIN wallets w ON w.id=o.walletID WHERE o.id=? AND a.networkID='tron' AND w.deletedAt IS NULL
                """, arguments: [id]), address == signed.owner, signed.network == .mainnet else { throw TronSendError.wrongOwner }
            if let existing = try String.fetchOne(db, sql: "SELECT hash FROM nativeSwapTronSubmissions WHERE id=?", arguments: [id]) {
                guard existing == signed.hash else { throw TronSendError.changed }
                return
            }
            try db.execute(sql: "INSERT INTO nativeSwapTronSubmissions VALUES(?,?,?,'signed')", arguments: [id, signed.hash, bytes])
        }
    }

    public func signedTronSwap(id: String) async throws -> TronSignedSwap? {
        try await pool.read { db in
            try Data.fetchOne(db, sql: "SELECT signed FROM nativeSwapTronSubmissions WHERE id=? AND state IN ('signed','submitted','unknown')",
                              arguments: [id]).map { try JSONDecoder().decode(TronSignedSwap.self, from: $0) }
        }
    }

    public func settleTronSwap(id: String, outcome: TronSendReceipt.Outcome) async throws {
        try await storageWrite { db in
            try db.execute(sql: "UPDATE nativeSwapTronSubmissions SET state=? WHERE id=? AND state IN ('signed','submitted','unknown')",
                           arguments: [outcome.rawValue, id])
        }
    }
}
