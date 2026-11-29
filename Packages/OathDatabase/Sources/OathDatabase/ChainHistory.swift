import Foundation
import GRDB

/// Historical assets remain readable even when they have no current balance.
public struct ChainHistoryItem: Sendable, Equatable, Identifiable {
    public let entry: HistoryEntry
    public let holding: Holding
    public var outputHolding: Holding? = nil
    public var receivedAtomic: String? = nil
    public var bridgeProtocol: String? = nil
    public var routeOutcome: String? = nil
    public var outputTransactionID: String? = nil
    public var outputTransactionHash: String? = nil
    public var id: String { entry.id }

    public init(entry: HistoryEntry, holding: Holding) {
        self.entry = entry
        self.holding = holding
    }


}

extension OathDatabase {
    // Views expand to their source tables. Include conditional receipt reads even
    // when the initial page is empty or contains no self-transfers.
    static let historyObservationTables = [
        "walletSwapHistoryActivity", "solanaBridgeReceipts", "transactions", "walletAccounts", "assets", "networks",
        "transactionEvidence", "prices", "exchangeRates", "settings", "solanaActivity",
        "solanaReceiveAddresses", "transfers", "transactionParticipants", "evmHistorySwaps",
        "indexedEVMEvents", "suiTransactions", "sends", "solanaTransactions", "stellarEvents",
        "xrplTransactions", "aptosTransactions", "nativeSwapOrders", "nativeSwapRoutes", "nativeSwapTronSubmissions",
        "walletConnectSolanaSubmissions", "walletConnectBitcoinSubmissions", "walletConnectStellarSubmissions", "walletConnectSuiSubmissions"
    ]

    public func chainHistory(walletID: String, networkID: String? = nil,
                             accountID: String? = nil, assetID: String? = nil, currency: String,
                             before: HistoryCursor? = nil, limit: Int = 50, search: String = "", filter: HistoryFilter = .init(),
                             localeIdentifier: String = Locale.autoupdatingCurrent.identifier, homeScope: Bool = false) async throws -> [ChainHistoryItem] {
        try await pool.read {
            try Self.readChainHistory($0, walletID: walletID, networkID: networkID, accountID: accountID, assetID: assetID, currency: currency,
                                      before: before, limit: Self.pageSize(limit), search: search, filter: filter, localeIdentifier: localeIdentifier, homeScope: homeScope)
        }
    }

    /// Grow the visible window without losing live updates to earlier pages.
    public func observeChainHistory(walletID: String, networkID: String? = nil,
                                    accountID: String? = nil, assetID: String? = nil, currency: String,
                                    limit: Int = 51, search: String = "", filter: HistoryFilter = .init(),
                                    localeIdentifier: String = Locale.autoupdatingCurrent.identifier, homeScope: Bool = false) -> AsyncThrowingStream<[ChainHistoryItem], Error> {
        stream(observing: Self.historyObservationTables) {
            try Self.readChainHistory($0, walletID: walletID, networkID: networkID, accountID: accountID, assetID: assetID, currency: currency,
                                      before: nil, limit: max(1, limit), search: search, filter: filter, localeIdentifier: localeIdentifier, homeScope: homeScope)
        }
    }

    private static let selectedOwner = """
        (a.networkID<>'solana' OR EXISTS (SELECT 1 FROM solanaActivity sa WHERE sa.activityID=a.id
            AND sa.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=a.accountID AND isSelected=1),owner.address))
            OR EXISTS(SELECT 1 FROM signedNativeSwapOrders o WHERE a.id='exchange:'||COALESCE(o.routeID,o.id)
                AND o.accountID=a.accountID AND o.solanaOwner=COALESCE(
                    (SELECT address FROM solanaReceiveAddresses WHERE accountID=a.accountID AND isSelected=1),owner.address)))
        """

