import Foundation
import OathAnkr
import OathDatabase
import OathDiagnostics

/// Bind catalog identities to the same account and precision that the swap editor uses.
struct OathSwapPickerBalances: Sendable {
    typealias Key = OathSwapAsset.WalletKey
    static let empty = Self(networks: [], holdings: [], side: .pay, senderID: nil) { _ in [] }
    let revision = UUID()
    private(set) var holdings: [Key: Holding] = [:]
    private(set) var walletOrder: [Key] = []
    private(set) var walletAssets: [Key: OathSwapAsset] = [:]

    init(networks: [OathSwapNetwork], holdings rows: [Holding],
         side: OathSwapDraft.Side, senderID: String?, accounts: (OathImportChain) -> [String]) {
        let groups = Dictionary(grouping: rows.filter { !$0.isCatalogPreview }, by: \.networkID)
        var keysByID: [String: Key] = [:]
        for network in networks {
            guard let group = groups[network.chain.id] else { continue }
            let orderedAccounts = accounts(network.chain)
            let recipient = senderID.flatMap { orderedAccounts.contains($0) ? $0 : nil } ?? orderedAccounts.first
            let allowed = side == .receive ? recipient.map { [$0] } ?? [] : orderedAccounts
            let byAccount = Dictionary(grouping: group, by: \.accountID)
            for account in allowed {
                for holding in byAccount[account] ?? [] {
                    guard let key = Self.key(for: holding, on: network) else { continue }
                    keysByID[holding.id] = key
                    if Self.prefers(holding, over: holdings[key]) { holdings[key] = holding }
                }
            }
        }
        var seen = Set<Key>()
        let byID = Dictionary(uniqueKeysWithValues: networks.map { ($0.id, $0) })
        walletOrder = rows.compactMap { keysByID[$0.id] }.filter { seen.insert($0).inserted }
        for key in walletOrder {
            guard let network = byID[key.networkID], let holding = holdings[key] else { continue }
            walletAssets[key] = Self.walletAsset(for: holding, key: key, on: network)
        }
    }

    /// Use the same contract and precision for an asset shortcut and a manual picker selection.
    static func walletAsset(for holding: Holding, key: Key, on network: OathSwapNetwork) -> OathSwapAsset? {
        guard !holding.isCatalogPreview else { return nil }
        if key.reference == "native" {
            let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            return native.walletKey == key ? native : nil
        }
        // A partial catalog and a missing market price say nothing about whether an address can route.
        let token = OathLiFiToken(chainId: network.id, address: key.reference, symbol: holding.symbol, name: holding.name,
                                  decimals: holding.decimals, logoURI: holding.logo, verificationStatus: nil)
        guard token.usable else { return nil }
        return .init(network: network, token: token, walletReference: key.reference, walletDiscovered: true)
    }

    /// Prefer the best-funded signing account in the user's scope. Never add
    /// balances from different accounts or compare rounded display/fiat values.
    static func prefers(_ candidate: Holding, over current: Holding?) -> Bool {
        guard let current else { return true }
        let precision = max((0...255).contains(candidate.decimals) ? candidate.decimals : 0,
                            (0...255).contains(current.decimals) ? current.decimals : 0)
        func amount(_ row: Holding) -> String? {
            guard let amount = row.amountAtomic, !amount.isEmpty,
                  amount.utf8.allSatisfy({ (48...57).contains($0) }), (0...255).contains(row.decimals)
            else { return nil }
            return try? OathSwapBudget.scale(amount, from: row.decimals, to: precision)
        }
        guard let next = amount(candidate) else { return false }
        guard let previous = amount(current) else { return true }
        return EVMSendAmount.less(previous, next)
    }

