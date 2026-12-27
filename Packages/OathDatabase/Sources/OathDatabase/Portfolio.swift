import Foundation
import GRDB
import OathBitcoin

public struct Holding: Decodable, FetchableRecord, Sendable, Equatable, Identifiable {
    public var id: String { "\(accountID.count):\(accountID)\(assetID)" }
    public let accountID: String
    public let networkID: String
    public let address: String
    public let assetID: String
    public let reference: String
    public let name: String
    public let symbol: String
    public let decimals: Int
    public let logo: String?
    public let amountAtomic: String?
    public let balanceObservedAt: Double?
    public let usdPrice: String?
    public let exchangeRate: String?
    public let priceObservedAt: Double?
    public let priceSource: String?
    public let transactionCount: Int
    /// Home presentation only; tracking never supplies verification evidence.
    public var homeVerified: Bool? = nil
    public var isVerifiedForHome: Bool { reference == "native" || homeVerified == true }
    /// Explicit wallet/account selection, separate from provider discovery and verification.
    public var homeTracked: Bool? = nil
    /// Explicit Add token preference. This is a display choice, independent of verification.
    public private(set) var explicitlyAddedToHome: Bool? = nil
    public func isHomeListCandidate(hidingUnverified: Bool, hiddenAssetIDs: Set<String>) -> Bool {
        isHomeAsset && !hiddenAssetIDs.contains(assetID) && passesVerificationFilter(hidingUnverified)
    }

    fileprivate func passesVerificationFilter(_ hidingUnverified: Bool) -> Bool {
        !hidingUnverified || isVerifiedForHome || explicitlyAddedToHome == true
    }
    public var isHomeAsset: Bool {
        if homeTracked == true || transactionCount > 0 || pendingTransactionCount > 0 { return true }
        return hasPositiveBalance
    }

    fileprivate var hasPositiveBalance: Bool {
        guard let amountAtomic, !amountAtomic.isEmpty,
              amountAtomic.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        // Preserve even one atomic unit, including assets without a fiat quote.
        return amountAtomic.utf8.contains { $0 != 48 }
    }

    // Optional for older cached projections; live portfolio queries always supply a count.
    var pendingTransactionCountValue: Int? = nil
    public var pendingTransactionCount: Int { pendingTransactionCountValue ?? 0 }
    /// Presentation only, never decoded from storage or used to prepare a send.
    /// Catalog navigation must not wait for metadata or create a fake balance.
    public private(set) var isCatalogPreview = false

    private enum CodingKeys: String, CodingKey {
        case homeVerified, homeTracked, explicitlyAddedToHome
        case pendingTransactionCountValue = "pendingTransactionCount"
        case accountID, networkID, address, assetID, reference, name, symbol, decimals, logo
        case amountAtomic, balanceObservedAt, usdPrice, exchangeRate, priceObservedAt, priceSource, transactionCount
    }

    public static func catalogPreview(account: AccountRecord, address: String, assetID: String,
                                      reference: String, name: String, symbol: String, logo: String?) -> Holding {
        // Zero is a display-only scale for an absent amount, not token metadata.
        // Only a real database holding may supply units to a transaction.
        Holding(accountID: account.id, networkID: account.networkID, address: address,
                assetID: assetID, reference: reference, name: name, symbol: symbol, decimals: 0, logo: logo,
                amountAtomic: nil, balanceObservedAt: nil, usdPrice: nil, exchangeRate: nil,
                priceObservedAt: nil, priceSource: nil, transactionCount: 0, isCatalogPreview: true)
    }