    /// Count transaction identities across the active History scope, independently of its filters and pages.
    public func observeHomePendingTransactionCount(walletID: String) -> AsyncThrowingStream<Int, Error> {
        stream(observing: ["visibleActivity", "transactions", "transactionEvidence", "bitcoinHistory",
                           "wallets", "walletAccounts", "networks", "settings", "solanaActivity", "solanaReceiveAddresses"]) { db in
            var owners = """
                SELECT a.id,a.networkID,a.address FROM walletAccounts a JOIN wallets w ON w.id=a.walletID
                WHERE w.id=? AND w.deletedAt IS NULL
                """
            var arguments: StatementArguments = [walletID]
            if let ids = try Self.homeAccountIDs(db, walletID: walletID) {
                owners += " AND a.id IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"
                arguments += StatementArguments(ids.sorted())
            }
            arguments += [walletID]
            // Start with pending transactions and unconfirmed UTXOs. A UTXO can arrive before its
            // decoded activity, and its block height can confirm it before the activity is updated.
            return try Int.fetchOne(db, sql: """
                WITH owners AS (\(owners)), pending(networkID,hash) AS (
                    SELECT t.networkID,t.hash FROM transactions t
                    WHERE t.state='pending' AND EXISTS (
                        SELECT 1 FROM visibleActivity a JOIN owners owner ON owner.id=a.accountID
                        LEFT JOIN transactionEvidence e ON e.accountID=a.accountID AND e.transactionID=t.id
                        WHERE a.transactionID=t.id AND a.walletID=?
                        AND COALESCE(e.outcome,t.state)='pending' AND \(Self.selectedOwner))
                    UNION
                    SELECT owner.networkID,h.txid FROM owners owner JOIN bitcoinHistory h ON h.accountID=owner.id
                    LEFT JOIN transactions t ON t.networkID=owner.networkID AND t.hash=h.txid
                    LEFT JOIN transactionEvidence e ON e.accountID=owner.id AND e.transactionID=t.id
                    WHERE h.height<=0 AND COALESCE(e.outcome,t.state,'pending')='pending'
                )
                SELECT COUNT(*) FROM pending p WHERE NOT EXISTS (
                    SELECT 1 FROM owners owner JOIN bitcoinHistory h ON h.accountID=owner.id
                    WHERE owner.networkID=p.networkID AND h.txid=p.hash AND h.height>0)
                """, arguments: arguments) ?? 0
        }
    }