    static func key(for holding: Holding, on network: OathSwapNetwork) -> Key? {
        guard holding.networkID == network.chain.id, (0...255).contains(holding.decimals) else { return nil }
        if holding.reference != "native" {
            guard network.chain.supportsTokens, !network.isNative(holding.reference),
                  let reference = try? TokenDiscoveryNetworks.canonical(holding.reference, network: network.chain.id),
                  reference != "native", !network.isNative(reference) else { return nil }
            return Key(networkID: network.id, reference: network.addressKey(reference), decimals: holding.decimals)
        }
        // Some EVM providers store native units at 18 decimals even when LI.FI uses the chain's display precision.
        let decimals = network.family == "EVM" && holding.decimals == 18
            ? network.nativeToken.decimals : holding.decimals
        return Key(networkID: network.id, reference: "native", decimals: decimals)
    }

    func matchingNames(_ query: String, on network: UInt64) -> Set<Key> {
        guard !query.isEmpty else { return [] }
        return Set(holdings.compactMap { key, holding in
            guard key.networkID == network,
                  holding.name.localizedStandardContains(query) || holding.symbol.localizedStandardContains(query)
            else { return nil }
            return key
        })
    }

    func assets(starter: [Key: OathSwapAsset], listings: [UInt64: [Key: OathSwapAsset]], details: [Key: OathSwapAsset] = [:],
                excluding excludedID: String?, query: String, networks: Set<UInt64>? = nil) -> [OathSwapAsset] {
        walletOrder.compactMap { key in
            guard networks?.contains(key.networkID) != false else { return nil }
            let refreshed = listings[key.networkID]
            let listed = refreshed == nil || key.reference == "native" ? starter[key] : refreshed?[key]
            let asset = listed ?? details[key] ?? walletAssets[key]
            guard let asset, asset.id != excludedID else { return nil }
            let holding = holdings[key]
            guard asset.matches(query: query) || holding?.name.localizedStandardContains(query) == true ||
                  holding?.symbol.localizedStandardContains(query) == true || asset.network.chain.name.localizedStandardContains(query)
            else { return nil }
            return asset
        }
    }

}

/// Immutable lookups for rendering. Address checks and inventory construction
/// happen once per wallet update, never once per amount/quote/view evaluation.
struct OathSwapWalletInventory: Sendable {
    struct Scope: Equatable, Sendable {
        let wallet: String
        let accounts: [AccountRecord]
        let selection: HomeAccountSelection?
    }
    let accounts: [OathImportChain: [AccountRecord]]
    let pay: OathSwapPickerBalances
    let receive: OathSwapPickerBalances
    let receiveSenderID: String?
    let byAccount: [OathSwapAsset.WalletKey: [String: Holding]]
    let native: [String: Holding]
    let quoteSenders: [String: String]

    func sender(for asset: OathSwapAsset) -> AccountRecord? {
        let candidates = accounts[asset.network.chain] ?? []
        let preferred = pay.holdings[asset.walletKey]?.accountID
        return candidates.first { $0.id == preferred } ?? candidates.first
    }
    func recipient(for asset: OathSwapAsset, senderID: String?) -> AccountRecord? {
        let candidates = accounts[asset.network.chain] ?? []
        return candidates.first { $0.id == senderID } ?? candidates.first
    }
    func quoteSender(for asset: OathSwapAsset) -> String? {
        guard let account = sender(for: asset) else { return nil }
        return quoteSenders[account.id] ?? account.address
    }
}