    /// Retains an open asset's identity when a receive-path change removes it
    /// from the active portfolio. Old-address quantities must never leak into
    /// the new address's detail screen while its first inventory is loading.
    public func withoutBalance(address: String) -> Holding {
        Holding(accountID: accountID, networkID: networkID, address: address, assetID: assetID,
                reference: reference, name: name, symbol: symbol, decimals: decimals, logo: logo,
                amountAtomic: nil, balanceObservedAt: nil, usdPrice: usdPrice, exchangeRate: exchangeRate,
                priceObservedAt: priceObservedAt, priceSource: priceSource, transactionCount: 0, homeVerified: homeVerified,
                homeTracked: homeTracked, explicitlyAddedToHome: explicitlyAddedToHome,
                isCatalogPreview: isCatalogPreview)
    }

    public var sortKey: AssetSortKey {
        AssetSortKey(balanceUSD: usdDisplayValue, transactionCount: transactionCount, name: name,
                     identity: networkID + ":" + reference + ":" + accountID)
    }

    /// The same network registry drives display balances and spending rules.
    /// New Bitcoin-family native assets must not silently display a hardcoded zero.
    public var usesUTXOLedger: Bool { reference == "native" && UTXONetwork(rawValue: networkID) != nil }

    /// Unit price in the snapshot's display currency, derived from USD.
    public var price: String? {
        guard let usdPrice, let exchangeRate,
              let usd = Decimal(string: usdPrice, locale: Locale(identifier: "en_US_POSIX")),
              let rate = Decimal(string: exchangeRate, locale: Locale(identifier: "en_US_POSIX")),
              let result = FiatConversion.multiply(usd, rate) else { return nil }
        return NSDecimalNumber(decimal: result).stringValue
    }

    /// Display calculations only. Signing and balances retain exact atomic strings.
    public var nativeDisplayValue: Decimal? {
        guard let amountAtomic, let amount = try? AtomicAmount(amountAtomic),
              let units = try? amount.units(decimals: decimals) else { return nil }
        return Decimal(string: units, locale: Locale(identifier: "en_US_POSIX"))
    }
    public var usdDisplayValue: Decimal? {
        guard let quantity = nativeDisplayValue else { return nil }
        if quantity == 0 { return 0 }
        guard let usdPrice, let usd = Decimal(string: usdPrice, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return FiatConversion.multiply(quantity, usd)
    }
    public var fiatDisplayValue: Decimal? {
        fiatDisplayValue(fromUSD: usdDisplayValue)
    }

    fileprivate func fiatDisplayValue(fromUSD usdValue: Decimal?) -> Decimal? {
        guard let usdValue else { return nil }
        if usdValue == 0 { return 0 }
        guard let exchangeRate, let rate = Decimal(string: exchangeRate, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return FiatConversion.multiply(usdValue, rate)
    }
}

public struct WalletSnapshot: Sendable, Equatable {
    public private(set) var wallet: WalletRecord

    public mutating func applyCustomization(from record: WalletRecord) {
        guard wallet.id == record.id, wallet.vaultReference == record.vaultReference else { return }
        wallet.name = record.name
        wallet.confirmedName = record.confirmedName
        wallet.colorHex = record.colorHex
        wallet.needsCustomization = record.needsCustomization
    }
    public let accounts: [AccountRecord]
    public let networks: [NetworkRecord]
    public let holdings: [Holding]
    public let settings: [String: String]
    public let assetFilter: PortfolioFilter
    public let currency: String
    public let totalFiat: Decimal
    public let valuationComplete: Bool
    public let accountSync: [AnkrSyncRecord]
    public var hiddenAssetIDs: Set<String> = []

    /// Visibility changes valuation, never the underlying quantities needed for
    /// asset management, recovery, synchronization or transaction preparation.
    public var valuationHoldings: [Holding] {
        holdings.filter { !hiddenAssetIDs.contains($0.assetID) }
    }

    public var displayExchangeRate: Decimal? {
        if currency == "USD" { return 1 }
        return holdings.lazy.compactMap { $0.exchangeRate.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } }.first
    }
}

public struct WalletValuation: Sendable, Equatable, Identifiable {
    public let id: String
    public let currency: String
    public let totalFiat: Decimal
    public let valuationComplete: Bool
    /// Only asset metadata is needed to draw the three leading holdings.
    public let topAssets: [AssetRecord]