    static func readChainHistory(_ db: Database, walletID: String, networkID: String?,
                                         accountID: String?, assetID: String?, currency: String,
                                         before: HistoryCursor?, limit: Int, search: String, filter: HistoryFilter,
                                         localeIdentifier: String, transactionID: String? = nil, homeScope: Bool = false) throws -> [ChainHistoryItem] {
        guard filter.isValid else { throw StoreError.invalidValue("history filter") }
        let scopeIDs = homeScope ? try homeAccountIDs(db, walletID: walletID) : nil
        var source = "walletSwapHistoryActivity"
        var sourceArguments: StatementArguments = []
        if networkID == nil, accountID == nil, assetID == nil, transactionID == nil,
           search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, filter == HistoryFilter() {
            // Home keeps this first page ready during balance refresh. Apply
            // visibility, account ownership and pagination before enriching rows
            // with current quotes. Otherwise every price commit joins/prices the
            // entire wallet history just to retain the newest 51 entries.
            var page = """
                SELECT a.* FROM walletSwapHistoryActivity a WHERE a.walletID=?
                AND EXISTS (SELECT 1 FROM walletAccounts owner WHERE owner.id=a.accountID
                    AND owner.walletID=? AND \(selectedOwner)
                """
            sourceArguments = [walletID, walletID]
            if let scopeIDs {
                let marks = Array(repeating: "?", count: scopeIDs.count).joined(separator: ",")
                page += " AND (owner.id IN (\(marks)) OR a.outputAccountID IN (\(marks)))"
                sourceArguments += StatementArguments(scopeIDs.sorted() + scopeIDs.sorted())
            }
            page += ")"
            if let before {
                page += " AND (a.sortTimestamp,a.id) < (?,?)"
                sourceArguments += [before.timestamp, before.id]
            }
            page += " ORDER BY a.sortTimestamp DESC,a.id DESC LIMIT ?"
            sourceArguments += [limit]
            source = "(" + page + ")"
        }
        var sql = """
            SELECT a.id,a.accountID,a.networkID,a.transactionID,a.assetID,a.direction,
                   a.amountAtomic,a.counterparty,a.sortTimestamp AS timestamp,a.outputAssetID,a.received,a.outputAccountID,a.outputTransactionID,a.bridgeProtocol,a.routeOutcome,a.outputOwner,
                   COALESCE(a.reportedOutputHash,(SELECT hash FROM transactions WHERE id=a.outputTransactionID)) AS outputHash,
                   \(historyState) AS state,t.hash,
                   s.reference,s.name,s.symbol,s.decimals,
                   CASE WHEN s.reference='native' THEN COALESCE(s.logo,n.logo) ELSE s.logo END AS logo,COALESCE((SELECT owner FROM solanaActivity WHERE activityID=a.id),owner.address) AS address,
                   p.value AS usdPrice,p.observedAt AS priceObservedAt,p.source AS priceSource
            FROM \(source) a JOIN transactions t ON t.id=a.transactionID
            JOIN walletAccounts owner ON owner.id=a.accountID
            JOIN assets s ON s.id=a.assetID
            JOIN networks n ON n.id=a.networkID
            LEFT JOIN assets output ON output.id=a.outputAssetID
            LEFT JOIN transactionEvidence e ON e.accountID=a.accountID AND e.transactionID=a.transactionID
            LEFT JOIN prices p ON p.assetID=a.assetID AND p.currency='USD'
                AND p.observedAt=(SELECT observedAt FROM prices WHERE assetID=a.assetID AND currency='USD' AND \(PriceRecord.currentSourcePredicate) ORDER BY \(PriceRecord.preferredOrder) LIMIT 1)
            WHERE a.walletID=? AND owner.walletID=?
            """
        sql += " AND " + selectedOwner
        var args = sourceArguments + [walletID, walletID]
        if let ids = scopeIDs {
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND (owner.id IN (\(marks)) OR a.outputAccountID IN (\(marks)))"
            args += StatementArguments(ids.sorted() + ids.sorted())
        }
        let rate = try Self.exchangeRates(db)?.rate(for: currency) ?? (currency == "USD" ? 1 : nil)
        if let networkID {
            sql += " AND (a.networkID=? OR a.outputNetworkID=? OR " + historyMember("ht.networkID=?") + ")"
            args += [networkID, networkID, networkID]
        }
        // Asset View All keeps exactly the preview's account and asset scope,
        // including when searching, paging, and observing background updates.
        if let transactionID {
            sql += " AND (a.transactionID=? OR a.outputTransactionID=? OR " + historyMember("hm.transactionID=?") + ")"
            args += [transactionID, transactionID, transactionID]
        }
        if let accountID {
            sql += " AND (a.accountID=? OR a.outputAccountID=? OR " + historyMember("hm.accountID=?") + ")"
            args += [accountID, accountID, accountID]
        }
        if let assetID {
            sql += " AND (a.assetID=? OR a.outputAssetID=? OR " + historyMember("hm.assetID=?") + ")"
            args += [assetID, assetID, assetID]
        }
        func selected(_ values: [String], column: String) {
            guard !values.isEmpty else { return }
            sql += " AND \(column) IN (\(Array(repeating: "?", count: values.count).joined(separator: ",")))"
            args += StatementArguments(values.sorted())
        }
        if !filter.networkIDs.isEmpty {
            let ids = filter.networkIDs.sorted(), marks = Array(repeating: "?", count: filter.networkIDs.count).joined(separator: ",")
            sql += " AND (a.networkID IN (\(marks)) OR a.outputNetworkID IN (\(marks)))"
            args += StatementArguments(ids + ids)
        }
        if !filter.assetIDs.isEmpty {
            let ids = filter.assetIDs.sorted()
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND (a.assetID IN (\(marks)) OR a.outputAssetID IN (\(marks)))"
            args += StatementArguments(ids + ids)
        }
        var directions = filter.directions.map(\.rawValue)
        if filter.directions.contains(.swap) { directions += ["bridge", "bridgeOutgoing", "bridgeIncoming"] }
        selected(directions, column: "a.direction")
        selected(filter.statuses.map(\.rawValue), column: historyState)
        if let start = filter.startDate {
            sql += " AND a.sortTimestamp>=?"
            args += [start.timeIntervalSince1970]
        }
        if let end = filter.endDate {
            sql += " AND a.sortTimestamp<? AND a.sortTimestamp>0"
            args += [end.timeIntervalSince1970]
        }
        if filter.minimumAmount != nil || filter.maximumAmount != nil {
            func amountPredicate(_ atomic: String, _ decimals: String) -> String {
                let predicate = "oath_history_amount_in_range(\(atomic),\(decimals),?,?)"
                args += [filter.minimumAmount, filter.maximumAmount]
                return "(" + predicate + ")"
            }
            let sent = amountPredicate("a.amountAtomic", "s.decimals")
            let received = amountPredicate("a.received", "output.decimals")
            sql += " AND (\(sent) OR (a.outputAssetID IS NOT NULL AND \(received)))"
        }
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Search the entire wallet/chain BEFORE LIMIT. Transfers include all
            // senders/recipients, not only the representative counterparty.
            sql += "\n" + """
                AND oath_history_matches(
                    s.name || ' ' || s.symbol || ' ' || s.reference || ' ' || COALESCE(output.name || ' ' || output.symbol || ' ' || output.reference,'') || ' ' || n.name || ' ' || a.networkID || ' ' || COALESCE(a.outputNetworkID,'') || ' ' || COALESCE((SELECT name FROM networks WHERE id=a.outputNetworkID),'') || ' ' ||
                    t.hash || ' ' || COALESCE(a.reportedOutputHash,(SELECT hash FROM transactions WHERE id=a.outputTransactionID),'') || ' ' || a.direction || ' ' || \(historyState) || ' ' ||
                    COALESCE((SELECT group_concat(ht.hash,' ') FROM nativeSwapHistoryMembers hm JOIN transactions ht ON ht.id=hm.transactionID
                        WHERE a.id='exchange:'||hm.groupID AND hm.walletID=a.walletID),'') || ' ' ||
                    COALESCE(a.counterparty,'') || ' ' || owner.address || ' ' ||
                    COALESCE((SELECT owner FROM solanaActivity WHERE activityID=a.id),'') || ' ' ||
                    COALESCE((SELECT group_concat(fromAddress || ' ' || toAddress,' ') FROM transfers tr
                              WHERE tr.transactionID=a.transactionID AND tr.assetID=a.assetID),'') || ' ' ||
                    COALESCE((SELECT group_concat(address,' ') FROM transactionParticipants tp
                              WHERE tp.accountID=a.accountID AND tp.transactionID=a.transactionID),''),
                    a.amountAtomic,s.decimals,p.value,?,?,?,?)
                """
            args += [rate.map { NSDecimalNumber(decimal: $0).stringValue }, currency, localeIdentifier, search]
        }
        if let before {
            sql += " AND (a.sortTimestamp,a.id) < (?,?)"
            args += [before.timestamp, before.id]
        }
        sql += " ORDER BY a.sortTimestamp DESC,a.id DESC LIMIT ?"
        args += [limit]
        // Live price/history commits reuse the same query shape. Keep the
        // prepared statement on its reader connection, with fresh bindings and
        // a fresh database snapshot on every fetch (never cache transaction rows).
        let items = try Row.fetchAll(db, SQLRequest<Row>(sql: sql, arguments: args, cached: true)).map { row in
            let entry = try Self.projectSelfTransferFee(HistoryEntry(row: row), db: db)
            let holding = Holding(accountID: entry.accountID, networkID: entry.networkID, address: row["address"],
                assetID: entry.assetID, reference: row["reference"], name: row["name"], symbol: row["symbol"],
                decimals: row["decimals"], logo: row["logo"], amountAtomic: nil, balanceObservedAt: nil,
                usdPrice: row["usdPrice"], exchangeRate: rate.map { NSDecimalNumber(decimal: $0).stringValue },
                priceObservedAt: row["priceObservedAt"], priceSource: row["priceSource"], transactionCount: 0)
            var item = ChainHistoryItem(entry: entry, holding: holding)
            item.bridgeProtocol = row["bridgeProtocol"]
            item.routeOutcome = row["routeOutcome"]
            item.outputTransactionID = row["outputTransactionID"]
            item.outputTransactionHash = row["outputHash"]
            if let outputID: String = row["outputAssetID"] {
                item.outputHolding = try Self.historyHolding(db, accountID: row["outputAccountID"] ?? entry.accountID, assetID: outputID, currency: currency, address: row["outputOwner"])
                item.receivedAtomic = row["received"]
            }
            return item
        }
        return items
    }

    private static func historyMember(_ predicate: String) -> String {
        "EXISTS(SELECT 1 FROM nativeSwapHistoryMembers hm JOIN transactions ht ON ht.id=hm.transactionID WHERE a.id='exchange:'||hm.groupID AND hm.walletID=a.walletID AND (" + predicate + "))"
    }

    private static let historyState = """
        CASE WHEN a.routeOutcome IN ('complete','partial','refunded') THEN 'confirmed'
             WHEN a.routeOutcome IS NOT NULL THEN a.routeOutcome ELSE COALESCE(e.outcome,t.state) END
        """

    static func historyHolding(_ db: Database, accountID: String, assetID: String, currency: String, address: String? = nil) throws -> Holding? {
        guard let asset = try AssetRecord.fetchOne(db, key: assetID), let account = try AccountRecord.fetchOne(db,key: accountID) else { return nil }
        let row = try Row.fetchOne(db, sql: "SELECT value,observedAt,source FROM prices WHERE assetID=? AND currency='USD' AND \(PriceRecord.currentSourcePredicate) ORDER BY \(PriceRecord.preferredOrder) LIMIT 1", arguments: [assetID])
        let rate = try exchangeRates(db)?.rate(for: currency) ?? (currency == "USD" ? 1 : nil)
        return Holding(accountID: accountID, networkID: asset.networkID, address: address ?? account.address,
            assetID: assetID, reference: asset.reference, name: asset.name, symbol: asset.symbol, decimals: asset.decimals,
            logo: asset.logo, amountAtomic: nil, balanceObservedAt: nil, usdPrice: row?["value"],
            exchangeRate: rate.map { NSDecimalNumber(decimal: $0).stringValue }, priceObservedAt: row?["observedAt"],
            priceSource: row?["source"], transactionCount: 0)
    }
}