actor OathSwapWalletInventoryBuilder {
    private var scope: OathSwapWalletInventory.Scope?
    private var accounts: [OathImportChain: [AccountRecord]] = [:]

    func prepare(_ scope: OathSwapWalletInventory.Scope, networks: [OathSwapNetwork], holdings: [Holding],
                 source: OathSwapAsset.WalletKey?, bitcoinAddresses: [String: [String]] = [:],
                 validate: @Sendable (String, OathImportChain) -> Bool) throws -> OathSwapWalletInventory {
        try Task.checkCancellation()
        if self.scope != scope {
            var checked: [OathImportChain: [AccountRecord]] = [:]
            for account in scope.accounts {
                try Task.checkCancellation()
                guard account.walletID == scope.wallet, account.supportsActiveUse,
                      let chain = OathImportChain(rawValue: account.networkID), validate(account.address, chain) else { continue }
                if let selected = scope.selection,
                   selected.family.owns(network: chain.id),
                   selected.path != account.derivationPath { continue }
                checked[chain, default: []].append(account)
            }
            self.accounts = checked.mapValues { $0.sorted { ($0.accountIndex, $0.id) < ($1.accountIndex, $1.id) } }
            self.scope = scope
        }
        let accounts = self.accounts
        var quoteSenders: [String: String] = [:]
        for account in accounts[.bitcoin] ?? [] {
            let addresses = Array(Set(bitcoinAddresses[account.id] ?? [])).filter { $0 != account.address }.sorted()
            guard addresses.count < 4_000, addresses.allSatisfy({ validate($0, .bitcoin) }) else {
                throw OathSwapFailure.changed
            }
            // LI.FI accepts a semicolon-separated source-address list for Bitcoin.
            // Keep its ordering stable so quote identities do not churn on refresh.
            quoteSenders[account.id] = ([account.address] + addresses).joined(separator: ";")
        }
        let accountIDs = accounts.mapValues { $0.map(\.id) }
        let pay = OathSwapPickerBalances(networks: networks, holdings: holdings, side: .pay, senderID: nil) { accountIDs[$0] ?? [] }
        try Task.checkCancellation()
        let sourceChain = networks.first { $0.id == source?.networkID }?.chain
        let senderID = source.flatMap { pay.holdings[$0]?.accountID } ?? sourceChain.flatMap { accounts[$0]?.first?.id }
        let receive = OathSwapPickerBalances(networks: networks, holdings: holdings, side: .receive, senderID: senderID) { accountIDs[$0] ?? [] }
        try Task.checkCancellation()
        let byNetwork = Dictionary(uniqueKeysWithValues: networks.map { ($0.chain.id, $0) })
        var byAccount: [OathSwapAsset.WalletKey: [String: Holding]] = [:], native: [String: Holding] = [:]
        for holding in holdings where !holding.isCatalogPreview {
            try Task.checkCancellation()
            guard let network = byNetwork[holding.networkID],
                  let key = OathSwapPickerBalances.key(for: holding, on: network) else { continue }
            byAccount[key, default: [:]][holding.accountID] = holding
            if holding.reference == "native" { native[holding.accountID] = holding }
        }
        return .init(accounts: accounts, pay: pay, receive: receive, receiveSenderID: senderID,
                     byAccount: byAccount, native: native, quoteSenders: quoteSenders)
    }
}