    public init(snapshot: WalletSnapshot) {
        id = snapshot.wallet.id
        currency = snapshot.currency
        totalFiat = snapshot.totalFiat
        valuationComplete = snapshot.valuationComplete
        // Home snapshots are already ordered by value. Avoid repricing the
        // selected wallet on the main actor as the sidebar opens.
        var assets: [AssetRecord] = []
        for holding in snapshot.holdings where !snapshot.hiddenAssetIDs.contains(holding.assetID) {
            guard holding.hasPositiveBalance, holding.passesVerificationFilter(snapshot.assetFilter.hidesUnverifiedTokens),
                  !assets.contains(where: { $0.id == holding.assetID }) else { continue }
            assets.append(Self.metadata(holding))
            if assets.count == 3 { break }
        }
        topAssets = assets
    }

    init(id: String, currency: String, holdings: [Holding], hiddenAssetIDs: Set<String>, listFilter: PortfolioFilter? = nil) {
        self.id = id; self.currency = currency
        var total: Decimal = 0
        var complete = true
        var best: [(key: AssetSortKey, holding: Holding)] = []
        for holding in holdings where !hiddenAssetIDs.contains(holding.assetID) {
            let usd = holding.usdDisplayValue
            if let value = holding.fiatDisplayValue(fromUSD: usd) { total += value }
            else if holding.amountAtomic != "0" { complete = false }

            // Wallet list reads omit activity and ordering. Reuse the value
            // above and keep only three candidates, even for large portfolios.
            guard let listFilter, holding.hasPositiveBalance,
                  holding.passesVerificationFilter(listFilter.hidesUnverifiedTokens) else { continue }
            let key = AssetSortKey(balanceUSD: usd, name: holding.name, identity: holding.assetID)
            let index = best.firstIndex { key < $0.key } ?? best.count
            guard index < 3 else { continue }
            if let old = best.firstIndex(where: { $0.holding.assetID == holding.assetID }) {
                guard index <= old else { continue }
                best.remove(at: old)
            }
            best.insert((key, holding), at: index)
            if best.count > 3 { best.removeLast() }
        }
        totalFiat = total.isNaN ? 0 : total
        valuationComplete = complete && !total.isNaN
        topAssets = best.map { Self.metadata($0.holding) }
    }

    private static func metadata(_ asset: Holding) -> AssetRecord {
        AssetRecord(id: asset.assetID, networkID: asset.networkID, reference: asset.reference,
                    name: asset.name, symbol: asset.symbol, decimals: asset.decimals, logo: asset.logo)
    }
}

extension OathDatabase {
    // Full tables (and expanded views), not first-read row IDs: newly imported
    // accounts, new assets and wallet switches must continue to invalidate reads.
    static let portfolioObservationTables = [
        "wallets", "walletAccounts", "networks", "assets", "settings", "walletPortfolioFilters",
        "hiddenAssets", "balances", "trackedAssets", "prices", "exchangeRates", "ankrSync", "ankrAssets",
        "solanaHoldings", "solanaReceiveAddresses", "solanaActivity", "tronHoldings", "tonHoldings",
        "aptosHoldings", "suiHoldings", "nearHoldings", "xrplHoldings", "polkadotHoldings", "stellarHoldings",
        "arcHoldings", "robinhoodHoldings", "hyperevmHoldings", "indexedEVMHoldings", "tokenHistoryTrust",
        "visibleActivity", "transactions", "transactionEvidence", "bitcoinHistory"
    ]
    static let valuationObservationTables = portfolioObservationTables.filter {
        !["ankrSync", "visibleActivity", "transactions", "transactionEvidence", "bitcoinHistory", "solanaActivity"].contains($0)
    }

