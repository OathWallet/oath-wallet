import Foundation
import GRDB

/// A wallet-scoped inventory for management, independent of all Home filters.
public struct ManagedAssetsSnapshot: Sendable, Equatable {
    public let walletID: String
    public let networks: [NetworkRecord]
    public let assets: [AssetRecord]
    public let holdings: [Holding]
    public let hiddenAssetIDs: Set<String>

    public var enabledAssetIDs: Set<String> {
        Set(holdings.filter(\.isHomeAsset).map(\.assetID)).subtracting(hiddenAssetIDs)
    }

    public func matchingCount(filter: PortfolioFilter, currency: String, locale: Locale) -> Int {
        filter.applying(to: holdings.filter {
            $0.isHomeListCandidate(hidingUnverified: filter.hidesUnverifiedTokens, hiddenAssetIDs: hiddenAssetIDs)
        }, currency: currency, locale: locale).count
    }
}

extension OathDatabase {
    /// Transaction pickers use the wallet inventory, not Home's visibility,
    /// verification, network, value-range or sorting preferences. Read and rank
    /// on the database reader queue; the UI only publishes the resulting rows.
    public func swapHoldings(walletID: String, currency: String) async throws -> [Holding] {
        try await pool.read { try Self.swapHoldings($0, walletID: walletID, currency: currency) }
    }

    public func observeSwapHoldings(walletID: String, currency: String) -> AsyncThrowingStream<[Holding], Error> {
        // A stable region lets GRDB coalesce work on a reader. Dynamic tracking
        // re-ran this full inventory/history projection on the serialized writer
        // for every balance commit made during a swap.
        stream(observing: Self.portfolioObservationTables + ["bitcoinAddresses", "utxos"]) {
            try Self.swapHoldings($0, walletID: walletID, currency: currency)
        }
    }