/// Search can touch thousands of wallet tokens; keystrokes only publish a query.
actor OathSwapWalletSearch {
    // Large catalog arrays stay off the main actor and live only as long as this picker.
    private var catalogs: [UInt64: [OathSwapAsset]] = [:]

    /// Wallet browsing shows holdings; a nonempty Wallet query searches every supported network.
    /// Search each chain separately so the same contract address on two chains stays two results.
    func catalogAssets(balances: OathSwapPickerBalances, networks: [OathSwapNetwork],
                       starter: [OathSwapAsset.WalletKey: OathSwapAsset],
                       listings: [UInt64: [OathSwapAsset.WalletKey: OathSwapAsset]],
                       details: [OathSwapAsset.WalletKey: OathSwapAsset], excluding: String?, query: String,
                       catalog: OathLiFiCatalog) async throws -> [OathSwapAsset] {
        try Task.checkCancellation()
        guard !query.isEmpty else {
            return balances.assets(starter: starter, listings: listings, details: details, excluding: excluding, query: "", networks: Set(networks.map(\.id)))
        }
        let seeds = Dictionary(grouping: Array(starter.values), by: { $0.network.id })
        let wallet = balances.assets(starter: starter, listings: listings, details: details, excluding: excluding, query: "")
        let byNetwork = Dictionary(grouping: wallet, by: { $0.network.id })
        var found: [OathSwapAsset] = []
        for network in networks {
            try Task.checkCancellation()
            let listing = catalogs[network.id] ?? []
            let known = Set(listing.map(\.id))
            let candidates = listing + (seeds[network.id] ?? []).filter { !known.contains($0.id) }
            let held = balances.walletOrder.filter { $0.networkID == network.id }
            var matches = balances.matchingNames(query, on: network.id)
            if network.chain.name.localizedStandardContains(query), let native = candidates.first(where: \.isNative) {
                matches.insert(native.walletKey)
            }
            found += await catalog.search(candidates, query: query, excludedID: excluding, held: held,
                walletMatches: matches, walletAssets: byNetwork[network.id] ?? [])
        }
        try Task.checkCancellation()
        // Keep known wallet rows first without merging equal symbols across chains/contracts.
        let ranks = Dictionary(uniqueKeysWithValues: balances.walletOrder.enumerated().map { ($0.element, $0.offset) })
        let owned = found.filter { ranks[$0.walletKey] != nil && $0.token.verificationStatus != "flagged" }
            .sorted { ranks[$0.walletKey, default: .max] < ranks[$1.walletKey, default: .max] }
        let ownedIDs = Set(owned.map(\.id))
        return owned + found.filter { !ownedIDs.contains($0.id) }
    }

    /// Hydration is keyed to entering Wallet search, not to individual keystrokes.
    /// Publish all cached chains first, then refresh at most three chains concurrently.
    func loadCatalogs(networks: [OathSwapNetwork], catalog: OathLiFiCatalog,
                      updated: @escaping @Sendable (_ failed: Bool) async -> Void) async {
        var stale: [OathSwapNetwork] = []
        for network in networks {
            guard !Task.isCancelled else { return }
            let snapshot = await catalog.tokenSnapshot(on: network)
            guard !Task.isCancelled else { return }
            catalogs[network.id] = snapshot.assets
            if !snapshot.fresh { stale.append(network) }
        }
        guard !Task.isCancelled else { return }
        await updated(false)
        await withTaskGroup(of: (UInt64, [OathSwapAsset]?).self) { group in
            var remaining = stale.makeIterator()
            func enqueue(_ network: OathSwapNetwork) {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        return (network.id, try await catalog.tokens(on: network))
                    } catch {
                        if !OathDiagnostics.isExpectedCancellation(error) && !Task.isCancelled {
                            OathDiagnostics.record(error, component: "swap", operation: "load_search_catalog",
                                context: ["chain": network.chain.id])
                        }
                        return (network.id, nil)
                    }
                }
            }
            for _ in 0..<3 { if let next = remaining.next() { enqueue(next) } }
            while let (id, assets) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let assets { catalogs[id] = assets }
                await updated(assets == nil)
                if let next = remaining.next() { enqueue(next) }
            }
        }
    }

    func assets(balances: OathSwapPickerBalances, starter: [OathSwapAsset.WalletKey: OathSwapAsset],
                listings: [UInt64: [OathSwapAsset.WalletKey: OathSwapAsset]],
                details: [OathSwapAsset.WalletKey: OathSwapAsset], excluding: String?, query: String, networks: Set<UInt64>? = nil) throws -> [OathSwapAsset] {
        try Task.checkCancellation()
        let result = balances.assets(starter: starter, listings: listings, details: details, excluding: excluding, query: query, networks: networks)
        try Task.checkCancellation()
        return result
    }
    func networkAssets(balances: OathSwapPickerBalances, network: UInt64, listing: [OathSwapAsset],
                       details: [OathSwapAsset.WalletKey: OathSwapAsset], excluding: String?, query: String,
                       catalog: OathLiFiCatalog) async throws -> [OathSwapAsset] {
        try Task.checkCancellation()
        let held = balances.walletOrder.filter { $0.networkID == network }
        let result = await catalog.search(listing, query: query, excludedID: excluding, held: held,
            walletMatches: balances.matchingNames(query, on: network),
            walletAssets: held.compactMap { details[$0] ?? balances.walletAssets[$0] })
        try Task.checkCancellation()
        return result
    }
}

extension OathSwapAsset {
    func unitPrice(currency: String, exchangeRate: Decimal?) -> Decimal? {
        guard let usd = token.priceUSD?.value,
              let rate = currency == "USD" ? Decimal(1) : exchangeRate, rate > 0 else { return nil }
        return FiatConversion.multiply(usd, rate)
    }
}
