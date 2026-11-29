import Foundation
import Observation
import OathDatabase

private extension OathHomePortfolioModel {
    var totalText: String { String(total.characters) }
}

@main struct CheckHomePortfolio {
    static func holding(_ index: Int, amount: String = "123456789", timestamp: Double = 1,
                        network: String = "ethereum", activity: Int = 0, pending: Int = 0,
                        native: Bool = false, decimals: Int = 8, account: String? = nil, price: String? = "12.5",
                        rate: String? = "1", priceTimestamp: Double? = nil, reference: String? = nil,
                        name: String? = nil, symbol: String? = nil) throws -> Holding {
        var json: [String: Any] = ["accountID": account ?? "fixture-" + network, "networkID": network,
            "address": "public-fixture", "assetID": "asset-\(index)", "reference": reference ?? (native ? "native" : "token-\(index)"),
            "name": name ?? "Token \(index)", "symbol": symbol ?? "T\(index)", "decimals": decimals, "amountAtomic": amount,
            "balanceObservedAt": timestamp, "homeVerified": true,
            "priceObservedAt": priceTimestamp ?? timestamp, "priceSource": "fixture", "transactionCount": activity, "pendingTransactionCount": pending]
        json["usdPrice"] = price
        json["exchangeRate"] = rate
        return try JSONDecoder().decode(Holding.self, from: JSONSerialization.data(withJSONObject: json))
    }

    static func input(_ holdings: [Holding], wallet: String = "public-fixture", currency: String = "USD",
                      locale: String = "en_US", filter: PortfolioFilter = .init(), query: String = "") -> OathHomePortfolioInput {
        .init(walletID: wallet, holdings: holdings, currency: currency, total: 25,
              filter: filter, query: query, formattingLocale: locale, sortingLocale: locale)
    }

    @MainActor static func waitUntil(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Presentation did not settle", file: file, line: line)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor static func verifyRefreshPublication() async throws {
        enum FixtureFailure: Error { case provider, observer }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await OathDatabase.open(at: folder.appendingPathComponent("wallet.sqlite"))
        try await db.seed(networks: [.init(id: "ethereum", name: "Ethereum", family: "evm", symbol: "ETH", decimals: 18, derivationPath: "", logo: "", sortOrder: 0)],
            assets: [.init(id: "ethereum:native", networkID: "ethereum", reference: "native", name: "Ether", symbol: "ETH", decimals: 18)])
        try await db.importWalletIfNeeded(.init(id: "wallet", name: "Fixture", kind: "watchOnly", vaultReference: "fixture", createdAt: 1), accounts: [.init(id: "account", walletID: "wallet", networkID: "ethereum", address: "0x1111111111111111111111111111111111111111", derivationPath: "")])
        try await db.savePrices([.init(assetID: "ethereum:native", currency: "USD", value: "3", observedAt: 1, source: "fixture")])
        try await db.saveExchangeRates(.init(rates: ["USD": "1", "EUR": "0.5", "JOD": "0.709"], observedAt: Date().timeIntervalSince1970, fetchedAt: Date().timeIntervalSince1970, source: "fixture"))
        let model = OathHomePortfolioModel(), coordinator = PortfolioRefreshCoordinator<WalletSnapshot>(pause: { _ in })
        defer { model.cancel(); coordinator.stop() }
        model.configure(query: "", formattingLocale: "en_US", active: true)
        func publish(_ value: WalletSnapshot) {
            model.receive(value)
        }
        coordinator.observe(stream: { AsyncThrowingStream { $0.finish(throwing: FixtureFailure.observer) } }, isCurrent: { true }, publish: publish, exhausted: {})
        try await waitUntil { !coordinator.isObserving }
        for (currency, expected, number) in [("USD", "$6.00", 6.0), ("EUR", "€3.00", 3.0), ("JOD", "JOD 4.25", 4.254)] {
            try await db.selectDisplayCurrency(currency)
            do {
                try await coordinator.perform(work: {
                    do {
                        try await db.saveBalances([.init(accountID: "account", assetID: "ethereum:native", networkID: "ethereum", amountAtomic: "2000000000000000000", observedAt: Date().timeIntervalSince1970, source: "fixture")])
                        return [.complete, .failed(FixtureFailure.provider)]
                    } catch { return [.failed(error)] }
                }, read: { try await db.snapshot(walletID: "wallet", currency: "USD") }, isCurrent: { true }, publish: publish)
                preconditionFailure("Preserve the provider failure")
            } catch FixtureFailure.provider {}
            try await waitUntil { model.rows.first?.holding.amountAtomic == "2000000000000000000" && model.rows.first?.fiat == model.totalText && !model.totalText.isEmpty }
            try await waitUntil { model.totalText.replacingOccurrences(of: "\u{00a0}", with: " ") == expected }
            precondition(model.total.runs.contains { $0.numberPart == .fraction } &&
                         model.total.runs.contains { $0.numberSymbol == .decimalSeparator },
                         "Home must keep the currency formatter’s fraction and separator attributes")
            precondition(abs((model.numericTotal ?? .nan) - number) < 1e-12,
                         "Counting direction must use the unrounded accepted currency total")
            precondition(model.rows.first?.fiat.replacingOccurrences(of: "\u{00a0}", with: " ") == expected)
            precondition(model.rows.first?.nativeFull == "2 ETH")
        }
        // A later quote must revalue the same saved units through live observation.
        try await db.selectDisplayCurrency("USD")
        coordinator.observe(stream: { db.observeWallet(walletID: "wallet", currency: "USD") }, isCurrent: { true }, publish: publish, exhausted: { preconditionFailure("Healthy database stream ended") })
        try await db.savePrices([.init(assetID: "ethereum:native", currency: "USD", value: "4", observedAt: 2, source: "fixture")])
        try await waitUntil { model.totalText == "$8.00" }
        precondition(model.numericTotal == 8)
        precondition(model.rows.first?.nativeFull == "2 ETH")
        // An inactive Home retains its display while receiving the latest raw
        // snapshot. Reactivation must not wait for another database write.
        coordinator.stop()
        model.configure(query: "", formattingLocale: "en_US", active: false)
        try await db.saveBalances([.init(accountID: "account", assetID: "ethereum:native", networkID: "ethereum", amountAtomic: "3000000000000000000", observedAt: Date().timeIntervalSince1970 + 1, source: "fixture")])
        model.receive(try await db.snapshot(walletID: "wallet", currency: "USD"))
        precondition(model.totalText == "$8.00")
        precondition(model.numericTotal == 8, "Inactive publication must retain text and numeric total together")
        model.configure(query: "", formattingLocale: "en_US", active: true)
        try await waitUntil { model.totalText == "$12.00" && model.rows.first?.nativeFull == "3 ETH" }
        model.configure(query: "no matching asset", formattingLocale: "en_US", active: true)
        try await waitUntil { model.searchRows.isEmpty }
        model.configure(query: "ETH", formattingLocale: "de_DE", active: true)
        try await waitUntil { model.searchRows.count == 1 && model.totalText.contains("12,00") }
        precondition(model.numericTotal == 12, "A locale change must not parse or reinterpret formatted money")
        // Lock/reset must not resurrect a retained snapshot when context changes.
        model.receive(nil)
        model.reset()
        model.configure(query: "", formattingLocale: "en_US", active: true)
        precondition(model.rows.isEmpty && model.totalText.isEmpty && model.numericTotal == nil)
        let startup = try await model.prepare(input([holding(0)], wallet: "startup"))
        model.configure(query: "", formattingLocale: "en_US", active: false)
        try model.publish(startup)
        precondition(model.walletID == "startup" && model.hasPrepared,
                     "A view's inactive context must not cancel session-owned startup/unlock preparation")
        print("PASS: stopped observer + partial provider failure publishes committed quantities, fiat rows and totals through production Home in USD/EUR/JOD; delayed prices revalue without reopening")
    }