    /// Public receiving/change addresses with unspent outputs, scoped to each
    /// Bitcoin account. Quotes must see the same HD address pool as its balance.
    /// This reads indexed addresses without deriving keys on the UI thread.
    public func bitcoinSwapSourceAddresses(walletID: String) async throws -> [String: [String]] {
        try await pool.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT b.accountID, b.address FROM bitcoinAddresses b
                JOIN walletAccounts a ON a.id=b.accountID
                JOIN wallets w ON w.id=a.walletID
                JOIN utxos u ON u.script=b.script AND u.networkID='bitcoin' AND u.spent=0
                WHERE a.walletID=? AND a.networkID='bitcoin' AND w.deletedAt IS NULL
                ORDER BY b.accountID,b.address LIMIT 4001
                """, arguments: [walletID])
            guard rows.count <= 4_000 else { throw StoreError.invalidValue("bitcoinSwapSourceAddresses") }
            var result: [String: [String]] = [:]
            for row in rows { result[row["accountID"], default: []].append(row["address"]) }
            return result
        }
    }

    private static func swapHoldings(_ db: Database, walletID: String, currency: String) throws -> [Holding] {
        guard let wallet = try WalletRecord.fetchOne(db, key: walletID), wallet.deletedAt == nil else { throw StoreError.missingRecord }
        try Validation.currency(currency)
        return AssetOrdering.sorted(try holdings(db, walletID: walletID, currency: currency,
            hidesUnverifiedTokens: false, includeAllAssets: false), by: \.sortKey)
    }

    public func managedAssets(walletID: String, currency: String) async throws -> ManagedAssetsSnapshot {
        try await pool.read { try Self.managedAssets($0, walletID: walletID, currency: currency) }
    }

    public func observeManagedAssets(walletID: String, currency: String) -> AsyncThrowingStream<ManagedAssetsSnapshot, Error> {
        stream { try Self.managedAssets($0, walletID: walletID, currency: currency) }
    }

    private static func managedAssets(_ db: Database, walletID: String, currency: String) throws -> ManagedAssetsSnapshot {
        guard let wallet = try WalletRecord.fetchOne(db, key: walletID), wallet.deletedAt == nil else { throw StoreError.missingRecord }
        try Validation.currency(currency)
        let holdings = try holdings(db, walletID: walletID, currency: currency, hidesUnverifiedTokens: false, includeAllAssets: false)
        let hidden = Set(try String.fetchAll(db, sql: "SELECT assetID FROM hiddenAssets WHERE walletID=?", arguments: [walletID]))
        // Discovery may know an identity before a valid quantity is available.
        // Neither a failed fresh ANKR read nor an unresolved NEAR balance should
        // turn an already discovered asset into a disabled catalog-only row.
        let discovered = try String.fetchAll(db, sql: """
            SELECT h.assetID FROM ankrAssets h JOIN walletAccounts c ON c.id=h.accountID WHERE c.walletID=?
            UNION SELECT h.assetID FROM nearHoldings h JOIN walletAccounts c ON c.id=h.accountID
            WHERE c.walletID=? AND h.assetID IS NOT NULL
            """, arguments: [walletID, walletID])
        let ids = Set(holdings.map(\.assetID)).union(hidden).union(discovered)
        let assets = try AssetRecord.fetchAll(db, sql: """
            SELECT a.* FROM assets a JOIN networks n ON n.id=a.networkID WHERE n.enabled=1
            AND EXISTS(SELECT 1 FROM walletAccounts c WHERE c.walletID=? AND c.networkID=a.networkID)
            ORDER BY a.name COLLATE NOCASE,a.id
            """, arguments: [walletID]).filter { ids.contains($0.id) }
        let networks = try NetworkRecord.fetchAll(db, sql: """
            SELECT * FROM networks WHERE enabled=1 AND id IN (SELECT networkID FROM walletAccounts WHERE walletID=?)
            """, arguments: [walletID])
        return .init(walletID: walletID, networks: networks, assets: assets, holdings: holdings, hiddenAssetIDs: hidden)
    }

    /// Identity, tracking and visibility commit together, or none of them do.
    @discardableResult
    public func enableManagedToken(_ input: AssetRecord, walletID: String, showOnHome: Bool = false) async throws -> AssetRecord {
        try await storageWrite { db in
            let asset: AssetRecord
            if input.reference == "native" {
                // Native coins already have canonical metadata. Selecting one must
                // persist without inventing a balance or modifying that metadata.
                guard let native = try AssetRecord.fetchOne(db, sql: "SELECT * FROM assets WHERE networkID=? AND reference='native'",
                        arguments: [input.networkID]), native.decimals == input.decimals,
                      try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM metadata WHERE key='walletReset')") == false,
                      try Bool.fetchOne(db, sql: """
                        SELECT EXISTS(SELECT 1 FROM walletAccounts c JOIN wallets w ON w.id=c.walletID
                            JOIN networks n ON n.id=c.networkID WHERE w.id=? AND w.deletedAt IS NULL
                            AND c.networkID=? AND n.enabled=1)
                        """, arguments: [walletID, input.networkID]) == true else { throw StoreError.missingRecord }
                asset = native
                try db.execute(sql: """
                    INSERT OR IGNORE INTO trackedAssets(accountID,assetID,networkID,addedAt)
                        SELECT id,?,networkID,? FROM walletAccounts WHERE walletID=? AND networkID=?
                    """, arguments: [asset.id, Date().timeIntervalSince1970, walletID, asset.networkID])
            } else {
                asset = try Self.trackAsset(input, walletID: walletID, db: db)
            }
            if showOnHome {
                try db.execute(sql: """
                    UPDATE trackedAssets SET showOnHome=1 WHERE assetID=? AND showOnHome=0
                    AND accountID IN (SELECT id FROM walletAccounts WHERE walletID=? AND networkID=?)
                    """, arguments: [asset.id, walletID, asset.networkID])
            }
            try db.execute(sql: "DELETE FROM hiddenAssets WHERE walletID=? AND assetID=?", arguments: [walletID, asset.id])
            return asset
        }
    }
}