    public func walletValuations(walletIDs: Set<String>, currency: String) async throws -> [WalletValuation] {
        try await pool.read { try Self.walletValuations($0, walletIDs: walletIDs, currency: currency) }
    }

    /// One consistent database read, off the main thread. Callers observe only
    /// while the wallet list is visible, and supply vault-authorized membership.
    public func observeWalletValuations(walletIDs: Set<String>, currency: String) -> AsyncThrowingStream<[WalletValuation], Error> {
        stream(observing: Self.valuationObservationTables) { try Self.walletValuations($0, walletIDs: walletIDs, currency: currency) }
    }

    public func observeWalletAndAccountValuations(walletIDs: Set<String>, currency: String) -> AsyncThrowingStream<[WalletValuation], Error> {
        stream(observing: Self.valuationObservationTables) {
            try Self.walletValuations($0, walletIDs: walletIDs, currency: currency, includeAccounts: true)
        }
    }

    private static func walletValuations(_ db: Database, walletIDs: Set<String>, currency: String,
                                        includeAccounts: Bool = false) throws -> [WalletValuation] {
        guard !walletIDs.isEmpty else { return [] }
        let ids = try String.fetchAll(db, sql: "SELECT id FROM wallets WHERE deletedAt IS NULL ORDER BY sortOrder, createdAt, id")
        let settings = try settings(db)
        let quoteCurrency = settings["currency"] ?? currency
        try Validation.currency(quoteCurrency)
        let networks = try NetworkRecord.fetchAll(db, sql: "SELECT * FROM networks WHERE enabled=1")
        return try ids.filter { walletIDs.contains($0) }.flatMap { id -> [WalletValuation] in
            let filter = try portfolioFilter(db, walletID: id)
            let hidden = try hiddenAssetIDs(db, walletID: id)
            let accounts = try accounts(db, walletID: id)
            let originalIDs = Set(WalletSnapshot.originalAccounts(accounts, networks: networks,
                settings: settings, walletID: id).map(\.id))
            // Read holdings once per wallet, then group in memory. No per-account
            // portfolio reads, activity counts or catalog expansion during scrolling.
            let rows = try holdings(db, walletID: id, currency: quoteCurrency,
                hidesUnverifiedTokens: filter.hidesUnverifiedTokens, includeAllAssets: false, includeActivity: false)
            var result = [WalletValuation(id: id, currency: quoteCurrency,
                holdings: rows.filter { originalIDs.contains($0.accountID) }, hiddenAssetIDs: hidden, listFilter: filter)]
            if includeAccounts {
                let byAccount = Dictionary(grouping: rows, by: \.accountID)
                for family in HDAccountFamily.allCases {
                    let ids = Set(networks.filter { family.contains($0) }.map(\.id))
                    for group in EVMAccountGroup.grouped(accounts, networks: ids) {
                        let key = HomeAccountSelection(family: family, path: group.path).balanceID(walletID: id)
                        result.append(WalletValuation(id: key, currency: quoteCurrency,
                            holdings: group.accounts.flatMap { byAccount[$0.id] ?? [] }, hiddenAssetIDs: hidden, listFilter: filter))
                    }
                }
            }
            return result
        }
    }

    /// Reads the public identity and account metadata together, without valuing the portfolio.
    public func walletProfileRecords(walletID: String) async throws -> (wallet: WalletRecord, accounts: [AccountRecord], networks: [NetworkRecord]) {
        try await pool.read { db in
            guard let wallet = try WalletRecord.fetchOne(db, key: walletID) else { throw StoreError.missingRecord }
            return (wallet, try Self.accounts(db, walletID: walletID),
                    try Self.walletNetworks(db, walletID: walletID, includeDisabled: false))
        }
    }

    private static func walletNetworks(_ db: Database, walletID: String, includeDisabled: Bool) throws -> [NetworkRecord] {
        try NetworkRecord.fetchAll(db, sql: """
            SELECT * FROM networks WHERE id IN (SELECT networkID FROM walletAccounts WHERE walletID=?)
            AND (enabled=1 OR ?)
            """, arguments: [walletID, includeDisabled])
    }

