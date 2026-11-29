import Foundation
import OathAnkr
import OathBitcoin
import OathDatabase
import Synchronization

private let tetherContract = "0x96fb784986284cb6d4a8da6dd50dd7e85ef38f5d"
private let unknownContract = "0x" + String(repeating: "9", count: 40)

private final class SearchCatalogProvider: URLProtocol, @unchecked Sendable {
    struct Activity: Sendable {
        var active = 0
        var peak = 0
        var chains: [UInt64] = []
    }
    static let bodies = Mutex<[UInt64: Data]>([:])
    static let activity = Mutex(Activity())
    static let failure = Mutex<UInt64?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(request.httpMethod == "GET" && url.path == "/v1/tokens")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let chain = UInt64(query.first { $0.name == "chains" }!.value!)!
        Self.activity.withLock { $0.active += 1; $0.peak = max($0.peak, $0.active); $0.chains.append(chain) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { [self] in
            let failed = Self.failure.withLock { $0 == chain }
            let data = failed ? Data("{\"message\":\"Catalog temporarily unavailable\"}".utf8) : Self.bodies.withLock { $0[chain]! }
            Self.activity.withLock { $0.active -= 1 }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: failed ? 503 : 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

private final class WalletTokenProvider: URLProtocol, @unchecked Sendable {
    static let calls = Mutex(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        if url.path == "/v1/chains" {
            precondition(request.httpMethod == "GET")
            let bundled = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))) as! [String: Any]
            let bytes = try! JSONSerialization.data(withJSONObject: ["chains": bundled["chains"]!])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path == "/quote" {
            precondition(request.httpMethod == "POST")
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 404,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"code":"NO_ROUTE"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if url.path == "/v1/advanced/routes" || url.path == "/v1/quote" {
            precondition(request.httpMethod == (url.path == "/v1/quote" ? "GET" : "POST"))
            let error: [String: Any] = ["code": 1011, "message": "Token 56-\(unknownContract) is invalid or in deny list."]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: error))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        precondition(request.httpMethod == "GET" && url.path == "/v1/token", "Unexpected fixture request: \(request.httpMethod ?? "none") \(url.path)")
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        precondition(query["chain"] == "56" && query.count == 2)
        Self.calls.withLock { $0 += 1 }
        let missing = query["token"] == unknownContract
        let json: [String: Any] = missing ?
            ["code": 1003, "message": "Could not find token '\(unknownContract)' on chain '56' (\(unknownContract))"] :
            ["chainId": 56, "address": tetherContract, "symbol": "USDT.C", "name": "Tether USD (Bridge TC20)",
             "decimals": 6, "verificationStatus": "flagged", "priceUSD": "0.28"]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: missing ? 404 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension CheckHomePortfolio {
    private static func verifySwapAccountFunding(networks: [OathSwapNetwork]) async throws {
        for network in networks {
            let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            let small = try holding(0, amount: "16473", network: network.chain.id, native: true,
                decimals: native.token.decimals, account: "small")
            let large = try holding(1, amount: "38305", network: network.chain.id, native: true,
                decimals: native.token.decimals, account: "large")
            let equal = try holding(2, amount: "38305", network: network.chain.id, native: true,
                decimals: native.token.decimals, account: "equal")
            let invalid = try holding(3, amount: "unknown", network: network.chain.id, native: true,
                decimals: native.token.decimals, account: "invalid")
            let rows = [invalid, equal, small, large]
            let pay = OathSwapPickerBalances(networks: [network], holdings: rows, side: .pay, senderID: nil) {
                _ in ["invalid", "small", "large", "equal"]
            }
            precondition(pay.holdings[native.walletKey] == large, "A smaller funded account masked available funds on \(network.chain.id)")
            let receive = OathSwapPickerBalances(networks: [network], holdings: rows, side: .receive, senderID: "small") {
                _ in ["small", "large"]
            }
            precondition(receive.holdings[native.walletKey] == small, "Pay account selection must not redirect receiving")
            let scoped = OathSwapPickerBalances(networks: [network], holdings: rows, side: .pay, senderID: nil) { _ in ["small"] }
            precondition(scoped.holdings[native.walletKey] == small, "Never escape a selected account scope or sum independent accounts")
        }
        // Different provider precisions for the same native asset must compare
        // exact units. No Double/fiat rounding and no raw-integer comparison.
        let low = try holding(0, amount: "900000000000000000", native: true, decimals: 18)
        let high = try holding(1, amount: "1000000", native: true, decimals: 6)
        precondition(OathSwapPickerBalances.prefers(high, over: low))
        precondition(!OathSwapPickerBalances.prefers(low, over: high))
        let adjacent = try holding(2, amount: "1000000000000000001", native: true, decimals: 18)
        precondition(OathSwapPickerBalances.prefers(adjacent, over: high))

        let network = networks.first { $0.chain == .bitcoin }!
        let asset = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
        let descriptor = try BitcoinKeys.wallet(seed: Data(0..<32))
        let branch = descriptor.branches.first { $0.type == .nativeSegwit && $0.change == 0 }!
        let changeBranch = descriptor.branches.first { $0.type == .nativeSegwit && $0.change == 1 }!
        let primary = try BitcoinKeys.addresses(branch: branch, range: 0..<1)[0]
        let receiving = try BitcoinKeys.addresses(branch: branch, range: 7..<8)[0]
        let change = try BitcoinKeys.addresses(branch: changeBranch, range: 4..<5)[0]
        let account = AccountRecord(id: "btc", walletID: "owned", networkID: "bitcoin", address: primary.address, derivationPath: primary.path)
        let scope = OathSwapWalletInventory.Scope(wallet: "owned", accounts: [account], selection: nil)
        let rows = [try holding(0, amount: "38305", network: "bitcoin", native: true, decimals: 8, account: "btc")]
        let builder = OathSwapWalletInventoryBuilder()
        let validate: @Sendable (String, OathImportChain) -> Bool = { OathScanAddress.decode($0, chain: $1) != nil }
        let prepared = try await builder.prepare(scope, networks: [network], holdings: rows, source: asset.walletKey,
            bitcoinAddresses: ["btc": [change.address, receiving.address, primary.address, change.address], "foreign": ["invalid"]], validate: validate)
        let expected = ([primary.address] + [receiving.address, change.address].sorted()).joined(separator: ";")
        precondition(prepared.quoteSender(for: asset) == expected)
        precondition(prepared.sender(for: asset)?.id == "btc" && prepared.pay.holdings[asset.walletKey]?.amountAtomic == "38305")
        let reordered = try await builder.prepare(scope, networks: [network], holdings: rows, source: asset.walletKey,
            bitcoinAddresses: ["btc": [receiving.address, change.address]], validate: validate)
        precondition(reordered.quoteSender(for: asset) == expected, "Address ordering changed quote identity")
        let wrongWallet = try await builder.prepare(.init(wallet: "other", accounts: [account], selection: nil),
            networks: [network], holdings: rows, source: asset.walletKey,
            bitcoinAddresses: ["btc": [receiving.address]], validate: validate)
        precondition(wrongWallet.quoteSender(for: asset) == nil && wrongWallet.quoteSenders.isEmpty)
        print("PASS: best-funded account selection on \(networks.count) swap networks, exact precision, account isolation, stable Bitcoin HD quote pool")
    }

    private static func verifyPickerSearch(networks: [OathSwapNetwork], tokens: [String: [OathLiFiToken]],
                                           evm: [UInt64: OathImportChain],
                                           canonical: @escaping @Sendable (String, OathImportChain) -> String?) async throws {
        let suite = "OathPickerChecks." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let payKey = OathSwapPickerPreference.key(for: .pay), receiveKey = OathSwapPickerPreference.key(for: .receive)
        precondition(payKey != receiveKey)
        let available = networks.map(\.id)
        preferences.set(String(available[0]), forKey: payKey)
        preferences.set(OathSwapPickerPreference.wallet, forKey: receiveKey)
        let reopened = UserDefaults(suiteName: suite)!
        precondition(OathSwapPickerPreference.networkID(saved: reopened.string(forKey: payKey)!, available: available, fallback: nil) == available[0])
        precondition(OathSwapPickerPreference.networkID(saved: reopened.string(forKey: receiveKey)!, available: available, fallback: available[1]) == nil)
        preferences.set(String(available[1]), forKey: receiveKey)
        precondition(preferences.string(forKey: payKey) == String(available[0]))
        precondition(OathSwapPickerPreference.networkID(saved: "removed", available: available, fallback: available[1]) == available[1])
        precondition(OathSwapPickerPreference.networkID(saved: String(available[0]), available: [], fallback: nil) == nil)

        var native: [OathSwapAsset.WalletKey: OathSwapAsset] = [:]
        var remote: [UInt64: OathSwapAsset] = [:]
        struct Envelope: Encodable { let tokens: [String: [OathLiFiToken]] }
        for network in networks {
            let asset = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            native[asset.walletKey] = asset
            var rows = [network.nativeToken]
            if let token = tokens[String(network.id)]?.first(where: { !network.isNative($0.address) }),
               let reference = canonical(token.address, network.chain) {
                let discovery = OathLiFiToken(chainId: network.id, address: token.address, symbol: "DISCOVERY",
                    name: "Catalog discovery fixture", decimals: token.decimals, logoURI: nil, verificationStatus: "verified")
                rows.append(discovery)
                remote[network.id] = .init(network: network, token: discovery, walletReference: reference)
            }
            let encoded = try JSONEncoder().encode(Envelope(tokens: [String(network.id): rows]))
            SearchCatalogProvider.bodies.withLock { $0[network.id] = encoded }
        }
        precondition(remote.count > 15)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SearchCatalogProvider.self]
        let catalog = OathLiFiCatalog(session: .init(configuration: config), evm: evm, canonical: canonical)
        let worker = OathSwapWalletSearch()
        // No selected asset/network or balance is allowed to restrict Wallet search.
        for network in networks {
            let results = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
                listings: [:], details: [:], excluding: nil, query: network.nativeToken.symbol, catalog: catalog)
            precondition(results.contains { $0.walletKey == native.values.first { $0.network.id == network.id }!.walletKey })
        }
        precondition(SearchCatalogProvider.activity.withLock { $0.chains.isEmpty }, "Cached search must not wait for networking")
        let updates = Mutex(0), failures = Mutex(0)
        await worker.loadCatalogs(networks: networks, catalog: catalog) { failed in
            updates.withLock { $0 += 1 }
            if failed { failures.withLock { $0 += 1 } }
        }
        precondition(SearchCatalogProvider.activity.withLock { Set($0.chains) == Set(available) && $0.peak <= 3 && $0.peak > 1 })
        precondition(updates.withLock { $0 } == networks.count + 1 && failures.withLock { $0 } == 0)
        let found = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
            listings: [:], details: [:], excluding: nil, query: "DISCOVERY", catalog: catalog)
        precondition(Set(found.map(\.walletKey)) == Set(remote.values.map(\.walletKey)))
        precondition(Set(found.map(\.id)).count == found.count)
        let ethereum = networks.first { $0.chain == .ethereum }!
        let ether = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
            listings: [:], details: [:], excluding: nil, query: "ETH", catalog: catalog)
        precondition(ether.contains { $0.network.id == ethereum.id && $0.isNative })
        precondition(!ether.contains { $0.symbol == "DISCOVERY" }, "A chain name match must not include every token on that chain")
        for side in [OathSwapDraft.Side.pay, .receive] {
            let excluded = side == .receive ? found[0].id : nil
            let matches = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
                listings: [:], details: [:], excluding: excluded, query: "Catalog discovery", catalog: catalog)
            precondition(matches.count == found.count - (excluded == nil ? 0 : 1))
            precondition(matches.allSatisfy { $0.id != excluded })
        }
        let cleared = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
            listings: [:], details: [:], excluding: nil, query: "", catalog: catalog)
        precondition(cleared.isEmpty, "Clearing Wallet search must return to holdings")
        // Identical EVM contracts on separate networks must remain separate search results.
        if let identical = Dictionary(grouping: found.filter { $0.network.family == "EVM" }, by: \.walletReference)
            .values.first(where: { $0.count > 1 }) {
            let exact = try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
                listings: [:], details: [:], excluding: nil, query: identical[0].token.address, catalog: catalog)
            precondition(Set(exact.map(\.walletKey)).isSuperset(of: Set(identical.map(\.walletKey))))
        } else { preconditionFailure("Fixtures must cover matching contracts across networks") }
        precondition(SearchCatalogProvider.activity.withLock { $0.chains.count } == networks.count, "Keystrokes must not refetch catalogs")
        let scoped = try await worker.networkAssets(balances: .empty, network: found[0].network.id, listing: [found[0]],
            details: [:], excluding: nil, query: "DISCOVERY", catalog: catalog)
        precondition(scoped == [found[0]])

        // A failing network preserves bundled matches and never hides successful chains.
        SearchCatalogProvider.failure.withLock { $0 = networks[0].id }
        let partial = OathSwapWalletSearch()
        let failingCatalog = OathLiFiCatalog(session: .init(configuration: config), evm: evm, canonical: canonical)
        await partial.loadCatalogs(networks: networks, catalog: failingCatalog) { failed in
            if failed { failures.withLock { $0 += 1 } }
        }
        let fallback = try await partial.catalogAssets(balances: .empty, networks: networks, starter: native,
            listings: [:], details: [:], excluding: nil, query: networks[0].nativeToken.symbol, catalog: failingCatalog)
        precondition(fallback.contains { $0.network.id == networks[0].id && $0.isNative })
        let remaining = try await partial.catalogAssets(balances: .empty, networks: networks, starter: native,
            listings: [:], details: [:], excluding: nil, query: "DISCOVERY", catalog: failingCatalog)
        precondition(Set(remaining.map(\.walletKey)) == Set(remote.values.filter { $0.network.id != networks[0].id }.map(\.walletKey)))
        precondition(failures.withLock { $0 } > 0)
        SearchCatalogProvider.failure.withLock { $0 = nil }

        SearchCatalogProvider.activity.withLock { $0 = .init() }
        let cancellationWorker = OathSwapWalletSearch()
        let cancellationCatalog = OathLiFiCatalog(session: .init(configuration: config), evm: evm, canonical: canonical)
        let cancelledUpdates = Mutex(0)
        let hydration = Task {
            await cancellationWorker.loadCatalogs(networks: networks, catalog: cancellationCatalog) { _ in
                cancelledUpdates.withLock { $0 += 1 }
            }
        }
        while SearchCatalogProvider.activity.withLock({ $0.chains.count }) < 3 { await Task.yield() }
        hydration.cancel()
        let updatesAtCancellation = cancelledUpdates.withLock { $0 }
        await hydration.value
        precondition(SearchCatalogProvider.activity.withLock { $0.chains.count } == 3)
        precondition(cancelledUpdates.withLock { $0 } == updatesAtCancellation)
        let cancelled = Task {
            try await worker.catalogAssets(balances: .empty, networks: networks, starter: native,
                listings: [:], details: [:], excluding: nil, query: "DISCOVERY", catalog: catalog)
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancelled searches must not publish") }
        catch is CancellationError { }
        print("PASS: persisted Pay/Receive filters; all \(networks.count) Wallet search networks, unheld assets, exact identities, bounded parallel refresh, partial failure and cancellation")
    }

    static func verifyWalletTokenDiscovery() async throws {
        let bundle = URL(fileURLWithPath: CommandLine.arguments[2])
        struct Bundled: Decodable { let chains: [OathLiFiChains.Chain]; let tokens: [String: [OathLiFiToken]] }
        let starter = try JSONDecoder().decode(Bundled.self, from: Data(contentsOf: bundle))
        let evm = Dictionary(uniqueKeysWithValues: EVMSendNetwork.allCases.filter { !$0.isTestnet }.compactMap { evm in
            OathImportChain(rawValue: evm.rawValue).map { (evm.chainID, $0) }
        })
        let networks = OathLiFiChains(chains: .init(values: starter.chains)).supported(evm: evm)
        precondition(networks.count == starter.chains.count && Set(networks.map(\.family)) == ["EVM", "MVM", "SVM", "STL", "TVM", "UTXO"])
        try await verifySwapAccountFunding(networks: networks)
        let canonical: @Sendable (String, OathImportChain) -> String? = { try? TokenDiscoveryNetworks.canonical($0, network: $1.id) }
        try await verifyPickerSearch(networks: networks, tokens: starter.tokens, evm: evm, canonical: canonical)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WalletTokenProvider.self]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = OathLiFiCatalog(session: .init(configuration: config), evm: evm, directory: directory, canonical: canonical)
        var reported: OathSwapAsset?
        for network in networks {
            let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            let reference = network.chain.isEVM ? tetherContract : starter.tokens[String(network.id)]?.first?.address ?? tetherContract
            var nativeHolding = try holding(0, amount: "0", network: network.chain.id, native: true, decimals: native.token.decimals)
            nativeHolding.homeTracked = true
            var local = try holding(1, amount: "100084503606", network: network.chain.id, decimals: 6, price: nil,
                                    reference: reference, name: "Tether", symbol: "ՍSDT")
            local.homeVerified = false
            let empty = try holding(1, amount: "0", network: network.chain.id, decimals: 6, account: "empty", price: nil, reference: reference)
            var filter = PortfolioFilter()
            filter.hidesUnverifiedTokens = false
            let rows = [empty, nativeHolding, local]
            for side in [OathSwapDraft.Side.pay, .receive] {
                let balances = OathSwapPickerBalances(networks: [network], holdings: rows,
                    side: side, senderID: local.accountID) { _ in ["empty", local.accountID] }
                let list = balances.assets(starter: [:], listings: [network.id: [:]], excluding: nil, query: "")
                guard network.chain.supportsTokens else { precondition(list.map(\.id) == [native.id]); continue }
                let token = list.first { !$0.isNative }!
                precondition(list.count == 2 && token.walletDiscovered == true && token.walletKey.reference == canonical(reference, network.chain))
                precondition(token.token.verificationStatus == nil && token.token.priceUSD == nil && balances.holdings[token.walletKey] == local)
                let cold = balances.assets(starter: [:], listings: [:], excluding: nil, query: "Tether")
                precondition(cold.map(\.walletKey) == [token.walletKey])
                precondition(balances.assets(starter: [:], listings: [:], excluding: token.id, query: "Tether").isEmpty)
                let searched = await provider.search([native], query: reference, excludedID: nil, held: balances.walletOrder, walletAssets: list)
                precondition(searched.map(\.walletKey) == [token.walletKey])
                let again = await provider.search([native, token], query: "", excludedID: nil, held: balances.walletOrder, walletAssets: list)
                precondition(Set(again.map(\.id)).count == 2 && again.count == 2)
                if network.chain == .bnb { reported = token }
            }
            // All Home display choices may remove these rows from Home, but
            // neither side of Swap accepts that filtered list as its inventory.
            filter.networkIDs = ["not-this-network"]
            filter.hidesZeroBalances = true
            filter.hidesUnverifiedTokens = true
            filter.minimumValue = 1000
            filter.rangeCurrency = "USD"
            filter.sort = .nameDescending
            filter.groupsTokensByChain = true
            precondition(filter.homeHoldings(rows, hidden: [local.assetID], currency: "USD", locale: .current).rows.isEmpty)
            for side in [OathSwapDraft.Side.pay, .receive] {
                let independent = OathSwapPickerBalances(networks: [network], holdings: rows,
                    side: side, senderID: local.accountID) { _ in [local.accountID] }
                let all = independent.assets(starter: [:], listings: [:], excluding: nil, query: "")
                precondition(all.contains { $0.isNative })
                precondition(all.contains { !$0.isNative } == network.chain.supportsTokens)
            }
        }
        let token = reported!
        async let first = provider.walletTokenDetail(for: token)
        async let second = provider.walletTokenDetail(for: token)
        let (one, two) = await (first, second)
        precondition(one?.token.verificationStatus == "flagged" && one?.symbol == "USDT.C" && one?.token.priceUSD == nil && one == two &&
                     one?.walletKey == token.walletKey && WalletTokenProvider.calls.withLock { $0 } == 1)
        let reopened = OathLiFiCatalog(session: .init(configuration: config), evm: evm, directory: directory, canonical: canonical)
        let disk = await reopened.walletTokenDetail(for: token)
        precondition(disk == one && WalletTokenProvider.calls.withLock { $0 } == 1)
        let other = OathLiFiToken(chainId: 56, address: "0x55d398326f99059ff775485246999027b3197955", symbol: "USDT", name: "Tether",
                                  decimals: 18, logoURI: nil, verificationStatus: "verified")
        let distinct = OathSwapAsset(network: token.network, token: other, walletReference: other.address)
        let wrongAddress = await provider.walletTokenDetail(for: distinct.fromWallet())
        precondition(wrongAddress == nil)
        let wrongDecimals = OathLiFiToken(chainId: 56, address: tetherContract, symbol: "USDT", name: "Tether",
                                          decimals: 18, logoURI: nil, verificationStatus: "verified")
        let conflict = OathSwapAsset(network: token.network, token: wrongDecimals, walletReference: tetherContract)
        let mismatch = await provider.walletTokenDetail(for: conflict.fromWallet())
        precondition(mismatch == nil)
        let unknown = OathLiFiToken(chainId: 56, address: unknownContract, symbol: "USDT", name: "Tether",
                                    decimals: 6, logoURI: nil, verificationStatus: nil)
        let unlisted = OathSwapAsset(network: token.network, token: unknown, walletReference: unknown.address).fromWallet()
        let before = WalletTokenProvider.calls.withLock { $0 }
        let missing = await provider.walletTokenDetail(for: unlisted)
        let cachedMissing = await provider.walletTokenDetail(for: unlisted)
        precondition(missing == nil && cachedMissing == nil && WalletTokenProvider.calls.withLock { $0 } == before + 1)
        let stillVisible = await provider.search([], query: "USDT", excludedID: nil, held: [unlisted.walletKey], walletAssets: [unlisted])
        precondition(stillVisible == [unlisted])
        let declined = try await provider.route(for: .init(source: unlisted, destination: distinct, atomic: "1000000"), networks: networks)
        precondition(declined == nil)
        let byName = await provider.search([distinct, conflict], query: "Tether", excludedID: nil, held: [token.walletKey], walletAssets: [token])
        precondition(byName.map(\.walletKey) == [token.walletKey, distinct.walletKey])
        let options = OathSwapOptions(networks: [token.network], suggested: [56: [distinct]], catalogs: [56: [distinct, conflict]], canonical: canonical)
        var draft = OathSwapDraft()
        draft.select(one!, for: .pay)
        draft.select(distinct, for: .receive)
        draft.input = "1"
        options.apply(to: &draft, saved: nil, walletNetworks: ["bnb"])
        precondition(draft.source == one && draft.input == "1" && draft.destination?.walletKey == distinct.walletKey)
        let pair = try JSONDecoder().decode(OathSwapPair.self, from: JSONEncoder().encode(OathSwapPair(draft)!))
        var restored = OathSwapDraft()
        options.apply(to: &restored, saved: pair, walletNetworks: ["bnb"])
        precondition(restored.source?.walletKey == token.walletKey && restored.source?.token.verificationStatus == "flagged")
        restored.reverse()
        options.apply(to: &restored, saved: nil, walletNetworks: ["bnb"])
        precondition(restored.destination?.walletKey == token.walletKey && restored.destination?.token.verificationStatus == "flagged")
        let sui = networks.first { $0.chain == .sui }!
        let type = "0xab::example::USD"
        let expanded = "0x" + String(repeating: "0", count: 62) + "ab::example::USD"
        let suiToken = OathLiFiToken(chainId: sui.id, address: type, symbol: "USD", name: "USD", decimals: 9, logoURI: nil, verificationStatus: nil)
        let suiAsset = OathSwapAsset(network: sui, token: suiToken, walletReference: type)
        precondition(suiAsset.matchesToken(chainID: sui.id, address: expanded, decimals: 9))
        precondition(!suiAsset.matchesToken(chainID: sui.id, address: expanded.lowercased(), decimals: 9))
        precondition(!suiAsset.matchesToken(chainID: 56, address: expanded, decimals: 9))
        print("PASS: Wallet and network token pickers across \(networks.count) bundled swap networks, exact-address enrichment, cache, precision and saved pair")
        if CommandLine.arguments.contains("--live-swap-token") {
            let live = OathLiFiCatalog(session: .init(configuration: .ephemeral), evm: evm, canonical: canonical)
            let detail = await live.walletTokenDetail(for: token)
            precondition(detail?.walletKey == token.walletKey)
            for destination in [options.native(token.network), distinct] {
                let review = OathSwapReview(source: token, destination: destination, atomic: "1000000")
                let route = try await live.route(for: review, networks: networks)
                precondition(route?.matches(review) == true)
                print("LIVE: exact 1 \(detail!.symbol) to \(destination.symbol), payout \(route!.toAmount) atomic, status \(detail!.token.verificationStatus ?? "unknown")")
            }
        }
    }
}