    @MainActor static func verifyManagedVisibility() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await OathDatabase.open(at: folder.appendingPathComponent("wallet.sqlite"))
        try await db.seed(networks: [.init(id: "ethereum", name: "Ethereum", family: "evm", symbol: "ETH", decimals: 18, derivationPath: "", logo: "", sortOrder: 0)],
            assets: [.init(id: "ethereum:native", networkID: "ethereum", reference: "native", name: "Ether", symbol: "ETH", decimals: 18)])
        try await db.importWalletIfNeeded(.init(id: "wallet", name: "Fixture", kind: "watchOnly", vaultReference: "fixture", createdAt: 1), accounts: [.init(id: "account", walletID: "wallet", networkID: "ethereum", address: "public-fixture", derivationPath: "")])
        let asset = AssetRecord(id: "managed-token", networkID: "ethereum", reference: "0x1111111111111111111111111111111111111111", name: "Managed Token", symbol: "MT", decimals: 6)
        try await db.enableManagedToken(asset, walletID: "wallet")
        try await db.saveBalances([.init(accountID: "account", assetID: asset.id, networkID: "ethereum", amountAtomic: "2000000", observedAt: 123, source: "fixture")])
        try await db.savePrices([.init(assetID: asset.id, currency: "USD", value: "3", observedAt: 123, source: "fixture")])
        let editor = OathAssetFilterModel(selection: .init(), currency: "USD") {
            try await db.savePortfolioFilter($0, walletID: "wallet")
        }
        let model = OathHomePortfolioModel()
        let observer = Task {
            for try await snapshot in db.observeWallet(walletID: "wallet", currency: "USD") {
                model.update(.init(walletID: "wallet", holdings: snapshot.holdings, currency: "USD", total: snapshot.totalFiat,
                    filter: snapshot.assetFilter, query: "", formattingLocale: "en_US", sortingLocale: "en_US", hiddenAssetIDs: snapshot.hiddenAssetIDs))
            }
        }
        defer { observer.cancel(); model.cancel() }
        try await waitUntil { model.hasPrepared && model.rows.isEmpty }
        precondition(model.eligibleAssetCount == 0, "Tracking cannot grant verification, and unused native coins stay off Home")
        var filter = PortfolioFilter(); filter.hidesUnverifiedTokens = false
        editor.set(\.self, to: filter)
        await editor.waitForPendingSave()
        precondition(!editor.saveFailed)
        try await waitUntil { model.rows.count == 1 && model.totalText == "$6.00" }
        let total = model.total
        try await db.setAssetHidden(true, assetID: asset.id, walletID: "wallet")
        try await waitUntil { model.rows.isEmpty }
        precondition(model.totalText == "$0.00" && model.numericTotal == 0,
                     "Hiding an asset must lower both the displayed total and its animation value")
        precondition(model.searchRows.contains { $0.holding.assetID == asset.id }, "Hidden assets remain searchable")
        let hidden = try await db.managedAssets(walletID: "wallet", currency: "USD")
        precondition(hidden.matchingCount(filter: filter, currency: "USD", locale: .current) == model.rows.count)
        try await db.enableManagedToken(asset, walletID: "wallet")
        try await waitUntil { model.rows.count == 1 }
        precondition(model.total == total && model.numericTotal == 6,
                     "Restoring an asset must restore both totals")
        precondition(model.rows.first { $0.holding.assetID == asset.id }?.holding.balanceObservedAt == 123)
        filter.hidesZeroBalances = true; filter.minimumValue = 5; filter.maximumValue = 7; filter.rangeCurrency = "USD"
        editor.set(\.self, to: filter)
        await editor.waitForPendingSave()
        precondition(!editor.saveFailed)
        try await waitUntil { model.rows.count == 1 && model.rows.first?.holding.assetID == asset.id }
        let limited = try await db.managedAssets(walletID: "wallet", currency: "USD")
        precondition(limited.matchingCount(filter: filter, currency: "USD", locale: .current) == model.rows.count)
        filter.networkIDs = ["bitcoin"]
        editor.set(\.self, to: filter)
        await editor.waitForPendingSave()
        precondition(!editor.saveFailed)
        try await waitUntil { model.rows.isEmpty }
        try await db.setAssetHidden(true, assetID: asset.id, walletID: "wallet")
        editor.reset()
        await editor.waitForPendingSave()
        precondition(!editor.saveFailed)
        let reopened = try await OathDatabase.open(at: folder.appendingPathComponent("wallet.sqlite"))
        let persisted = try await reopened.snapshot(walletID: "wallet", currency: "USD")
        precondition(persisted.assetFilter == PortfolioFilter())
        precondition(persisted.hiddenAssetIDs.contains(asset.id), "Reset must preserve Manage Tokens visibility")
        precondition(persisted.totalFiat == 0, "Reset must preserve hidden-asset valuation")
        precondition(persisted.holdings.contains { $0.assetID == asset.id && $0.amountAtomic == "2000000" })
        try await waitUntil { model.rows.isEmpty && model.eligibleAssetCount == 0 }
        try await db.enableManagedToken(asset, walletID: "wallet", showOnHome: true)
        try await waitUntil { model.rows.first?.holding.assetID == asset.id }
        let added = try await reopened.managedAssets(walletID: "wallet", currency: "USD")
        precondition(added.enabledAssetIDs.contains(asset.id) && !model.rows[0].holding.isVerifiedForHome)
        precondition(added.matchingCount(filter: .init(), currency: "USD", locale: .current) == model.rows.count)
        print("PASS: explicit token addition updates the observed Home list and persisted Manage Tokens switch")
        print("PASS: live filter saves and Reset persist after reopening, retain hidden-asset valuation, publish matching display/animation totals, preserve timestamps/search access, respect verification/network/value/zero filters, and match filter counts")
    }

    static func verifyNativePickerDisplayEquality() throws {
        for (index, chain) in OathImportChain.enabledCases.enumerated() {
            let current = try holding(index, network: chain.id, native: true)
            let timestampOnly = try holding(index, timestamp: 99, network: chain.id, activity: 20, pending: 2, native: true)
            precondition(current.hasSameAssetSelectionContent(as: timestampOnly), chain.id + ": observation/history changes must not redraw rows")
            let quantity = try holding(index, amount: "223456789", network: chain.id, native: true)
            let price = try holding(index, network: chain.id, native: true, price: "13")
            let rate = try holding(index, network: chain.id, native: true, rate: "0.709")
            for changed in [quantity, price, rate] {
                precondition(!current.hasSameAssetSelectionContent(as: changed), chain.id + ": visible balances must update")
            }
            let unpriced = try holding(index, network: chain.id, native: true, price: nil)
            let token = try holding(index, network: chain.id, native: false)
            precondition(!current.hasSameAssetSelectionContent(as: unpriced))
            precondition(!current.hasSameAssetSelectionContent(as: token))
        }
        print("PASS: all \(OathImportChain.enabledCases.count) native picker rows suppress timestamp/history redraws while updating quantity, price, rate and asset identity")
    }

    private final class Notifications: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() { lock.withLock { fired = true } }
        var changed: Bool { lock.withLock { fired } }
    }

    @MainActor static func verifyRowPublication() async throws {
        for grouped in [false, true] {
            let model = OathHomePortfolioModel()
            var filter = PortfolioFilter()
            filter.groupsTokensByChain = grouped
            let a = try holding(0, amount: "1000000000000000000", native: true, decimals: 18)
            let b = try holding(1)
            try model.publish(try await model.prepare(input([a, b], filter: filter)))
            let first = model.cell(a.id)!, untouched = model.cell(b.id)!
            let one = Notifications(), two = Notifications(), order = Notifications()
            withObservationTracking { _ = first.value } onChange: { one.fire() }
            withObservationTracking { _ = untouched.value } onChange: { two.fire() }
            withObservationTracking { _ = model.layout } onChange: { order.fire() }
            let tick = try holding(0, amount: a.amountAtomic!, timestamp: 2, native: true, decimals: 18)
            model.update(input([tick, b], filter: filter))
            try await waitUntil { model.latestHolding(a.id)?.balanceObservedAt == 2 }
            let tiny = try holding(0, amount: "1000000000000000001", timestamp: 3, native: true, decimals: 18)
            model.update(input([tiny, b], filter: filter))
            try await waitUntil { model.latestHolding(a.id)?.amountAtomic == tiny.amountAtomic }
            precondition(!one.changed && !two.changed && !order.changed)
            let visible = try holding(0, amount: "2000000000000000000", native: true, decimals: 18)
            model.update(.init(walletID: "public-fixture", holdings: [visible, b], currency: "USD",
                               total: 50, filter: filter, query: "", formattingLocale: "en_US", sortingLocale: "en_US"))
            try await waitUntil { first.value.nativeSummary.contains("2") && model.totalText == "$50.00" }
            precondition(one.changed && !two.changed && !order.changed)
            precondition(first === model.cell(a.id) && untouched === model.cell(b.id))
            let added = try holding(2, network: "bitcoin", native: true)
            model.update(input([added, visible, b], filter: filter))
            try await waitUntil { model.layout.first?.id == added.id }
            precondition(order.changed && !two.changed)
            model.update(input([visible, b, added], filter: filter))
            try await waitUntil { model.layout.last?.id == added.id }
            precondition(model.cell(a.id) === first && !two.changed)
        }
        print("PASS: flat/grouped stable cells, unchanged observation, exact sub-display quantities, coherent totals, insertions and reordering")
    }

    static func verifySwapPickerBalances() async throws {
        func network(_ id: UInt64, _ chain: OathImportChain, _ decimals: Int) -> OathSwapNetwork {
            let native = OathLiFiToken(chainId: id, address: "native-fixture", symbol: "COIN", name: "Coin",
                                       decimals: decimals, logoURI: nil, verificationStatus: nil)
            return .init(id: id, chain: chain, family: chain.isEVM ? "EVM" : "SVM", nativeToken: native)
        }
        func asset(_ network: OathSwapNetwork, _ reference: String, _ decimals: Int) -> OathSwapAsset {
            let token = OathLiFiToken(chainId: network.id, address: reference, symbol: "USDT", name: "Tether",
                                      decimals: decimals, logoURI: nil, verificationStatus: nil)
            return .init(network: network, token: token, walletReference: reference)
        }
        let eth = network(1, .ethereum, 18), bnb = network(56, .bnb, 18), sol = network(900, .solana, 9)
        let arc = network(5042, .arc, 6)
        let contract = "0x" + String(repeating: "ab", count: 20)
        let mint = "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB"
        let zeroContract = "0x" + String(repeating: "de", count: 20)
        let token = asset(eth, contract, 6), otherChain = asset(bnb, contract, 18), solToken = asset(sol, mint, 6)
        let native = OathSwapAsset(network: arc, token: arc.nativeToken, walletReference: "native")
        let first = try holding(1, amount: "2000000", pending: 2, decimals: 6, account: "one", rate: "0.8", reference: contract.uppercased())
        let second = try holding(1, amount: "7000000", decimals: 6, account: "two", rate: "0.8", reference: contract)
        let bridged = try holding(1, amount: "13000000000000000000", network: "bnb", decimals: 18, reference: contract)
        let spl = try holding(2, network: "solana", decimals: 6, reference: mint)
        let nativeHolding = try holding(3, network: "arc", native: true, decimals: 18)
        let zero = try holding(4, amount: "0", decimals: 6, account: "one", reference: zeroContract)
        let preview = Holding.catalogPreview(account: .init(id: "one", walletID: "fixture", networkID: "ethereum",
            address: "public", derivationPath: ""), address: "public", assetID: "preview", reference: "0xbeef",
            name: "Preview", symbol: "USDT", logo: nil)
        let holdings = [second, first, bridged, spl, nativeHolding, zero, preview]
        func balances(_ side: OathSwapDraft.Side, sender: String? = nil) -> OathSwapPickerBalances {
            .init(networks: [eth, bnb, sol, arc], holdings: holdings, side: side, senderID: sender) { chain in
                chain == .ethereum ? ["one", "two"] : ["fixture-" + chain.id]
            }
        }
        let pay = balances(.pay), receive = balances(.receive, sender: "two")
        precondition(pay.walletOrder == [token.walletKey, otherChain.walletKey, solToken.walletKey, native.walletKey, asset(eth, zeroContract, 6).walletKey])
        precondition(pay.holdings[token.walletKey]?.id == second.id && receive.holdings[token.walletKey]?.id == second.id)
        precondition(receive.holdings[otherChain.walletKey]?.id == bridged.id, "Select the destination chain's receiving account")
        precondition(pay.holdings[asset(eth, contract, 18).walletKey] == nil)
        precondition(pay.holdings[asset(sol, mint.lowercased(), 6).walletKey] == nil)
        precondition(pay.holdings[asset(eth, "0xbeef", 0).walletKey] == nil)
        precondition(pay.holdings[asset(eth, zeroContract, 6).walletKey]?.amountAtomic == "0")
        precondition(pay.matchingNames("Token 1", on: eth.id) == [token.walletKey])
        let initial = [native.walletKey: native, token.walletKey: token, otherChain.walletKey: otherChain]
        let listings = [sol.id: [solToken.walletKey: solToken]]
        let wallet = pay.assets(starter: initial, listings: listings, excluding: token.id, query: "")
        precondition(wallet.map(\.id) == [otherChain.id, solToken.id, native.id, asset(eth, zeroContract, 6).id])
        let delisted = pay.assets(starter: initial, listings: [eth.id: [:]], excluding: nil, query: contract)
        precondition(delisted.map(\.walletKey) == [token.walletKey, otherChain.walletKey])
        precondition(delisted.first?.token.name == second.name && delisted.first?.walletDiscovered == true)
        precondition(pay.assets(starter: initial, listings: listings, excluding: nil, query: "Solana").map(\.id) == [solToken.id])
        let format = OathAssetAmountFormat(locale: Locale(identifier: "en_US"), selectedCurrencyCode: "EUR")
        let picker = OathHomeAssetPresentation(holding: pay.holdings[token.walletKey]!, format: format)
        let home = try await OathHomePortfolioBuilder().build(input([second], currency: "EUR"))
        precondition(home.rows.first == picker && picker.nativeSummary == "7 T1" && picker.fiat == "€70.00")
        precondition(picker.unitPrice == "€10.00" && picker.holding.pendingTransactionCount == 0)
        var quoted = token.token
        quoted.priceUSD = try JSONDecoder().decode(OathLiFiToken.Price.self, from: Data("\"12.5\"".utf8))
        let priced = OathSwapAsset(network: eth, token: quoted, walletReference: token.walletReference)
        precondition(priced.unitPrice(currency: "EUR", exchangeRate: 0.8) == 10)
        precondition(priced.unitPrice(currency: "EUR", exchangeRate: nil) == nil && priced.unitPrice(currency: "USD", exchangeRate: nil) == 12.5)
        print("PASS: Swap Pay/Receive use complete inventory with exact account/asset balances, zero balances and independent ordering")
    }

    @MainActor static func main() async throws {
        try await verifySwapResponsiveness()
        try await verifySwapPickerBalances()
        try await verifyWalletTokenDiscovery()
        try await verifyRowPublication()
        try verifyNativePickerDisplayEquality()
        try await verifyRefreshPublication()
        try await verifyManagedVisibility()
        try await verifyLiveAssetFilters()
        let matrix = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        precondition(Set(matrix.keys) == Set(OathImportChain.enabledCases.map(\.id)), "Every enabled chain must have executable refresh coverage; disabled chains must not be in the matrix")
        precondition(matrix.values.allSatisfy { !$0.isEmpty })
        print("PASS: executable balance-refresh coverage matches all \(matrix.count) enabled production chains")

        // Search uses all persisted holdings, independently of Home visibility.
        // Regress the reported zero-balance 0G case for every enabled chain.
        let nativeCoins = try OathImportChain.enabledCases.enumerated().map {
            try holding($0.offset, amount: "0", network: $0.element.id, native: true)
        }
        var hideZero = PortfolioFilter(); hideZero.hidesZeroBalances = true
        var browseInput = input(nativeCoins, filter: hideZero)
        browseInput.hiddenAssetIDs = Set(nativeCoins.map(\.assetID))
        let browseBuilder = OathHomePortfolioBuilder()
        let browse = try await browseBuilder.build(browseInput)
        precondition(browse.rows.isEmpty)
        precondition(browse.searchRows.count == nativeCoins.count)
        for chain in OathImportChain.enabledCases {
            let scope = OathAssetSearchScope(chain: chain)
            let scoped = browse.searchRows.filter { scope.includes(networkID: $0.holding.networkID) }
            precondition(scoped.count == 1 && scoped[0].holding.reference == "native", chain.id)
            precondition(scoped[0].holding.amountAtomic == "0", "Filtering must preserve observed quantities")
        }
        print("PASS: all \(nativeCoins.count) selected chains retain native coins in production Home search, including zero/hidden 0G")

        // Fresh/imported/restored portfolios share the same empty projection.
        // Discovery alone is not user selection, even with an observed zero.
        let empty = try await browseBuilder.build(input(nativeCoins))
        precondition(empty.rows.isEmpty && empty.eligibleAssetCount == 0)
        for (index, chain) in OathImportChain.enabledCases.enumerated() {
            let funded = try holding(index, amount: "1", network: chain.id, native: true, decimals: 18, price: nil)
            let historical = try holding(index, amount: "0", network: chain.id, activity: 1, native: true)
            let pending = try holding(index, amount: "0", network: chain.id, pending: 1, native: true)
            var selected = try holding(index, amount: "0", network: chain.id, native: true)
            selected.homeTracked = true
            for candidate in [funded, historical, pending, selected] {
                let result = try await browseBuilder.build(input([candidate]))
                precondition(result.rows.count == 1 && result.eligibleAssetCount == 1, chain.id)
            }
        }
        let selectionModel = OathHomePortfolioModel()
        let unused = try holding(0, amount: "0", native: true)
        try selectionModel.publish(try await selectionModel.prepare(input([unused])))
        precondition(selectionModel.rows.isEmpty && selectionModel.hasPrepared)
        var selected = unused; selected.homeTracked = true
        selectionModel.update(input([selected]))
        try await waitUntil { selectionModel.rows.count == 1 && selectionModel.eligibleAssetCount == 1 }
        selectionModel.update(input([unused]))
        try await waitUntil { selectionModel.rows.isEmpty && selectionModel.eligibleAssetCount == 0 }
        var networkFilter = PortfolioFilter(); networkFilter.networkIDs = ["bitcoin"]
        try selectionModel.publish(try await selectionModel.prepare(input([selected], filter: networkFilter)))
        precondition(selectionModel.rows.isEmpty && selectionModel.eligibleAssetCount == 1,
                     "A filtered portfolio offers Reset, not the unfunded-wallet prompt")
        selectionModel.update(input(nativeCoins, wallet: "another-empty-wallet"))
        try await waitUntil { selectionModel.hasPrepared && selectionModel.eligibleAssetCount == 0 }
        precondition(selectionModel.rows.isEmpty, "Manual visibility must not leak across wallets")
        selectionModel.cancel()
        print("PASS: unused wallets stay empty; exact positive, historical, pending and manually selected assets appear on every enabled chain; filter emptiness and wallet switches stay distinct")

        let priceBuilder = OathHomePortfolioBuilder()
        func quote(_ value: String?, _ time: Double, amount: String = "123456789", rate: String? = "1") throws -> Holding {
            try holding(1, amount: amount, price: value, rate: rate, priceTimestamp: time)
        }
        let saved = try await priceBuilder.build(input([quote("12.5", 1)]))
        precondition(saved.rows[0].unitPrice == "$12.50")
        let lower = try await priceBuilder.build(input([quote("12.4", 2)]))
        precondition(lower.rows[0].unitPrice == "$12.40")
        let same = try await priceBuilder.build(input([quote("12.4", 3)]))
        precondition(same.rows == lower.rows && same.formattedRowCount == 0,
                     "Equal-price observations preserve visible rows and cached formatting")
        let higher = try await priceBuilder.build(input([quote("12.6", 4)]))
        precondition(higher.rows[0].unitPrice == "$12.60")
        let missing = try await priceBuilder.build(input([quote(nil, 5)]))
        precondition(missing.rows[0].unitPrice == nil)
        let recovered = try await priceBuilder.build(input([quote("12.5", 6)]))
        precondition(recovered.rows[0].unitPrice == "$12.50")
        let noFX = try await priceBuilder.build(input([quote("12.5", 6, rate: nil)]))
        precondition(noFX.rows[0].unitPrice == nil, "Never label a USD price as another currency")
        let switchedWallet = try await priceBuilder.build(input([quote("10", 7)], wallet: "different"))
        precondition(switchedWallet.rows[0].unitPrice == "$10.00")
        for invalid in [nil, "NaN", "0", "-1"] as [String?] {
            let result = try await priceBuilder.build(input([quote(invalid, 9)]))
            precondition(result.rows[0].unitPrice == nil, "Missing/invalid quotes are untracked, never zero-price assets")
        }
        print("PASS: unit prices, cached equal quotes, missing/invalid quotes, recovery and wallet changes")
        let treeBuilder = OathHomePortfolioBuilder()
        for network in ["chiliz", "polkadot", "filecoin", "sei", "zerog", "iotex"] {
            let token = try holding(7, network: network)
            for query in [network + " T7", "T7 " + network, "  " + network.uppercased() + "   t7  "] {
                let result = try await treeBuilder.build(input([token], query: query))
                precondition(result.searchRows.map(\.id) == [token.id], "Saved and discovered tokens must match network/symbol words in either order")
            }
            let absent = try await treeBuilder.build(input([token], query: network + " absent"))
            precondition(absent.searchRows.isEmpty)
        }
        print("PASS: six-chain saved-token search preserves discovery word matching")
        let tokenA = try holding(1), coinA = try holding(2, native: true)
        let tokenB = try holding(3, network: "solana"), tokenA2 = try holding(4)
        let anotherAccount = try holding(5, account: "separate-account")
        let treeSource = [tokenA, tokenB, coinA, tokenA2, anotherAccount]
        let flat = try await treeBuilder.build(input(treeSource))
        precondition(flat.treeRows.isEmpty && flat.rows.map(\.id) == treeSource.map(\.id))
        var grouped = PortfolioFilter(); grouped.groupsTokensByChain = true
        let tree = try await treeBuilder.build(input(treeSource, filter: grouped))
        precondition(tree.rows == flat.rows && tree.searchRows == flat.searchRows)
        precondition(tree.formattedRowCount == 0, "Grouping must reuse cached formatting")
        precondition(tree.treeRows.compactMap(\.presentation).map(\.id) == [coinA, tokenA, tokenA2, tokenB, anotherAccount].map(\.id))
        precondition(tree.treeRows[0].hasChildren && !tree.treeRows[0].isChild)
        precondition(tree.treeRows[1].continues && !tree.treeRows[2].continues)
        precondition(tree.treeRows.filter { $0.presentation == nil }.count == 2, "Missing native and separate account get independent headings")
        for retiredKind in ["coins", "tokens"] {
            var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(grouped)) as! [String: Any]
            legacy["kind"] = retiredKind
            let restored = try JSONDecoder().decode(PortfolioFilter.self, from: JSONSerialization.data(withJSONObject: legacy))
            let legacyTree = try await treeBuilder.build(input(treeSource, filter: restored))
            precondition(legacyTree.rows == tree.rows && legacyTree.treeRows == tree.treeRows,
                         "Retired asset-type preferences must not hide native coins or tokens in Home")
        }
        var hiddenTreeInput = input(treeSource, filter: grouped)
        hiddenTreeInput.hiddenAssetIDs = [tokenA.assetID, tokenA2.assetID]
        let hiddenTree = try await treeBuilder.build(hiddenTreeInput)
        precondition(hiddenTree.treeRows.compactMap(\.presentation).map(\.id) == [tokenB, coinA, anotherAccount].map(\.id),
                     "Groups retain the order of their first remaining asset, including native coins")
        let emptyTree = try await treeBuilder.build(input([], filter: grouped))
        precondition(emptyTree.treeRows.isEmpty)
        let restoredFlat = try await treeBuilder.build(input(treeSource))
        precondition(restoredFlat.treeRows.isEmpty && restoredFlat.rows == flat.rows)
        print("PASS: opt-in chain tree, native-first, stable children, missing parents, account isolation, filters and flat restoration")
        let visibilityBuilder = OathHomePortfolioBuilder()
        let rows = try (0..<1_000).map { try holding($0) }
        let source = input(rows)
        var hidden = source
        hidden.hiddenAssetIDs = [rows[0].assetID, rows[1].assetID]
        precondition(hidden != source, "Visibility invalidates the presentation input")
        let hiddenResult = try await visibilityBuilder.build(hidden)
        precondition(hiddenResult.rows.count == rows.count - 2)
        precondition(!hiddenResult.rows.contains { hidden.hiddenAssetIDs.contains($0.holding.assetID) })
        precondition(hiddenResult.searchRows.count == rows.count, "Search can still find hidden assets")
        let shownResult = try await visibilityBuilder.build(source)
        precondition(shownResult.rows.count == rows.count && shownResult.total == hiddenResult.total)
        let visibilityModel = OathHomePortfolioModel()
        try visibilityModel.publish(try await visibilityModel.prepare(hidden))
        precondition(visibilityModel.rows.count == rows.count - 2, "Cold launch respects hidden assets")
        visibilityModel.update(source)
        try await waitUntil { visibilityModel.rows.count == rows.count }
        visibilityModel.update(hidden)
        try await waitUntil { visibilityModel.rows.count == rows.count - 2 }
        visibilityModel.update(input(rows, wallet: "another-wallet"))
        try await waitUntil { visibilityModel.rows.count == rows.count }
        visibilityModel.cancel()
        print("PASS: hide/restore, cold launch, search, valuation and wallet isolation")
        let builder = OathHomePortfolioBuilder()
        let first = try await builder.build(source)
        precondition(first.rows.map(\.id) == rows.map(\.id), "Keep the database's recommended order")
        precondition(first.formattedRowCount == rows.count)
        let format = OathAssetAmountFormat(locale: Locale(identifier: "en_US"), selectedCurrencyCode: "USD")
        for row in first.rows {
            let h = row.holding
            precondition(row.nativeSummary == format.nativeSummary(h.nativeDisplayValue, ticker: h.symbol))
            precondition(row.nativeFull == format.native(h.nativeDisplayValue, ticker: h.symbol))
            precondition(row.fiat == String(format.fiat(.init(native: h.nativeDisplayValue,
                fiat: h.fiatDisplayValue, currencyCode: "USD")).characters))
        }
        let freshness = input(try (0..<1_000).map { try holding($0, timestamp: 2) })
        precondition(source == freshness, "Checkpoints must not invalidate visible content")
        let warm = try await builder.build(freshness)
        precondition(warm.formattedRowCount == 0 && warm.rows == first.rows)
        var changed = rows
        changed[50] = try holding(50, amount: "999999999", timestamp: 3)
        let incremental = try await builder.build(input(changed))
        precondition(incremental.formattedRowCount == 1 && incremental.rows[50].fiat != first.rows[50].fiat)
        precondition(incremental.rows[49] == first.rows[49] && incremental.rows[51] == first.rows[51])

        let pendingBuilder = OathHomePortfolioBuilder()
        _ = try await pendingBuilder.build(input(changed))
        var pendingRows = changed
        pendingRows[50] = try holding(50, amount: "999999999", timestamp: 3, pending: 2)
        precondition(input(pendingRows) != input(changed), "Pending count alone invalidates Home")
        let pendingResult = try await pendingBuilder.build(input(pendingRows))
        precondition(pendingResult.formattedRowCount == 1 && pendingResult.rows[50].holding.pendingTransactionCount == 2)
        precondition(pendingResult.rows[49] == incremental.rows[49])
        let confirmedResult = try await pendingBuilder.build(input(changed))
        precondition(confirmedResult.formattedRowCount == 1 && confirmedResult.rows[50].holding.pendingTransactionCount == 0)
        let pendingModel = OathHomePortfolioModel()
        try pendingModel.publish(try await pendingModel.prepare(input(pendingRows)))
        pendingModel.update(input(changed))
        try await waitUntil { pendingModel.rows[50].holding.pendingTransactionCount == 0 }
        pendingModel.cancel()
        print("PASS: pending badge updates and clears without balance or total activity changes")

        var filter = PortfolioFilter(); filter.sort = .nameDescending
        let filtered = try await builder.build(input(changed, filter: filter, query: "Token 50"))
        precondition(filtered.formattedRowCount == 0, "Filtering should reuse formatted rows")
        precondition(filtered.rows.map(\.id) == filter.applying(to: changed, currency: "USD",
            locale: Locale(identifier: "en_US")).map(\.id))
        precondition(filtered.searchRows.map(\.id) == changed.filter {
            $0.name.contains("50")
        }.map(\.id))
        let localized = try await builder.build(input(changed, currency: "JPY", locale: "ja_JP"))
        precondition(localized.formattedRowCount == rows.count && localized.rows[50].fiat != incremental.rows[50].fiat)
        let switched = try await builder.build(input(changed, wallet: "another-wallet"))
        precondition(switched.formattedRowCount == rows.count)
        _ = try await builder.build(input([rows[0]]))
        let bounded = try await builder.build(input([rows[0], rows[1]]))
        precondition(bounded.formattedRowCount == 1, "Rows removed from the wallet must leave the cache")

        // Match Asset detail's selected-language formatter even when the device
        // language differs. Cover prepared startup, live language switches,
        // cached rows and the empty-wallet zero in every supported language.
        let localizedModel = OathHomePortfolioModel()
        precondition(OathLanguage.allCases.count == 57)
        for currency in ["JOD", "USD", "EUR", "JPY"] {
            for language in OathLanguage.allCases {
                let preference = OathLanguagePreference(rawValue: language.rawValue)!
                let locale = preference.resolve(preferredLanguages: ["en-US"]).locale
                precondition(locale == language.locale, "Explicit app language overrides device language")
                let source = input([rows[0]], currency: currency, locale: locale.identifier)
                let detailFormat = OathAssetAmountFormat(locale: locale, selectedCurrencyCode: currency)
                let expectedTotal = detailFormat.fiat(.init(native: nil, fiat: 25, currencyCode: currency))
                let expectedRow = String(detailFormat.fiat(.init(native: rows[0].nativeDisplayValue,
                    fiat: rows[0].fiatDisplayValue, currencyCode: currency)).characters)
                try localizedModel.publish(try await localizedModel.prepare(source))
                precondition(localizedModel.total == expectedTotal && localizedModel.rows[0].fiat == expectedRow,
                             "Startup must match Asset detail for \(language.rawValue)/\(currency)")
                localizedModel.update(input([rows[0]], currency: currency, locale: "en_US"))
                let deviceTotal = OathAssetAmountFormat(locale: Locale(identifier: "en_US"),
                    selectedCurrencyCode: currency).fiat(.init(native: nil, fiat: 25, currencyCode: currency))
                try await waitUntil { localizedModel.total == deviceTotal }
                localizedModel.update(source)
                try await waitUntil { localizedModel.total == expectedTotal && localizedModel.rows[0].fiat == expectedRow }
                let zero = try await builder.build(.init(walletID: source.walletID, holdings: [], currency: currency,
                    total: .zero, filter: .init(), query: "", formattingLocale: locale.identifier,
                    sortingLocale: locale.identifier))
                precondition(zero.total == detailFormat.fiat(.unavailable),
                             "Empty Home and fallback must share selected-language zero formatting")
            }
        }
        localizedModel.cancel()
        let arabic = OathAssetAmountFormat(locale: OathLanguage.arabic.locale, selectedCurrencyCode: "JOD")
        precondition(String(arabic.fiat(.init(native: nil, fiat: 25, currencyCode: "JOD")).characters).contains("د.أ."))
        print("PASS: startup, language changes, Home rows/totals and zero fallback match Asset detail across 57 languages and four currencies")

        // Exercise the actual observation/publication path. A single chain's
        // result is visible before any other chain has updated its balance.
        let model = OathHomePortfolioModel()
        let btc = try holding(0, network: "bitcoin"), eth = try holding(1)
        try model.publish(try await model.prepare(input([btc, eth])))
        precondition(model.hasPrepared && model.rows.count == 2, "Local rows must be ready before revealing Home")
        model.cancel() // Lock/Face ID's inactive transition must retain saved rows.
        precondition(model.hasPrepared && model.rows.count == 2, "A lock cannot erase display metadata")
        model.update(input([btc, eth]))
        try await waitUntil { model.rows.count == 2 }
        let updatedBTC = try holding(0, amount: "200000000", network: "bitcoin")
        model.update(input([updatedBTC, eth]))
        try await waitUntil { model.rows.first?.holding.amountAtomic == "200000000" }
        precondition(model.rows[1].holding == eth, "Do not wait for other chains to finish")

        // Thousands of real formatter/Decimal operations while MainActor keeps
        // servicing another task. This catches accidentally moving the builder
        // back onto MainActor without launching the app or a simulator.
        let large = try (0..<5_000).map { try holding($0) }
        let started = ContinuousClock.now
        model.update(input(large, wallet: "large-wallet"))
        var heartbeats = 0
        while model.rows.count != large.count {
            precondition(ContinuousClock.now - started < .seconds(30))
            heartbeats += 1
            try await Task.sleep(for: .milliseconds(2))
        }
        precondition(heartbeats > 1, "MainActor must stay available during presentation work")
        print("Background preparation: 5,000 rows in \(ContinuousClock.now - started); MainActor serviced \(heartbeats) heartbeats")

        // A burst is replaced by its latest state, including wallet, currency,
        // query and filter. No stale output may publish after cancellation.
        model.update(input(large, currency: "EUR", locale: "de_DE"))
        for _ in 0..<100 { model.update(input([btc], wallet: "obsolete-wallet")) }
        model.update(input([eth], wallet: "final-wallet", currency: "JPY", locale: "ja_JP"))
        precondition(model.rows.isEmpty, "Never expose another wallet while switching")
        try await waitUntil { model.rows.count == 1 && model.rows.first?.id == eth.id }
        precondition(model.walletID == "final-wallet" && model.rows.first?.fiat.contains("$") == false)
        let finalRows = model.rows
        model.update(input(large, wallet: "final-wallet"))
        model.cancel()
        try await Task.sleep(for: .milliseconds(50))
        precondition(model.rows == finalRows, "Cancelled work must not publish")
        model.update(input([updatedBTC], wallet: "resumed-wallet"))
        try await waitUntil { model.rows.first?.id == updatedBTC.id }
        model.cancel()
        let obsolete = try await model.prepare(input([eth], wallet: "obsolete-wallet"))
        precondition(model.walletID == "resumed-wallet", "Preparation must not replace the displayed wallet before commit")
        model.cancel()
        do { try model.publish(obsolete); preconditionFailure("Cancelled preparation published") }
        catch is CancellationError { }
        model.reset()
        precondition(!model.hasPrepared && model.rows.isEmpty && model.walletID == nil, "Reset removes retained presentation data")
        print("PASS: exact formatting, cached updates, timestamp-only suppression, filtering, locale/currency changes, cache eviction, progressive chain updates, responsive MainActor, burst coalescing, wallet switches and cancellation")
    }
}