    public func snapshot(walletID: String, currency: String) async throws -> WalletSnapshot {
        try await pool.read { try Self.snapshot($0, walletID: walletID, currency: currency) }
    }
    public func observeWallet(walletID: String, currency: String) -> AsyncThrowingStream<WalletSnapshot, Error> {
        stream(observing: Self.portfolioObservationTables) { try Self.snapshot($0, walletID: walletID, currency: currency) }
    }
    /// A send sheet can outlive the wallet that opened it. Keep observing its
    /// identity through removal and restoration, in the same read as its holdings.
    public func observeActiveWallet(walletID: String, currency: String) -> AsyncThrowingStream<WalletSnapshot?, Error> {
        stream(observing: Self.portfolioObservationTables) { db in
            guard let wallet = try WalletRecord.fetchOne(db, key: walletID), wallet.deletedAt == nil else { return nil }
            return try Self.snapshot(db, wallet: wallet, currency: currency, includeAllAssets: false)
        }
    }
    static func snapshot(_ db: Database, walletID: String, currency: String, includeAllAssets: Bool = false) throws -> WalletSnapshot {
        guard let wallet = try WalletRecord.fetchOne(db, key: walletID) else { throw StoreError.missingRecord }
        return try snapshot(db, wallet: wallet, currency: currency, includeAllAssets: includeAllAssets)
    }
    static func snapshot(_ db: Database, wallet: WalletRecord, currency: String, includeAllAssets: Bool) throws -> WalletSnapshot {
        let walletID = wallet.id
        let settings = try settings(db)
        let assetFilter = try portfolioFilter(db, walletID: walletID)
        let quoteCurrency = settings["currency"] ?? currency
        try Validation.currency(quoteCurrency)
        let rows = try holdings(db, walletID: walletID, currency: quoteCurrency,
                                hidesUnverifiedTokens: includeAllAssets ? false : assetFilter.hidesUnverifiedTokens,
                                includeAllAssets: includeAllAssets)
        let holdings = AssetOrdering.sorted(rows, by: \.sortKey)
        let hidden = try hiddenAssetIDs(db, walletID: walletID)
        let valuation = WalletValuation(id: walletID, currency: quoteCurrency, holdings: holdings, hiddenAssetIDs: hidden)
        let networkRows = try walletNetworks(db, walletID: walletID, includeDisabled: includeAllAssets)
        let order = PortfolioAssetOrder(holdings)
        let networks = AssetOrdering.sorted(networkRows) { order.key(networkID: $0.id, name: $0.name) }
        let accountSync = try AnkrSyncRecord.fetchAll(db, sql: """
            SELECT s.* FROM ankrSync s JOIN walletAccounts a ON a.id=s.accountID WHERE a.walletID=? AND a.networkID<>'story' ORDER BY s.accountID,s.stream
            """, arguments: [walletID])
        return WalletSnapshot(wallet: wallet, accounts: try accounts(db, walletID: walletID), networks: networks,
                              holdings: holdings, settings: settings, assetFilter: assetFilter, currency: quoteCurrency,
                              totalFiat: valuation.totalFiat, valuationComplete: valuation.valuationComplete, accountSync: accountSync,
                              hiddenAssetIDs: hidden)
    }
    /// Shared holdings query for portfolio and account presentation.
    static func holdings(_ db: Database, walletID: String, currency: String,
                                 hidesUnverifiedTokens: Bool, includeAllAssets: Bool, includeActivity: Bool = true) throws -> [Holding] {
        let activity = includeActivity ? """
            walletTransactions AS (
                SELECT h.accountID,h.assetID,t.hash AS transactionHash,
                       CASE WHEN COALESCE(e.outcome,t.state)='pending' THEN 1 ELSE 0 END AS pending
                FROM visibleActivity h JOIN transactions t ON t.id=h.transactionID
                LEFT JOIN transactionEvidence e ON e.accountID=h.accountID AND e.transactionID=t.id
                WHERE h.walletID=?
                AND (h.networkID<>'solana' OR EXISTS (SELECT 1 FROM solanaActivity sa
                    JOIN walletAccounts ownerAccount ON ownerAccount.id=h.accountID
                    WHERE sa.activityID=h.id AND sa.owner=COALESCE((SELECT address FROM solanaReceiveAddresses
                        WHERE accountID=h.accountID AND isSelected=1),ownerAccount.address)))
                UNION
                SELECT h.accountID,a.id,h.txid,
                       CASE WHEN h.height>0 THEN 0
                            WHEN COALESCE(e.outcome,t.state,'pending')='pending' THEN 1 ELSE 0 END
                FROM bitcoinHistory h JOIN walletAccounts c ON c.id=h.accountID
                JOIN assets a ON a.networkID=c.networkID AND a.reference='native'
                LEFT JOIN transactions t ON t.networkID=c.networkID AND t.hash=h.txid
                LEFT JOIN transactionEvidence e ON e.accountID=h.accountID AND e.transactionID=t.id
                WHERE c.walletID=?
            ), uniqueTransactions AS (
                -- Multiple token events and UTXO history/activity entries count once.
                -- A terminal observation takes precedence over a stale pending entry.
                SELECT accountID,assetID,transactionHash,MIN(pending) AS pending
                FROM walletTransactions GROUP BY accountID,assetID,transactionHash
            ), transactionCounts AS (
                SELECT accountID,assetID,COUNT(*) AS count,SUM(pending) AS pendingCount
                FROM uniqueTransactions GROUP BY accountID,assetID
            )
            """ : "transactionCounts(accountID,assetID,count,pendingCount) AS (SELECT NULL,NULL,0,0 WHERE 0)"
        var arguments: StatementArguments = [hidesUnverifiedTokens, walletID, walletID, walletID, walletID]
        if includeActivity { arguments += [walletID, walletID] }
        arguments += [currency, currency, includeAllAssets]
        return try Holding.fetchAll(db, SQLRequest<Holding>(sql: """
            WITH visibility(hidesUnverified) AS (VALUES (?)),
            selectedWalletAccounts AS (SELECT * FROM walletAccounts WHERE walletID=?), effectiveBalances AS (
                SELECT b.* FROM balances b JOIN selectedWalletAccounts ac ON ac.id=b.accountID WHERE ac.networkID NOT IN ('solana','tron')
                AND NOT (ac.networkID='ton' AND EXISTS(SELECT 1 FROM tonHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                AND NOT (ac.networkID='aptos' AND EXISTS(SELECT 1 FROM aptosHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                AND NOT (ac.networkID='sui' AND EXISTS(SELECT 1 FROM suiHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                AND NOT (ac.networkID='near' AND EXISTS(SELECT 1 FROM nearHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                AND NOT (ac.networkID='xrpl' AND EXISTS(SELECT 1 FROM xrplHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                AND NOT (ac.networkID='arc' AND EXISTS(SELECT 1 FROM arcHoldings ah WHERE ah.accountID=b.accountID AND ah.assetID=b.assetID))
                AND NOT (ac.networkID='robinhood' AND EXISTS(SELECT 1 FROM robinhoodHoldings rh WHERE rh.accountID=b.accountID AND rh.assetID=b.assetID))
                AND NOT (ac.networkID='hyperevm' AND EXISTS(SELECT 1 FROM hyperevmHoldings rh WHERE rh.accountID=b.accountID AND rh.assetID=b.assetID))
                AND NOT (ac.networkID IN ('plasma','worldchain','elysium','unichain','monad','celo','chiliz','filecoin','sei','zerog','iotex','story') AND EXISTS(SELECT 1 FROM indexedEVMHoldings rh WHERE rh.accountID=b.accountID AND rh.assetID=b.assetID))
                AND NOT (ac.networkID='polkadot' AND EXISTS(SELECT 1 FROM polkadotHoldings ph WHERE ph.accountID=b.accountID AND ph.assetID=b.assetID))
                AND NOT (ac.networkID='stellar' AND EXISTS(SELECT 1 FROM stellarHoldings th WHERE th.accountID=b.accountID AND th.assetID=b.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'solana' AS networkID,h.amountAtomic,h.observedAt,h.slot AS blockHeight,'solana' AS source
                FROM solanaHoldings h JOIN selectedWalletAccounts ac ON ac.id=h.accountID
                WHERE h.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=ac.id AND isSelected=1),ac.address)
                AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'tron',h.amountAtomic,h.observedAt,NULL,'tron'
                FROM tronHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'ton',h.amountAtomic,h.observedAt,NULL,'ton'
                FROM tonHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'aptos',h.amountAtomic,h.observedAt,NULL,'aptos'
                FROM aptosHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'sui',h.amountAtomic,h.observedAt,NULL,'sui'
                FROM suiHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'near',h.amountAtomic,h.observedAt,h.blockHeight,'near'
                FROM nearHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND (h.amountAtomic IS NOT NULL AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID)))
                UNION ALL
                SELECT h.accountID,h.assetID,'xrpl',h.amountAtomic,h.observedAt,h.checkpoint,'xrpl'
                FROM xrplHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'polkadot',h.amountAtomic,h.observedAt,h.checkpoint,'polkadot'
                FROM polkadotHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'stellar',h.amountAtomic,h.observedAt,h.checkpoint,'stellar'
                FROM stellarHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'arc',h.amountAtomic,h.observedAt,h.checkpoint,'arc'
                FROM arcHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'robinhood',h.amountAtomic,h.observedAt,h.checkpoint,'robinhood'
                FROM robinhoodHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,'hyperevm',h.amountAtomic,h.observedAt,h.checkpoint,'hyperevm'
                FROM hyperevmHoldings h
                WHERE h.accountID IN (SELECT id FROM selectedWalletAccounts) AND ((SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID))
                UNION ALL
                SELECT h.accountID,h.assetID,ac.networkID,h.amountAtomic,h.observedAt,h.checkpoint,'indexedEVM'
                FROM indexedEVMHoldings h JOIN selectedWalletAccounts ac ON ac.id=h.accountID
                WHERE (SELECT hidesUnverified FROM visibility)=0 OR h.verified=1 OR EXISTS(SELECT 1 FROM trackedAssets tr WHERE tr.accountID=h.accountID AND tr.assetID=h.assetID)
            ), walletAssets AS (
                SELECT c.id AS accountID,a.id AS assetID FROM walletAccounts c
                JOIN assets a ON a.networkID=c.networkID AND a.reference='native' WHERE c.walletID=?
                UNION
                SELECT b.accountID,b.assetID FROM walletAccounts c JOIN effectiveBalances b ON b.accountID=c.id
                JOIN assets a ON a.id=b.assetID AND a.reference<>'native' WHERE c.walletID=?
                AND ((SELECT hidesUnverified FROM visibility)=0 OR b.source<>'ankr' OR EXISTS (
                    SELECT 1 FROM ankrAssets verified WHERE verified.accountID=b.accountID
                    AND verified.assetID=b.assetID AND verified.onlyWhitelisted=1))
                UNION
                SELECT t.accountID,t.assetID FROM walletAccounts c JOIN trackedAssets t ON t.accountID=c.id
                WHERE c.walletID=?
                UNION
                SELECT accountID,assetID FROM transactionCounts
            ), \(activity)
            SELECT c.id AS accountID,c.networkID,CASE WHEN c.networkID='solana' THEN
                   COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=c.id AND isSelected=1),c.address)
                   ELSE c.address END AS address,a.id AS assetID,a.reference,a.name,a.symbol,a.decimals,a.logo,
                   (a.reference='native' OR (c.networkID='thorchain' AND EXISTS(SELECT 1 FROM tokenHistoryTrust v WHERE v.networkID=c.networkID AND v.reference=a.reference AND v.decimals=a.decimals)) OR EXISTS(SELECT 1 FROM ankrAssets v WHERE v.accountID=c.id AND v.assetID=a.id AND v.onlyWhitelisted=1) OR
                       EXISTS(SELECT 1 FROM solanaHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1 AND v.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=c.id AND isSelected=1),c.address)) OR
                       EXISTS(SELECT 1 FROM tronHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM tonHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM aptosHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM suiHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM nearHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM xrplHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM polkadotHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM stellarHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM arcHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM robinhoodHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM hyperevmHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       EXISTS(SELECT 1 FROM indexedEVMHoldings v WHERE v.accountID=c.id AND v.assetID=a.id AND v.verified=1) OR
                       (tc.count>0 AND EXISTS(SELECT 1 FROM tokenHistoryTrust v WHERE v.networkID=c.networkID
                           AND v.reference=a.reference AND (v.decimals IS NULL OR v.decimals=a.decimals)))) AS homeVerified,
                   (tracked.assetID IS NOT NULL) AS homeTracked, COALESCE(tracked.showOnHome,0) AS explicitlyAddedToHome,
                   b.amountAtomic,b.observedAt AS balanceObservedAt,p.value AS usdPrice,p.observedAt AS priceObservedAt,p.source AS priceSource,
                   COALESCE(tc.count,0) AS transactionCount,COALESCE(tc.pendingCount,0) AS pendingTransactionCount,
                   CASE WHEN ?='USD' THEN '1' ELSE fx.unitsPerUSD END AS exchangeRate
            FROM walletAssets v JOIN walletAccounts c ON c.id=v.accountID JOIN networks n ON n.id=c.networkID
            JOIN assets a ON a.id=v.assetID
            LEFT JOIN trackedAssets tracked ON tracked.accountID=c.id AND tracked.assetID=a.id
            LEFT JOIN effectiveBalances b ON b.accountID=c.id AND b.assetID=a.id
                AND ((SELECT hidesUnverified FROM visibility)=0 OR b.source<>'ankr' OR a.reference='native' OR EXISTS (
                    SELECT 1 FROM ankrAssets verified WHERE verified.accountID=b.accountID
                    AND verified.assetID=b.assetID AND verified.onlyWhitelisted=1))
            LEFT JOIN prices p ON p.assetID=a.id AND p.currency='USD' AND p.observedAt=(
                SELECT observedAt FROM prices WHERE assetID=a.id AND currency='USD' AND \(PriceRecord.currentSourcePredicate) ORDER BY \(PriceRecord.preferredOrder) LIMIT 1)
            LEFT JOIN exchangeRates fx ON fx.currency=?
            LEFT JOIN transactionCounts tc ON tc.accountID=c.id AND tc.assetID=a.id
            WHERE (n.enabled=1 OR ?)
              -- Independent contract evidence can retain history-only assets;
              -- a different account's past whitelist membership cannot.
              AND ((SELECT hidesUnverified FROM visibility)=0 OR a.reference='native'
                   OR b.assetID IS NOT NULL OR tracked.assetID IS NOT NULL
                   OR (tc.count>0 AND EXISTS(SELECT 1 FROM tokenHistoryTrust historyTrust
                       WHERE historyTrust.networkID=c.networkID AND historyTrust.reference=a.reference
                       AND (historyTrust.decimals IS NULL OR historyTrust.decimals=a.decimals)
                       AND historyTrust.source<>'verified.ankrAssets')))
            """, arguments: arguments, cached: true))
    }

}
