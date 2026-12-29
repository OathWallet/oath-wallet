import Foundation
import OathAnkr
import Observation
import OathDiagnostics
import os

/// Local Instruments events carry a process-local correlation ID and a static stage name.
enum OathSwapTiming {
    private static let log = OSSignposter(subsystem: "com.aperture.wallet", category: "Swap checkout")

    static func mark(_ name: StaticString, _ operation: UUID) {
        guard log.isEnabled else { return }
        log.emitEvent(name, id: OSSignpostID(UInt64(bitPattern: Int64(operation.hashValue))))
    }
}

/// Share a read until its last observer leaves. A cancelled observer never waits on another caller.
actor OathSwapReadFlights<Key: Hashable & Sendable, Value: Sendable> {
    typealias Update = @Sendable (Value) async -> Void
    private struct Observer {
        let continuation: CheckedContinuation<Value, Error>
        let update: Update?
        let firstValue: Bool
    }
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var observers: [UUID: Observer]
        var latest: Value?
    }
    private var flights: [Key: Flight] = [:]

    func read(_ key: Key, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await observe(key) { _ in try await operation() }
    }

    /// Deliver usable values while slower alternatives are still being compared.
    /// Preparation can consume the first value; a preview observer keeps comparison alive.
    func observe(_ key: Key, firstValue: Bool = false, onUpdate: Update? = nil,
                 operation: @escaping @Sendable (@escaping Update) async throws -> Value) async throws -> Value {
        let observer = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if flights[key] != nil {
                    if firstValue, let latest = flights[key]?.latest { continuation.resume(returning: latest); return }
                    flights[key]?.observers[observer] = Observer(continuation: continuation, update: onUpdate, firstValue: firstValue)
                    if let latest = flights[key]?.latest, let onUpdate { Task { await onUpdate(latest) } }
                } else {
                    let id = UUID()
                    let task = Task {
                        let result: Result<Value, Error>
                        do { result = .success(try await operation { value in await self.publish(value, key: key, id: id) }) }
                        catch { result = .failure(error) } // Propagate the original provider error to every observer.
                        guard flights[key]?.id == id, let flight = flights.removeValue(forKey: key) else { return }
                        for waiter in flight.observers.values { waiter.continuation.resume(with: result) }
                    }
                    flights[key] = Flight(id: id, task: task,
                        observers: [observer: Observer(continuation: continuation, update: onUpdate, firstValue: firstValue)])
                }
            }
        } onCancel: {
            Task { await self.cancel(key, observer: observer) }
        }
    }

    private func publish(_ value: Value, key: Key, id: UUID) async {
        guard flights[key]?.id == id, let observers = flights[key]?.observers else { return }
        flights[key]?.latest = value
        for (observer, waiter) in observers where waiter.firstValue {
            flights[key]?.observers.removeValue(forKey: observer)
            waiter.continuation.resume(returning: value)
        }
        for waiter in observers.values where !waiter.firstValue {
            if let update = waiter.update { await update(value) }
        }
        if flights[key]?.id == id, flights[key]?.observers.isEmpty == true {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func cancel(_ key: Key, observer: UUID) {
        guard let waiter = flights[key]?.observers.removeValue(forKey: observer) else { return }
        if flights[key]?.observers.isEmpty == true { flights.removeValue(forKey: key)?.task.cancel() }
        waiter.continuation.resume(throwing: CancellationError())
    }
}

actor OathLiFiCatalog {
    // Optional provider comparisons must finish promptly after a quota response.
    // Keeping them asleep can outlive the valid winner and delay its refresh.
    @TaskLocal private static var waitsForQuota = true
    private let session: URLSession
    private let origin: URL
    // Ephemeral request proof with no wallet authority. The LI.FI key is server-only.
    private let gateway = LiFiGateway()
    private let evm: [UInt64: OathImportChain]
    private let canonical: @Sendable (String, OathImportChain) -> String?
    private let storage: OathSwapCatalogStorage
    private let starterURL: URL?
    private let now: @Sendable () -> Date
    private let thorchainClient: ThorchainClient?
    private let thorchainFlights = OathSwapReadFlights<OathSwapReview.ID, OathLiFiQuote>()
    private let uniswapQuote: (@Sendable (OathLiFiIntent, String?) async throws -> OathLiFiQuote)?
    private let additionalNetworks: [OathSwapNetwork]
    private let additionalTokens: @Sendable (UInt64) -> [OathLiFiToken]
    private var liFiNetworkIDs: Set<UInt64>?
    // Bundled, persisted and partially decoded lists prove presence, not absence.
    private var completeLiFiCoverage: OathSwapCatalogEntry<Set<UInt64>>?
    private var lastNetworkAttempt: Date?
    private var networkIssue: OathSwapRouteIssue?
    private var chainCache: OathSwapCatalogEntry<[OathSwapNetwork]>?
    private var tokenCache: [UInt64: OathSwapCatalogEntry<[OathSwapAsset]>] = [:]
    private var suggestedTokens: [UInt64: [OathSwapAsset]] = [:]
    private var chainFlight: Task<[OathSwapNetwork], Error>?
    private var tokenFlights: [UInt64: Task<[OathSwapAsset], Error>] = [:]
    private struct RouteKey: Hashable, Sendable {
        let draft: OathSwapReview.ID
        let supported: Set<UInt64>
    }
    private let routeFlights = OathSwapReadFlights<RouteKey, OathLiFiRoutes.Route?>()
    private let statusFlights = OathSwapReadFlights<[String], OathLiFiTransferStatus>()
    private typealias TokenDetails = [OathSwapAsset.WalletKey: OathSwapCatalogEntry<OathLiFiToken?>]
    private lazy var tokenDetails = storage.read(TokenDetails.self, file: "token-details.json")?.value ?? [:]
    private let detailFlights = OathSwapReadFlights<OathSwapAsset.WalletKey, OathLiFiToken?>()
    private var routeCache: [OathSwapReview.ID: OathSwapCatalogEntry<[OathLiFiRoutes.Route]>] = [:]
    private var providerPreviewCache: [OathSwapReview.ID: OathSwapCatalogEntry<OathLiFiRoutes.Route>] = [:]
    private let executableFlights = OathSwapReadFlights<OathSwapReview.ID, OathLiFiQuote>()
    private var previewExecutables: [OathSwapReview.ID: OathSwapCatalogEntry<OathLiFiQuote>] = [:]
    private var quotaRetryAt: Date?
    private var statusCache: [[String]: OathSwapCatalogEntry<OathLiFiTransferStatus>] = [:]
    private struct Starter: Decodable {
        let chains: [OathLiFiChains.Chain]
        let tokens: [String: [OathLiFiToken]]
    }
    private lazy var starter: Starter? = starterURL.flatMap { url in
        OathDiagnostics.attempt("read_swap_starter") { try JSONDecoder().decode(Starter.self, from: Data(contentsOf: url)) }
    }

    init(session: URLSession, origin: URL = OathSwapService.api, evm: [UInt64: OathImportChain],
         directory: URL? = nil, starterURL: URL? = nil, now: @escaping @Sendable () -> Date = { .now },
         additionalNetworks: [OathSwapNetwork] = [],
         additionalTokens: @escaping @Sendable (UInt64) -> [OathLiFiToken] = { _ in [] },
         thorchainClient: ThorchainClient? = nil,
         uniswapQuote: (@Sendable (OathLiFiIntent, String?) async throws -> OathLiFiQuote)? = nil,
         canonical: @escaping @Sendable (String, OathImportChain) -> String?) {
        self.session = session
        self.origin = origin
        self.evm = evm
        self.canonical = canonical
        self.storage = OathSwapCatalogStorage(directory: directory)
        self.starterURL = starterURL
        self.now = now
        self.additionalNetworks = additionalNetworks
        self.additionalTokens = additionalTokens
        self.thorchainClient = thorchainClient
        self.uniswapQuote = uniswapQuote
    }

    private func mergedNetworks(_ rows: [OathSwapNetwork]) -> [OathSwapNetwork] {
        var known = Set(rows.map(\.id))
        return (rows + additionalNetworks.filter { known.insert($0.id).inserted }).sorted { $0.chain.name < $1.chain.name }
    }

    private func supported(_ chains: [OathLiFiChains.Chain]) -> [OathSwapNetwork] {
        let rows = OathLiFiChains(chains: .init(values: chains)).supported(evm: evm)
        if liFiNetworkIDs == nil { liFiNetworkIDs = Set(rows.map(\.id)) }
        return mergedNetworks(rows)
    }

    func assets(_ tokens: [OathLiFiToken], on network: OathSwapNetwork) -> [OathSwapAsset] {
        OathLiFiTokens(tokens: [String(network.id): .init(values: tokens)]).assets(on: network, canonical: canonical) ?? []
    }

    func routeAsset(_ token: OathLiFiToken, on network: OathSwapNetwork) -> OathSwapAsset? {
        guard token.chainId == network.id else { return nil }
        return assets([token], on: network).first {
            $0.token.decimals == token.decimals && network.addressKey($0.token.address) == network.addressKey(token.address)
        }
    }

    func cachedNetworks() -> [OathSwapNetwork] {
        if chainCache == nil, let saved = storage.read([OathLiFiChains.Chain].self, file: "chains.json") {
            let rows = supported(saved.value)
            if !rows.isEmpty { chainCache = .init(date: saved.date, value: rows) }
        }
        return chainCache?.value ?? supported(starter?.chains ?? [])
    }

    /// Rebind bundled suggestions to the current network and exact token contract.
    func options(for networks: [OathSwapNetwork]) -> OathSwapOptions {
        var suggested: [UInt64: [OathSwapAsset]] = [:]
        for network in networks {
            if let choices = suggestedTokens[network.id] {
                suggested[network.id] = choices.map { .init(network: network, token: $0.token, walletReference: $0.walletReference) }
                continue
            }
            let tokens = starter?.tokens[String(network.id)] ?? additionalTokens(network.id)
            let presets = assets(tokens, on: network).filter { !$0.isNative && $0.token.verificationStatus != "flagged" }
            if let rows = tokenCache[network.id]?.value {
                let refs = Set(presets.map(\.walletReference))
                let known = Dictionary(uniqueKeysWithValues: rows.filter { refs.contains($0.walletReference) }
                    .map { ($0.walletReference, $0) })
                var choices = presets.compactMap { known[$0.walletReference] }.filter { $0.token.verificationStatus != "flagged" }
                if choices.isEmpty {
                    let verified = rows.lazy.filter { !$0.isNative && $0.token.verificationStatus == "verified" }
                    if let fallback = verified.first(where: { $0.token.coinKey == "USDT" }) ??
                        verified.first(where: { $0.token.coinKey == "USDC" }) ?? verified.first {
                        choices.append(fallback)
                    }
                }
                suggestedTokens[network.id] = choices
                suggested[network.id] = choices.map { .init(network: network, token: $0.token, walletReference: $0.walletReference) }
            } else {
                suggestedTokens[network.id] = presets
                suggested[network.id] = presets
            }
        }
        return .init(networks: networks, suggested: suggested, catalogs: tokenCache.mapValues(\.value), canonical: canonical)
    }

    func networks(refresh: Bool = false) async throws -> [OathSwapNetwork] {
        _ = cachedNetworks()
        if !refresh, let chainCache, chainCache.isFresh(at: now(), for: 3600) { return chainCache.value }
        if let chainFlight { return try await chainFlight.value }
        let flight = Task {
            do { return try await self.fetchNetworks() }
            catch {
                try Task.checkCancellation()
                self.networkIssue = .transport(error)
                self.completeLiFiCoverage = nil
                OathDiagnostics.record(error, component: "swap", operation: "refresh_provider_networks")
                // The provider boundary reports the failed refresh. Independent
                // Uniswap deployments and the last verified catalog remain usable.
                let available = self.cachedNetworks()
                guard !available.isEmpty, self.uniswapQuote != nil || self.thorchainClient != nil else { throw error }
                return available
            }
        }
        lastNetworkAttempt = now()
        chainFlight = flight
        defer { chainFlight = nil }
        return try await flight.value
    }

    private func fetchNetworks() async throws -> [OathSwapNetwork] {
        try await OathDiagnostics.$operationID.withValue(UUID()) {
            let envelope: OathLiFiChains = try await fetch("chains", query: [
                .init(name: "chainTypes", value: "EVM,SVM,UTXO,MVM,TVM,STL")
            ])
            let rows = supported(envelope.chains.values)
            let providerRows = envelope.supported(evm: evm)
            liFiNetworkIDs = Set(providerRows.map(\.id))
            networkIssue = envelope.chains.hasMalformedRows ? .unavailable : nil
            completeLiFiCoverage = envelope.chains.hasMalformedRows ? nil : .init(date: now(), value: liFiNetworkIDs ?? [])
            if envelope.chains.hasMalformedRows {
                guard !rows.isEmpty else {
                    throw OathDiagnostics.failure(URLError(.cannotParseResponse), reason: "unusable_chain_rows")
                }
                OathDiagnostics.record(URLError(.cannotParseResponse), component: "swap", operation: "decode_chain_rows")
            }
            if !rows.isEmpty {
                let date = now()
                chainCache = .init(date: date, value: rows)
                // Persist usable rows for display only; disk snapshots never prove absence.
                storage.write(envelope.chains.values, date: date, file: "chains.json")
            }
            return rows
        }
    }

    private func liFiSupports(_ source: OathSwapNetwork, _ destination: OathSwapNetwork) async throws -> Bool {
        guard !OathThorchainSwap.local(source), !OathThorchainSwap.local(destination) else { return false }
        _ = cachedNetworks()
        func includesPair(_ ids: Set<UInt64>) -> Bool { ids.contains(source.id) && ids.contains(destination.id) }
        if includesPair(liFiNetworkIDs ?? []) { return true }
        if let coverage = completeLiFiCoverage, coverage.isFresh(at: now(), for: 3600) {
            return includesPair(coverage.value)
        }
        // Verify absence against the live catalog, coalescing concurrent readers.
        // Failed/partial reads remain unknown and use a short retry budget.
        if let lastNetworkAttempt, now().timeIntervalSince(lastNetworkAttempt) < 30, let networkIssue { throw networkIssue }
        _ = try await networks(refresh: true)
        try Task.checkCancellation()
        if includesPair(liFiNetworkIDs ?? []) { return true }
        guard let coverage = completeLiFiCoverage, coverage.isFresh(at: now(), for: 3600) else {
            throw networkIssue ?? .unavailable
        }
        return includesPair(coverage.value)
    }

    private func unsupportedProviders(_ source: OathSwapNetwork, _ destination: OathSwapNetwork) -> OathSwapRouteIssue {
        OathSwapProviderChoice.unsupported(source: source, destination: destination,
            liFi: completeLiFiCoverage?.value ?? [], uniswap: uniswapQuote != nil)
    }

    private func remember(_ rows: [OathSwapAsset], date: Date, on network: OathSwapNetwork) {
        if tokenCache[network.id] == nil, tokenCache.count >= 5,
           let oldest = tokenCache.min(by: { $0.value.date < $1.value.date })?.key {
            tokenCache.removeValue(forKey: oldest)
            suggestedTokens.removeValue(forKey: oldest)
        }
        suggestedTokens.removeValue(forKey: network.id)
        tokenCache[network.id] = .init(date: date, value: rows)
    }

    func cachedTokens(on network: OathSwapNetwork) -> [OathSwapAsset] {
        if tokenCache[network.id] == nil,
           let saved = storage.read([OathLiFiToken].self, file: "tokens-\(network.id).json") {
            remember(assets(saved.value, on: network), date: saved.date, on: network)
        }
        return mergedTokens(tokenCache[network.id]?.value ?? assets(starter?.tokens[String(network.id)] ?? [], on: network), on: network)
    }

    private func mergedTokens(_ rows: [OathSwapAsset], on network: OathSwapNetwork) -> [OathSwapAsset] {
        var seen = Set(rows.map(\.walletKey))
        return rows + assets(additionalTokens(network.id), on: network).filter { seen.insert($0.walletKey).inserted }
    }

    func tokenSnapshot(on network: OathSwapNetwork) -> (assets: [OathSwapAsset], fresh: Bool) {
        let assets = cachedTokens(on: network)
        return (assets, tokenCache[network.id]?.isFresh(at: now(), for: 600) == true)
    }

    func tokens(on network: OathSwapNetwork) async throws -> [OathSwapAsset] {
        if OathThorchainSwap.local(network) { return mergedTokens([], on: network) }
        _ = cachedTokens(on: network)
        if let cached = tokenCache[network.id], cached.isFresh(at: now(), for: 600) { return mergedTokens(cached.value, on: network) }
        if let flight = tokenFlights[network.id] { return try await flight.value }
        let flight = Task { try await self.fetchTokens(on: network) }
        tokenFlights[network.id] = flight
        defer { tokenFlights[network.id] = nil }
        return try await flight.value
    }

    private func fetchTokens(on network: OathSwapNetwork) async throws -> [OathSwapAsset] {
        try await OathDiagnostics.withChain(network.chain.id) {
            // Provider coverage is explicit: no doomed LI.FI request for a network
            // supplied exclusively by the independent Uniswap catalog.
            if let liFiNetworkIDs, !liFiNetworkIDs.contains(network.id), additionalNetworks.contains(where: { $0.id == network.id }) {
                let rows = mergedTokens([], on: network)
                remember(rows, date: now(), on: network)
                return rows
            }
            do {
            let envelope: OathLiFiTokens = try await fetch("tokens", query: [
                .init(name: "chains", value: String(network.id)), .init(name: "chainTypes", value: network.family),
                .init(name: "minPriceUSD", value: "0")
            ])
            if let received = envelope.tokens[String(network.id)], received.hasMalformedRows {
                guard !received.values.isEmpty else {
                    throw OathDiagnostics.failure(URLError(.cannotParseResponse), reason: "unusable_token_rows")
                }
                OathDiagnostics.record(URLError(.cannotParseResponse), component: "swap", operation: "decode_token_rows",
                                       context: ["chain": network.chain.id])
            }
            guard let received = envelope.assets(on: network, canonical: canonical) else {
                throw OathDiagnostics.failure(URLError(.cannotParseResponse), reason: "missing_requested_token_chain")
            }
            try Task.checkCancellation()
            let rows = mergedTokens(received, on: network)
            let date = now()
            remember(rows, date: date, on: network)
            storage.write(rows.map(\.token), date: date, file: "tokens-\(network.id).json")
            return rows
            } catch {
                if OathDiagnostics.isExpectedCancellation(error) { throw error }
                let fallback = cachedTokens(on: network)
                guard !additionalTokens(network.id).isEmpty, !fallback.isEmpty else { throw error }
                OathDiagnostics.record(error, component: "swap", operation: "token_catalog_fallback", context: ["chain": network.chain.id])
                return fallback
            }
        }
    }

    func walletTokenSnapshot(on network: OathSwapNetwork, keys: Set<OathSwapAsset.WalletKey>) -> (assets: [OathSwapAsset], fresh: Bool) {
        let snapshot = tokenSnapshot(on: network)
        return (snapshot.assets.filter { keys.contains($0.walletKey) }, snapshot.fresh)
    }

    func walletTokens(on network: OathSwapNetwork, keys: Set<OathSwapAsset.WalletKey>) async throws -> [OathSwapAsset] {
        try await tokens(on: network).filter { keys.contains($0.walletKey) }
    }

    /// The bulk listing omits some routable contracts. Enrich a visible holding by
    /// address without changing the public listing or blocking selection.
    func walletTokenDetail(for asset: OathSwapAsset, checkListing: Bool = false) async -> OathSwapAsset? {
        guard !asset.isNative, asset.walletDiscovered == true else { return nil }
        let key = asset.walletKey
        if OathThorchainSwap.local(asset.network) {
            return cachedTokens(on: asset.network).first(where: { $0.walletKey == key })?.fromWallet()
        }
        if checkListing, let listed = cachedTokens(on: asset.network).first(where: { $0.walletKey == key }) {
            return listed.fromWallet()
        }
        func bound(_ token: OathLiFiToken?) -> OathSwapAsset? {
            guard let token, token.usable,
                  asset.matchesToken(chainID: token.chainId, address: token.address, decimals: token.decimals) else { return nil }
            return .init(network: asset.network, token: token, walletReference: asset.walletReference, walletDiscovered: true)
        }
        if let cached = tokenDetails[key], cached.isFresh(at: now(), for: 600) { return bound(cached.value) }
        let result = await OathDiagnostics.withChain(asset.network.chain.id) {
            await OathDiagnostics.attempt("lookup_wallet_token") {
                try await self.detailFlights.read(key) { try await self.fetchWalletToken(asset) }
            }
        }
        return bound(result ?? tokenDetails[key]?.value)
    }

    private func fetchWalletToken(_ asset: OathSwapAsset) async throws -> OathLiFiToken? {
        try await OathDiagnostics.withChain(asset.network.chain.id) {
            var token: OathLiFiToken? = try await fetch("token", query: [
                .init(name: "chain", value: String(asset.network.id)), .init(name: "token", value: asset.token.address)
            ], ifAbsent: { _ in nil })
            if let token {
                guard token.usable, asset.matchesToken(chainID: token.chainId, address: token.address, decimals: token.decimals) else {
                    throw OathDiagnostics.failure(URLError(.cannotParseResponse), reason: "wallet_token_identity_mismatch")
                }
            }
            // This is an identity lookup. The wallet supplies the holding's valuation.
            token?.priceUSD = nil
            let key = asset.walletKey
            if tokenDetails[key] == nil, tokenDetails.count >= 128,
               let oldest = tokenDetails.min(by: { $0.value.date < $1.value.date })?.key { tokenDetails.removeValue(forKey: oldest) }
            let date = now()
            tokenDetails[key] = .init(date: date, value: token)
            storage.write(tokenDetails, date: date, file: "token-details.json")
            return token
        }
    }

    func search(_ assets: [OathSwapAsset], query: String, excludedID: String?, held: [OathSwapAsset.WalletKey],
                walletMatches: Set<OathSwapAsset.WalletKey> = [], walletAssets: [OathSwapAsset] = []) -> [OathSwapAsset] {
        let ranks = Dictionary(uniqueKeysWithValues: held.enumerated().map { ($0.element, $0.offset) })
        var local = Dictionary(walletAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var owned: [OathSwapAsset] = [], verifiedSymbols: [OathSwapAsset] = [], otherSymbols: [OathSwapAsset] = []
        var native: [OathSwapAsset] = [], verified: [OathSwapAsset] = [], others: [OathSwapAsset] = [], flagged: [OathSwapAsset] = []
        var catalog = assets.makeIterator()
        while true {
            if Task.isCancelled { return [] }
            let asset: OathSwapAsset
            if let listed = catalog.next() {
                // Join by identity in one pass. Keep the wallet's precision when catalog metadata conflicts.
                if !local.isEmpty, let holding = local.removeValue(forKey: listed.id), holding.walletKey != listed.walletKey {
                    asset = holding
                } else { asset = listed }
            } else if let walletOnly = local.popFirst() {
                asset = walletOnly.value
            } else { break }
            guard asset.id != excludedID else { continue }
            if !query.isEmpty, asset.network.addressKey(query) == asset.network.addressKey(asset.token.address) ||
                asset.walletKey.reference == asset.network.addressKey(query) {
                return [asset]
            }
            guard walletMatches.contains(asset.walletKey) || asset.matches(query: query) else { continue }
            let isVerified = asset.token.verificationStatus == "verified"
            if asset.token.verificationStatus == "flagged" {
                flagged.append(asset)
            } else if ranks[asset.walletKey] != nil {
                owned.append(asset)
            } else if asset.isNative {
                native.append(asset)
            } else if asset.symbol.caseInsensitiveCompare(query) == .orderedSame {
                if isVerified { verifiedSymbols.append(asset) } else { otherSymbols.append(asset) }
            } else if isVerified {
                verified.append(asset)
            } else {
                others.append(asset)
            }
        }
        owned.sort { ranks[$0.walletKey, default: .max] < ranks[$1.walletKey, default: .max] }
        return owned + native + verifiedSymbols + otherSymbols + verified + others + flagged
    }

    private struct ProviderRejection: Decodable {
        let code: Int?
        let message: String?
        let errors: OathSwapRouteIssue.Reasons?

        private enum CodingKeys: String, CodingKey { case code, message, errors }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            // Some tools attach a different nested errors shape to a valid top-level rejection.
            code = (try? fields.decode(Int.self, forKey: .code)) ?? (try? fields.decode(String.self, forKey: .code)).flatMap(Int.init)
            message = try? fields.decode(String.self, forKey: .message)
            errors = try? fields.decode(OathSwapRouteIssue.Reasons.self, forKey: .errors)
        }
    }

    private enum SimulationFailure: Error { case transferFrom, construction }

    // Only route-local provider rejections warrant another path. Transport, quota,
    // cancellation and invalid response identities have their own handling.
    private static func routeRejection(_ error: any Error) -> OathSwapRouteIssue? {
        switch error {
        case is SimulationFailure: .simulationFailed
        case OathSwapFailure.noRoute: .noRoute
        case let issue as OathSwapRouteIssue where [.priceChanged, .priceImpactTooHigh, .simulationFailed, .liquidity, .noRoute].contains(issue): issue
        default: nil
        }
    }

    private struct RejectedTools {
        var exchanges = Set<String>(), bridges = Set<String>()

        mutating func include(type: String?, id: String?) {
            // Protocol tools are not valid /quote exchange or bridge filters.
            guard let id, id != "wrapper", id != "feeCollection", (1...80).contains(id.utf8.count), id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }) else { return }
            switch type {
            case "swap": exchanges.insert(id)
            case "cross": bridges.insert(id)
            default: break
            }
        }

        mutating func include(_ step: SolanaJSON, sameChain: Bool) {
            // Protocol operations such as fee collection are not exchange or bridge IDs.
            for part in (step["includedSteps"].array ?? []).prefix(32) {
                include(type: part["type"].string, id: part["tool"].string)
            }
            if let type = step["type"].string, ["swap", "cross", "lifi"].contains(type) {
                include(type: sameChain ? "swap" : "cross", id: step["tool"].string)
            }
        }

        func filters(pinnedTool: String?) -> [URLQueryItem] {
            func excluding(_ tools: Set<String>, name: String) -> URLQueryItem? {
                let ids = tools.filter { $0 != pinnedTool }.sorted()
                return ids.isEmpty ? nil : URLQueryItem(name: name, value: ids.joined(separator: ","))
            }
            return [excluding(exchanges, name: "denyExchanges"), excluding(bridges, name: "denyBridges")].compactMap { $0 }
        }
    }

    private struct RouteRequest: Encodable {
        struct Options: Encodable {
            let integrator = OathSwapService.integrator
            var slippage = 0.005
            let order = "CHEAPEST"
            let gasless = false
            var allowSwitchChain = false
        }
        let fromChainId, toChainId: UInt64
        let fromTokenAddress, toTokenAddress, fromAmount: String
        let fromAddress, toAddress: String?
        var options = Options()

        init(_ review: OathSwapReview) {
            fromChainId = review.source.network.id
            toChainId = review.destination.network.id
            fromTokenAddress = review.source.token.address
            toTokenAddress = review.destination.token.address
            fromAmount = review.atomic
            fromAddress = review.accounts?.sender
            toAddress = review.accounts?.recipient
        }
        func encoded() throws -> Data {
            do { return try JSONEncoder().encode(self) } catch {
                OathDiagnostics.record(error, component: "swap", operation: "encode_route")
                throw error
            }
        }
    }

    func route(for review: OathSwapReview, networks: [OathSwapNetwork], refresh: Bool = false,
               onUpdate: (@Sendable (OathLiFiRoutes.Route) async -> Void)? = nil) async throws -> OathLiFiRoutes.Route? {
        let supported = Set(networks.map(\.id))
        let uniswap = uniswapQuote != nil && OathSwapProviderChoice.supportsUniswap(
            source: review.source.network.id, destination: review.destination.network.id)
        let thorchain = thorchainClient != nil && OathThorchainSwap.supports(review.source, review.destination)
        let comparesProviders = (uniswap || thorchain) && review.accounts != nil
        if !comparesProviders, !(try await liFiSupports(review.source.network, review.destination.network)) {
            if uniswap { throw OathSwapRouteIssue.unsupportedRecipient }
            throw unsupportedProviders(review.source.network, review.destination.network)
        }
        guard supported.contains(review.source.network.id), supported.contains(review.destination.network.id) else {
            throw OathSwapRouteIssue.unsupportedNetwork
        }
        if !refresh, let cached = providerPreviewCache[review.id], cached.isFresh(at: now(), for: 12) { return cached.value }
        if !comparesProviders, !refresh, let cached = routeCache[review.id], cached.isFresh(at: now(), for: 15),
           let route = cached.value.first, route.steps.allSatisfy({ supported.contains($0.action.fromChainId) && supported.contains($0.action.toChainId) }) {
            return route
        }
        // A forced retry must replace even a previously successful estimate.
        routeCache[review.id] = nil
        providerPreviewCache[review.id] = nil
        if refresh { previewExecutables[review.id] = nil }
        return try await routeFlights.observe(RouteKey(draft: review.id, supported: supported), onUpdate: { route in
            if let route, let onUpdate { await onUpdate(route) }
        }) { publish in
            guard comparesProviders, let accounts = review.accounts else {
                let route = try await self.fetchRoute(review, supported: supported)
                if let route { await publish(route) }
                return route
            }
            let intent = OathLiFiIntent(source: review.source, destination: review.destination, sender: accounts.sender,
                                        recipient: accounts.recipient, amount: review.atomic, minimum: "0")
            if !uniswap {
                // Preserve LI.FI multi-step routes when comparing a direct bridge.
                async let routes = OathSwapProviderChoice.capture {
                    guard try await self.liFiSupports(review.source.network, review.destination.network) else {
                        throw OathSwapFailure.noRoute
                    }
                    let result = try await self.fetchRoute(review, supported: supported)
                    if let result { await publish(result) }
                    return result
                }
                async let direct = OathSwapProviderChoice.capture {
                    let result = try await self.thorchainQuote(intent, id: review.id).previewRoute()
                    await publish(result)
                    return result
                }
                let winner = try await OathSwapProviderChoice.route(routes, direct)
                await self.rememberProviderPreview(winner, id: review.id)
                return winner
            }
            let winner = try await self.comparedQuote(intent, firstAvailable: false) { quote in
                await publish(quote.previewRoute())
            }.previewRoute()
            await self.rememberProviderPreview(winner, id: review.id)
            return winner
        }
    }

    /// Max checks for a multi-step bridge first. A failed route search can coexist
    /// with an executable single-step quote for the same wallet and amount.
    func routeForMaximum(_ intent: OathLiFiIntent, networks: [OathSwapNetwork]) async throws -> OathLiFiRoutes.Route? {
        let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
                                    accounts: .init(sender: intent.sender, recipient: intent.recipient))
        do {
            return try await route(for: review, networks: networks)
        } catch let issue as OathSwapRouteIssue {
            try Task.checkCancellation()
            if [.unavailable, .timedOut, .noRoute].contains(issue) {
                if issue != .noRoute {
                    OathDiagnostics.record(issue, component: "swap", operation: "maximum_route_lookup",
                                           context: ["chain": intent.source.network.chain.id, "stage": "quote"])
                }
                return nil
            }
            if [.rateLimited, .offline].contains(issue), try cachedPreparation(intent, id: review.id) != nil { return nil }
            throw issue
        } catch let error as URLError where [.badServerResponse, .timedOut, .networkConnectionLost,
                                              .notConnectedToInternet, .cannotConnectToHost].contains(error.code) {
            try Task.checkCancellation()
            // DiagnosticHTTP already reported the failed lookup. An exact, fresh
            // executable quote can still be used while its route index is offline.
            guard try cachedPreparation(intent, id: review.id) != nil else { throw error }
            return nil
        }
    }

    private func rememberProviderPreview(_ route: OathLiFiRoutes.Route?, id: OathSwapReview.ID) {
        guard let route, route.steps.first?.quotedTerms?.thorchain == nil else { return }
        if providerPreviewCache.count >= 32, let oldest = providerPreviewCache.min(by: { $0.value.date < $1.value.date })?.key {
            providerPreviewCache.removeValue(forKey: oldest)
        }
        providerPreviewCache[id] = .init(date: now(), value: route)
    }

    private func fetchRoute(_ review: OathSwapReview, supported: Set<UInt64>) async throws -> OathLiFiRoutes.Route? {
        try await OathDiagnostics.withChain(review.source.network.chain.id) {
            var request = RouteRequest(review)
            request.options.allowSwitchChain = review.isBridge && review.accounts != nil
            var response = try await routeOptions(request)
            if review.isBridge, !request.options.allowSwitchChain, response.routes.isEmpty, response.unavailableRoutes?.filteredDestinationSignature == true {
                // A filtered provider is only a hint. Verify that a complete alternative
                // exists before telling the user it requires a second signing chain.
                request.options.allowSwitchChain = true
                let alternative = try await routeOptions(request)
                // The broader search now owns both its routes and its failure
                // reasons; an earlier minimum must not hide a later outage.
                response = alternative
            }
            // No route, or routes requiring a network outside Oath, is a normal provider outcome.
            let exact = response.routes.filter { $0.matches(review) }
            if response.routes.isEmpty, let reason = response.unavailableRoutes?.issue {
                reportProviderFailure(response.unavailableRoutes, issue: reason)
                throw reason
            }
            if !response.routes.isEmpty && exact.isEmpty {
                let limits = response.routes.compactMap { route -> UInt64? in
                    guard let limit = review.source.stellarInputLimit(route.fromAmount, requested: review.atomic) else { return nil }
                    let smaller = OathSwapReview(source: review.source, destination: review.destination, atomic: limit, accounts: review.accounts)
                    guard route.matches(smaller), route.steps.allSatisfy({
                        supported.contains($0.action.fromChainId) && supported.contains($0.action.toChainId)
                    }) else { return nil }
                    return UInt64(limit)
                }
                if let limit = limits.max() { throw OathSwapFundingError.measuredCapacity(String(limit)) }
                throw OathDiagnostics.failure(URLError(.cannotParseResponse), reason: "route_identity_mismatch")
            }
            let supportedRoutes = exact.filter { route in route.steps.allSatisfy {
                supported.contains($0.action.fromChainId) && supported.contains($0.action.toChainId)
            } }
            // All matches use the same destination and canonical positive base units.
            let ranked = supportedRoutes.sorted { EVMSendAmount.less($1.comparablePayout, $0.comparablePayout) }
            let route = ranked.first
            if route == nil, !exact.isEmpty {
                throw OathSwapRouteIssue.unsupportedNetwork
            }
            if route != nil {
                if routeCache.count >= 32, let oldest = routeCache.min(by: { $0.value.date < $1.value.date })?.key {
                    routeCache.removeValue(forKey: oldest)
                }
                routeCache[review.id] = .init(date: now(), value: Array(ranked.prefix(4)))
            }
            return route
        }
    }

    func alternatives(for review: OathSwapReview, after route: OathLiFiRoutes.Route) -> [OathLiFiRoutes.Route] {
        guard let entry = routeCache[review.id], entry.isFresh(at: now(), for: 30),
              let first = entry.value.first, first.steps.map(\.providerStep) == route.steps.map(\.providerStep) else { return [] }
        return Array(entry.value.dropFirst().filter(\.canPrepare))
    }

    private func routeOptions(_ request: RouteRequest) async throws -> OathLiFiRoutes {
        try await fetch("advanced/routes", body: request.encoded(), ifAbsent: { .init(routes: [], unavailableRoutes: $0) })
    }

    private func reportProviderFailure(_ reasons: OathSwapRouteIssue.Reasons?, issue: OathSwapRouteIssue) {
        // Amount/asset validation is expected; service failures retain bounded
        // provider codes without uploading response prose, paths or wallet data.
        guard [.unavailable, .timedOut, .rateLimited].contains(issue) else { return }
        for code in reasons?.diagnosticCodes ?? [] {
            OathDiagnostics.record(URLError(.badServerResponse), component: "swap", operation: "provider_route_failure",
                                   context: ["stage": "quote", "reason": code])
        }
    }

    private func verifyNetworks(_ intent: OathLiFiIntent) async throws {
        let supported = try await networks()
        guard let source = supported.first(where: { $0.id == intent.source.network.id }),
              supported.contains(where: { $0.id == intent.destination.network.id }),
              source.diamondAddress?.lowercased() == intent.source.network.diamondAddress?.lowercased() else {
            throw OathSwapFailure.changed
        }
    }

    func executable(_ intent: OathLiFiIntent) async throws -> OathLiFiQuote {
        try await quoteForPreparation(intent)
    }

    private func builtQuote(_ intent: OathLiFiIntent, query: [URLQueryItem], pinnedTool: String? = nil) async throws -> OathLiFiQuote {
        var quote: OathLiFiQuote = try await fetch("quote", query: query)
        quote.routingExclusions = query.filter { ["denyBridges", "denyExchanges"].contains($0.name) }
        return try checked(quote, intent: intent, pinnedTool: pinnedTool)
    }

    private func checked(_ quote: OathLiFiQuote, intent: OathLiFiIntent, pinnedTool: String?) throws -> OathLiFiQuote {
        if let pinnedTool, quote.tool != pinnedTool { throw OathSwapFailure.changed }
        if let limit = intent.source.stellarInputLimit(quote.action.fromAmount, requested: intent.amount) {
            let smaller = OathLiFiIntent(source: intent.source, destination: intent.destination, sender: intent.sender,
                                        recipient: intent.recipient, amount: limit, minimum: quote.estimate.toAmountMin)
            try quote.validate(smaller)
            throw OathSwapFundingError.measuredCapacity(limit)
        }
        try quote.validate(intent.withMinimum(quote.estimate.toAmountMin))
        if EVMSendAmount.less(quote.estimate.toAmountMin, intent.minimum) { throw OathSwapRouteIssue.priceChanged }
        return quote
    }

    /// Bypass the preview and in-flight quote caches after an unsigned Solana
    /// simulation fails. Keep the normal token, address, input and floor checks.
    func rebuildSolanaQuote(_ intent: OathLiFiIntent, rejected: OathLiFiQuote, pinnedTool: String?) async throws -> OathLiFiQuote {
        guard intent.source.network.family == "SVM" else { throw OathSwapFailure.unsupported }
        try await verifyNetworks(intent)
        let tool = pinnedTool ?? rejected.tool
        var query = intent.query + rejected.routingExclusions
        if tool != "wrapper" {
            query.append(.init(name: intent.source.network.id == intent.destination.network.id ? "allowExchanges" : "allowBridges", value: tool))
        }
        return try await builtQuote(intent, query: query, pinnedTool: tool)
    }

    /// LI.FI prices each dependent transaction again when its funds arrive.
    func routeStep(_ body: Data?, intent: OathLiFiIntent, tool: String, originalAmount: String,
                   reviewing: Bool = false) async throws -> OathLiFiQuote {
        if tool == OathThorchainSwap.tool {
            guard body == nil, let thorchainClient else { throw OathSwapFailure.unsupported }
            return try await OathThorchainSwap.quote(reviewing ? intent.withMinimum("0") : intent, client: thorchainClient)
        }
        if tool.hasPrefix("uniswap-") {
            guard let uniswapQuote else { throw OathSwapFailure.unsupported }
            // A signed route mandate can refresh only its original provider/version.
            let quote = try await uniswapQuote(reviewing ? intent.withMinimum("0") : intent, String(tool.dropFirst(8)))
            guard quote.tool == tool else { throw OathSwapFailure.changed }
            return quote
        }
        var query = intent.query
        if tool != "wrapper" {
            query.append(.init(name: intent.source.network.id == intent.destination.network.id ? "allowExchanges" : "allowBridges", value: tool))
        }
        // Wrapper is a protocol action, not an exchange ID. The exact provider,
        // tokens, recipient and minimum remain enforced by checked() below.
        if !reviewing, let i = query.firstIndex(where: { $0.name == "slippage" }) { query[i].value = "0.001" }
        let bound = reviewing ? intent.withMinimum("0") : intent
        if body == nil, originalAmount == intent.amount {
            // Even a regenerated approval must belong to the originally reviewed provider.
            return try await prepareQuote(bound, query: query, pinnedTool: tool)
        }
        var rejected = RejectedTools()
        if let body {
            let step = try JSONDecoder().decode(SolanaJSON.self, from: body)
            rejected.include(step, sameChain: intent.source.network.id == intent.destination.network.id)
        }
        if let body, originalAmount == intent.amount {
            do {
                let built: OathLiFiQuote = try await fetch("advanced/stepTransaction", body: body)
                return try checked(built, intent: bound, pinnedTool: tool)
            } catch {
                try Task.checkCancellation()
                if let failure = error as? SimulationFailure, failure == .transferFrom {
                    let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: body)
                    if (try? quote.validateRouteApproval(reviewing ? intent.withMinimum(quote.estimate.toAmountMin) : intent)) != nil {
                        guard quote.tool == tool else { throw OathSwapFailure.changed }
                        return quote
                    }
                }
                guard error as? OathSwapFailure == .changed || Self.routeRejection(error) != nil else { throw error }
                OathDiagnostics.record(error, component: "swap", operation: "refresh_route_step", context: ["chain": intent.source.network.chain.id])
            }
        }
        // A later leg may use its settled input. Never lower the already approved minimum or change its provider.
        do { return try await builtQuote(bound, query: query, pinnedTool: tool) }
        catch {
            try Task.checkCancellation()
            guard let issue = Self.routeRejection(error) else { throw error }
            if issue != .noRoute {
                OathDiagnostics.record(error, component: "swap", operation: "reprice_route_step", context: ["chain": intent.source.network.chain.id, "stage": "quote"])
            }
            return try await alternatives(bound, query: query, rejected: rejected, pinnedTool: tool, best: nil, issue: issue)
        }
    }

    func quoteForPreparation(_ intent: OathLiFiIntent, firstAvailable: Bool = false) async throws -> OathLiFiQuote {
        try await comparedQuote(intent, firstAvailable: firstAvailable)
    }

    private func thorchainQuote(_ intent: OathLiFiIntent, id: OathSwapReview.ID) async throws -> OathLiFiQuote {
        guard let thorchainClient else { throw OathSwapFailure.noRoute }
        return try await thorchainFlights.read(id) {
            try await OathThorchainSwap.quote(intent, client: thorchainClient)
        }
    }

    private func comparedQuote(_ intent: OathLiFiIntent, firstAvailable: Bool,
                               onUpdate: (@Sendable (OathLiFiQuote) async -> Void)? = nil) async throws -> OathLiFiQuote {
        let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
            accounts: .init(sender: intent.sender, recipient: intent.recipient))
        if firstAvailable, let saved = try cachedPreparation(intent, id: review.id) {
            return saved
        }
        let quoted = try await executableFlights.observe(review.id, firstValue: firstAvailable, onUpdate: onUpdate) { publish in
            let selection = intent.withMinimum("0")
            // Bridge/non-EVM checks need the same sharing as same-chain provider
            // comparisons. Balance updates and Max must not rebuild identical
            // transactions while an existing preparation is still fresh.
            let uniswapQuote = OathSwapProviderChoice.supportsUniswap(source: selection.source.network.id,
                destination: selection.destination.network.id) ? self.uniswapQuote : nil
            let thorchain = self.thorchainClient != nil && OathThorchainSwap.supports(selection.source, selection.destination)
            guard uniswapQuote != nil || thorchain else {
                guard try await self.liFiSupports(selection.source.network, selection.destination.network) else {
                    throw await self.unsupportedProviders(selection.source.network, selection.destination.network)
                }
                let quote = try await self.prepareQuote(selection, query: selection.query, pinnedTool: nil)
                await self.rememberExecutable(quote, id: review.id)
                await publish(quote)
                return quote
            }
            return try await withThrowingTaskGroup(of: Result<OathLiFiQuote, any Error>.self) { group in
                group.addTask { await OathSwapProviderChoice.capture {
                    try await Self.$waitsForQuota.withValue(false) {
                        try await self.prepareQuote(selection, query: selection.query, pinnedTool: nil)
                    }
                } }
                if let uniswapQuote {
                    group.addTask { await OathSwapProviderChoice.capture {
                        try await uniswapQuote(selection, OathUniswapDeployments.apiChainIDs.contains(selection.source.network.id) ? "api" : nil)
                    } }
                    if selection.source.network.id == 1 {
                        group.addTask { await OathSwapProviderChoice.capture { try await uniswapQuote(selection, "v1") } }
                    }
                }
                if thorchain {
                    group.addTask { await OathSwapProviderChoice.capture {
                        try await self.thorchainQuote(selection, id: review.id)
                    } }
                }
                var winner: OathLiFiQuote?, failure: (any Error)?
                for try await result in group {
                    try Task.checkCancellation()
                    switch result {
                    case .success(let candidate):
                        if winner.map({ OathSwapProviderChoice.prefers(candidate, over: $0) }) ?? true {
                            winner = candidate
                            await self.rememberExecutable(candidate, id: review.id)
                            await publish(candidate)
                        }
                    case .failure(let error):
                        failure = OathSwapProviderChoice.preferredFailure(failure, error)
                    }
                }
                if let winner { return winner }
                throw failure ?? OathSwapFailure.noRoute
            }
        }
        return try checkedPreparation(quoted, intent: intent)
    }

    private func cachedPreparation(_ intent: OathLiFiIntent, id: OathSwapReview.ID) throws -> OathLiFiQuote? {
        guard let saved = previewExecutables[id], saved.isFresh(at: now(), for: 12) else { return nil }
        return try checkedPreparation(saved.value, intent: intent)
    }

    private func checkedPreparation(_ quote: OathLiFiQuote, intent: OathLiFiIntent) throws -> OathLiFiQuote {
        // A verified ERC-20/CELO allowance step is a valid preparation even
        // before swap calldata exists. It still cannot authorize the swap itself.
        if quote.transactionRequest == nil {
            try quote.validateRouteApproval(intent.withMinimum(quote.estimate.toAmountMin))
            guard !EVMSendAmount.less(quote.estimate.toAmountMin, intent.minimum) else { throw OathSwapRouteIssue.priceChanged }
            return quote
        }
        return try checked(quote, intent: intent, pinnedTool: nil)
    }

    private func rememberExecutable(_ quote: OathLiFiQuote, id: OathSwapReview.ID) {
        guard quote.thorchain == nil else {
            // Never retain an inbound vault for a later request.
            previewExecutables[id] = nil
            return
        }
        if previewExecutables.count >= 32, let oldest = previewExecutables.min(by: { $0.value.date < $1.value.date })?.key {
            previewExecutables.removeValue(forKey: oldest)
        }
        previewExecutables[id] = .init(date: now(), value: quote)
    }

    private func prepareQuote(_ intent: OathLiFiIntent, query: [URLQueryItem], pinnedTool: String?) async throws -> OathLiFiQuote {
        guard try await liFiSupports(intent.source.network, intent.destination.network) else {
            let missing = !(liFiNetworkIDs ?? []).contains(intent.source.network.id) ? intent.source.network : intent.destination.network
            throw OathSwapRouteIssue.unsupportedProviderNetwork(network: missing.chain.name, provider: "LI.FI")
        }
        try await verifyNetworks(intent)
        do { return try await builtQuote(intent, query: query, pinnedTool: pinnedTool) }
        catch {
            try Task.checkCancellation()
            let issue = error as? OathSwapRouteIssue
            guard error is SimulationFailure || issue == .priceChanged || issue == .priceImpactTooHigh else { throw error }
            OathDiagnostics.record(error, component: "swap", operation: "recover_quote", context: ["chain": intent.source.network.chain.id, "stage": "quote"])
            return try await buildRoutes(intent, query: query, pinnedTool: pinnedTool, initial: error)
        }
    }

    private func buildRoutes(_ intent: OathLiFiIntent, query: [URLQueryItem], pinnedTool: String?, initial: any Error) async throws -> OathLiFiQuote {
        let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
                                    accounts: .init(sender: intent.sender, recipient: intent.recipient))
        let result = try await preparationRoutes(review, query: query, pinned: pinnedTool != nil)
        let approvalRequired = initial as? SimulationFailure == .transferFrom && intent.source.network.family == "EVM" &&
            (!intent.source.isNative || intent.source.network.chain == .celo)
        let candidates = result.routes.values.compactMap { route -> StepRoutes.Step? in
            guard route.steps.count == 1, let step = route.steps.first, step.quote.transactionRequest == nil,
                  pinnedTool == nil || step.quote.tool == pinnedTool,
                  (try? step.quote.validateTerms(intent.withMinimum(step.quote.estimate.toAmountMin))) != nil,
                  !EVMSendAmount.less(step.quote.estimate.toAmountMin, intent.minimum) else { return nil }
            if approvalRequired, (try? step.quote.validateRouteApproval(intent.withMinimum(step.quote.estimate.toAmountMin))) == nil { return nil }
            return step
        }.sorted { EVMSendAmount.less($1.quote.estimate.toAmount, $0.quote.estimate.toAmount) }
        guard !candidates.isEmpty else {
            if !result.routes.values.isEmpty {
                OathDiagnostics.record(OathSwapFailure.unsupported, component: "swap", operation: "verify_route_step",
                                       context: ["chain": intent.source.network.chain.id, "stage": "quote"])
            }
            if initial as? OathSwapRouteIssue == .priceImpactTooHigh { throw initial }
            throw result.unavailableRoutes?.issue ?? Self.routeRejection(initial) ?? .noRoute
        }
        var best: OathLiFiQuote?, rejected = RejectedTools()
        var issue = Self.routeRejection(initial) ?? .simulationFailed
        for step in candidates.prefix(4) {
            try Task.checkCancellation()
            if let best, let retry = quotaRetryAt, retry > now() { return best }
            let terms = intent.withMinimum(step.quote.estimate.toAmountMin)
            if approvalRequired {
                return step.quote // The signer checks the actual allowance before offering this one exact approval.
            }
            let body: Data
            do { body = try JSONEncoder().encode(step.providerStep) }
            catch { throw OathDiagnostics.recordedForPropagation(error, component: "swap", operation: "encode_route_step") }
            do {
                let built: OathLiFiQuote = try await fetch("advanced/stepTransaction", body: body,
                                                         automaticallyRetryQuota: best == nil)
                _ = try checked(built, intent: terms, pinnedTool: step.quote.tool)
                if best.map({ EVMSendAmount.less($0.estimate.toAmount, built.estimate.toAmount) }) ?? true { best = built }
            } catch {
                try Task.checkCancellation()
                if Self.routeRejection(error) != .noRoute {
                    OathDiagnostics.record(error, component: "swap", operation: "build_quote_alternative",
                                           context: ["chain": intent.source.network.chain.id, "stage": "quote"])
                }
                if error as? SimulationFailure == .transferFrom, (try? step.quote.validateRouteApproval(terms)) != nil {
                    if best.map({ EVMSendAmount.less($0.estimate.toAmount, step.quote.estimate.toAmount) }) ?? true { best = step.quote }
                    continue
                }
                // A quota failure in an optional alternative cannot invalidate a
                // transaction already built and validated for these exact terms.
                if let best, error as? OathSwapRouteIssue == .rateLimited || error is OathSwapFundingError { return best }
                guard let reason = Self.routeRejection(error) else { throw error }
                if reason != .noRoute { issue = reason }
                rejected.include(step.providerStep, sameChain: !review.isBridge)
            }
        }
        return try await alternatives(intent, query: query, rejected: rejected, pinnedTool: pinnedTool, best: best, issue: issue)
    }

    /// An indicative route may repeatedly choose the same reverting DEX inside a working bridge.
    /// Ask separately for a different exchange or bridge, then compare only validated payouts.
    private func alternatives(_ intent: OathLiFiIntent, query: [URLQueryItem], rejected: RejectedTools,
                              pinnedTool: String?, best: OathLiFiQuote?, issue: OathSwapRouteIssue) async throws -> OathLiFiQuote {
        let (candidates, error) = try await filteredQuotes(intent, query: query, rejected: rejected, pinnedTool: pinnedTool)
        let winner = ([best].compactMap { $0 } + candidates).max { EVMSendAmount.less($0.estimate.toAmount, $1.estimate.toAmount) }
        if let winner { return winner }
        throw error ?? issue
    }

    /// The network may price a valid transaction above the wallet's signing limits.
    /// Keep earlier exclusions when trying another DEX inside the same bridge.
    func walletAlternatives(_ intent: OathLiFiIntent, rejected quote: OathLiFiQuote, pinnedTool: String?) async throws -> [OathLiFiQuote] {
        if quote.uniswap != nil || quote.thorchain != nil {
            guard pinnedTool == nil, !OathThorchainSwap.local(intent.source.network),
                  !OathThorchainSwap.local(intent.destination.network) else { return [] }
            return [try await prepareQuote(intent, query: intent.query, pinnedTool: nil)]
        }
        let sameChain = intent.source.network.id == intent.destination.network.id
        var rejected = RejectedTools()
        for part in quote.includedSteps?.tools ?? [] { rejected.include(type: part.type, id: part.tool) }
        rejected.include(type: sameChain ? "swap" : "cross", id: quote.tool)
        var query = intent.query + quote.routingExclusions
        if let pinnedTool, pinnedTool != "wrapper" { query.append(.init(name: sameChain ? "allowExchanges" : "allowBridges", value: pinnedTool)) }
        async let existing = filteredQuotes(intent, query: query, rejected: rejected, pinnedTool: pinnedTool)
        async let alternative = OathSwapProviderChoice.capture {
            guard sameChain, intent.source.network.family == "EVM", pinnedTool == nil,
                  let uniswap = self.uniswapQuote else { throw OathSwapFailure.noRoute }
            return try await uniswap(intent, nil)
        }
        let (candidates, error) = try await existing
        let added = await alternative
        let combined = candidates + ((try? added.get()).map { [$0] } ?? [])
        if combined.isEmpty, let error { throw error }
        return combined.sorted { EVMSendAmount.less($1.estimate.toAmount, $0.estimate.toAmount) }
    }

    private func filteredQuotes(_ intent: OathLiFiIntent, query: [URLQueryItem], rejected: RejectedTools,
                                pinnedTool: String?) async throws -> ([OathLiFiQuote], (any Error)?) {
        return try await withThrowingTaskGroup(of: Result<OathLiFiQuote, any Error>.self) { group in
            for filter in rejected.filters(pinnedTool: pinnedTool) {
                let existing = query.first { $0.name == filter.name }
                let ids = [existing?.value, filter.value].compactMap { $0 }.flatMap { $0.split(separator: ",") }
                let items = query.filter { $0.name != filter.name } + [.init(name: filter.name, value: Set(ids).sorted().joined(separator: ","))]
                group.addTask {
                    do { return .success(try await self.builtQuote(intent, query: items, pinnedTool: pinnedTool)) }
                    catch {
                        if !Task.isCancelled, Self.routeRejection(error) != .noRoute {
                            OathDiagnostics.record(error, component: "swap", operation: "quote_alternative",
                                                   context: ["chain": intent.source.network.chain.id, "stage": "quote"])
                        }
                        return .failure(error)
                    }
                }
            }
            var quotes: [OathLiFiQuote] = [], otherError: (any Error)?
            for try await response in group {
                try Task.checkCancellation()
                switch response {
                case .success(let quote): quotes.append(quote)
                case .failure(let error):
                    if Self.routeRejection(error) == nil { otherError = error }
                }
            }
            return (quotes, otherError)
        }
    }

    private func preparationRoutes(_ review: OathSwapReview, query: [URLQueryItem], pinned: Bool) async throws -> StepRoutes {
        if !pinned, let cached = routeCache[review.id], cached.isFresh(at: now(), for: 15) {
            let cachedRoutes = cached.value.compactMap { route -> StepRoutes.Route? in
                guard route.steps.count == 1, let data = route.steps.first?.providerStep,
                      let step = OathDiagnostics.attempt("read_quote_template", body: {
                          try JSONDecoder().decode(StepRoutes.Step.self, from: data)
                      }) else { return nil }
                return .init(steps: [step])
            }
            if !cachedRoutes.isEmpty { return .init(routes: .init(values: cachedRoutes), unavailableRoutes: nil) }
        }
        var request = RouteRequest(review)
        if let slippage = query.first(where: { $0.name == "slippage" })?.value.flatMap(Double.init) {
            request.options.slippage = slippage
        }
        return try await fetch("advanced/routes", body: request.encoded(), ifAbsent: { .init(routes: .init(values: []), unavailableRoutes: $0) })
    }

    private struct StepRoutes: Decodable {
        struct Step: Decodable, Sendable {
            let quote: OathLiFiQuote
            let providerStep: SolanaJSON
            init(from decoder: Decoder) throws {
                quote = try OathLiFiQuote(from: decoder)
                // Keep provider-specific step fields and integer chain IDs intact.
                providerStep = try SolanaJSON(from: decoder)
            }
        }
        struct Route: Decodable, Sendable { let steps: [Step] }
        let routes: OathLiFiRows<Route>
        let unavailableRoutes: OathSwapRouteIssue.Reasons?
    }

    func status(hash: String, source: UInt64, destination: UInt64? = nil, tool: String? = nil) async throws -> OathLiFiTransferStatus {
        let key = [hash, String(source), destination.map(String.init) ?? "", tool ?? ""]
        if let cached = statusCache[key], cached.isFresh(at: now(), for: 5) { return cached.value }
        return try await statusFlights.read(key) {
            try await self.fetchStatus(key: key, hash: hash, source: source, destination: destination, tool: tool)
        }
    }

    private func fetchStatus(key: [String], hash: String, source: UInt64, destination: UInt64?, tool: String?) async throws -> OathLiFiTransferStatus {
        var query = [URLQueryItem(name: "txHash", value: hash), .init(name: "fromChain", value: String(source))]
        if let destination { query.append(.init(name: "toChain", value: String(destination))) }
        if let tool { query.append(.init(name: "bridge", value: tool)) }
        let notIndexed = OathLiFiTransferStatus(quote: nil, status: "NOT_FOUND", substatus: nil, sending: nil, receiving: nil,
                                                fromAddress: nil, toAddress: nil, tool: nil)
        let value = try await fetch("status", query: query, ifAbsent: { _ in notIndexed })
        if statusCache.count >= 64, let oldest = statusCache.min(by: { $0.value.date < $1.value.date })?.key {
            statusCache.removeValue(forKey: oldest)
        }
        statusCache[key] = .init(date: now(), value: value)
        return value
    }

    private func waitForQuota() async throws {
        let latestAutomaticRetry = now().addingTimeInterval(60)
        while let retry = quotaRetryAt, retry > now() {
            // Long provider windows remain real errors; never spin or leave an
            // editor request sleeping for hours. Short waits are cancellable.
            guard Self.waitsForQuota, retry <= latestAutomaticRetry else { throw OathSwapRouteIssue.rateLimited }
            try await Task.sleep(for: .seconds(retry.timeIntervalSince(now())))
            try Task.checkCancellation()
        }
    }

    static func quotaRetryDelay(_ response: HTTPURLResponse, now: Date) -> TimeInterval {
        let retry = response.value(forHTTPHeaderField: "Retry-After")
        if let retry, retry.utf8.count <= 64 {
            if let seconds = Double(retry), seconds.isFinite, seconds >= 0 { return min(86_400, max(1, seconds)) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: retry) { return min(86_400, max(1, date.timeIntervalSince(now))) }
        }
        if let reset = response.value(forHTTPHeaderField: "ratelimit-reset"), reset.utf8.count <= 16,
           let seconds = Double(reset), seconds.isFinite, seconds >= 0 { return min(86_400, max(1, seconds)) }
        return 60
    }

    private func fetch<Response: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                                                       ifAbsent: ((OathSwapRouteIssue.Reasons?) -> Response)? = nil,
                                                       automaticallyRetryQuota: Bool = true) async throws -> Response {
        try await waitForQuota()
        try Task.checkCancellation()
        guard var url = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            throw OathDiagnostics.failure(URLError(.badURL), reason: "catalog_origin")
        }
        url.path = "/v1/" + path
        url.queryItems = query.isEmpty ? nil : query
        guard let endpoint = url.url else {
            throw OathDiagnostics.failure(URLError(.badURL), reason: "catalog_url")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 35)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        do { try gateway.authorize(&request) }
        catch {
            OathDiagnostics.record(error, component: "swap", operation: "sign_lifi_request")
            throw error
        }
        let (data, response) = try await DiagnosticHTTP.data(for: request, session: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw OathDiagnostics.failure(URLError(.badServerResponse), reason: "non_http_response")
        }
        // Authentication and quota failures are service failures on every endpoint,
        // including catalog/status reads. Never interpret them as an absent route.
        if [401, 403].contains(http.statusCode) { throw OathSwapRouteIssue.unavailable }
        if let reserve = DiagnosticHTTP.liFiBitcoinFeeReserve(data, status: http.statusCode, request: request) {
            throw OathSwapFundingError.bitcoinFeeReserve(reserve)
        }
        if DiagnosticHTTP.liFiSuiCoinShortfall(data, status: http.statusCode, request: request) {
            throw OathSwapFundingError.amountNeedsFeeReserve
        }
        let rejection = !(200..<300).contains(http.statusCode) && data.count <= 512_000
            ? try? JSONDecoder().decode(ProviderRejection.self, from: data) : nil
        if http.statusCode == 429 || rejection?.code == 1005 {
            // DiagnosticHTTP has recorded the original rejection. Share the
            // deadline with all catalog/quote/status work, including new edits.
            let delay = Self.quotaRetryDelay(http, now: now())
            quotaRetryAt = max(quotaRetryAt ?? .distantPast, now().addingTimeInterval(delay))
            guard Self.waitsForQuota, automaticallyRetryQuota, delay <= 60 else { throw OathSwapRouteIssue.rateLimited }
            return try await fetch(path, query: query, body: body, ifAbsent: ifAbsent, automaticallyRetryQuota: false)
        }
        if ["advanced/routes", "advanced/stepTransaction", "quote"].contains(path), !(200..<300).contains(http.statusCode) {
            if [408, 504].contains(http.statusCode) || rejection?.code == 1009 { throw OathSwapRouteIssue.timedOut }
            if rejection?.code == 1007 { throw OathSwapRouteIssue.priceChanged }
            if ["quote", "advanced/stepTransaction"].contains(path), let message = rejection?.message {
                if http.statusCode == 409 && message == "Slippage too large" { throw OathSwapRouteIssue.priceChanged }
                if http.statusCode == 422 {
                    if rejection?.code == 1004, message == "Stellar sender account is not funded" {
                        throw OathSwapRouteIssue.stellarSenderUnfunded
                    }
                    let stepFailed = message.contains("Step simulation failed:")
                    if stepFailed, message.contains("TransferFromFailed()") { throw SimulationFailure.transferFrom }
                    if stepFailed, message.contains("InsufficientReturnAmount()") { throw OathSwapRouteIssue.priceChanged }
                    if stepFailed || message.hasPrefix("None of the available routes could successfully generate a tx") {
                        throw SimulationFailure.construction
                    }
                }
            }
            if DiagnosticHTTP.expectedLiFiNoQuote(data, status: http.statusCode, request: request) {
                if let reason = rejection?.errors?.issue {
                    reportProviderFailure(rejection?.errors, issue: reason)
                    throw reason
                }
                if let ifAbsent { return ifAbsent(rejection?.errors) }
                throw OathSwapFailure.noRoute
            }
            if [400, 404, 422].contains(http.statusCode), let reason = rejection?.errors?.issue { throw reason }
        }
        if let ifAbsent, DiagnosticHTTP.expectedLiFiStatusNotFound(data, status: http.statusCode, request: request) {
            return ifAbsent(nil)
        }
        if path == "token", let ifAbsent, DiagnosticHTTP.expectedMarketDataAbsence(data, status: http.statusCode, request: request) {
            return ifAbsent(nil)
        }
        if path == "quote", [400, 404].contains(http.statusCode),
           let rejection = try? JSONDecoder().decode(ProviderRejection.self, from: data), [1002, 1003].contains(rejection.code ?? 0) {
            throw OathSwapFailure.noRoute
        }
        guard (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse) // DiagnosticHTTP recorded the original HTTP failure.
        }
        guard data.count <= 64 * 1024 * 1024 else {
            throw OathDiagnostics.failure(URLError(.dataLengthExceedsMaximum), reason: "catalog_response_size")
        }
        do { return try JSONDecoder().decode(Response.self, from: data) } catch {
            OathDiagnostics.record(error, component: "swap", operation: "decode_" + (body == nil ? path : "routes"))
            throw error
        }
    }
}

/// The editor and its review sheet observe the same read-only quote. A result belongs to one exact draft.
@MainActor @Observable final class OathSwapQuoteModel {
    enum Phase {
        case loading, available(OathLiFiRoutes.Route), multipleSteps(OathLiFiRoutes.Route), unavailable, failed(OathSwapRouteIssue)

        var missingAmountTitle: OathStringKey? {
            switch self {
            case .loading: .exploreLoading
            case .unavailable, .failed: .sendFeeUnavailable
            case .available, .multipleSteps: nil
            }
        }
    }
    private var key: OathSwapReview.ID?
    private(set) var availableID: OathSwapReview.ID?
    private var value = Phase.loading
    private var displayed: (id: OathSwapReview.ID, route: OathLiFiRoutes.Route)?
    private(set) var updated: ContinuousClock.Instant?
    private(set) var generation = UUID()
    private var comparisonPending = false
    private var requestID: UUID?
    private var appliedRequestID: UUID?
    private(set) var isComparing = false
    private let now: () -> ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) { self.now = now }

    var remaining: Duration { updated.map { now().duration(to: $0.advanced(by: .seconds(30))) } ?? .zero }

    func phase(for review: OathSwapReview) -> Phase { key == review.id ? value : .loading }
    /// Display continuity never grants permission to sign an expired or superseded quote.
    func displayRoute(for review: OathSwapReview) -> OathLiFiRoutes.Route? {
        displayed?.id == review.id ? displayed?.route : nil
    }

    /// Max already obtained this exact amount while checking fees. Show it without
    /// ending a live comparison or marking the remaining providers as compared.
    @discardableResult func seed(_ route: OathLiFiRoutes.Route, for review: OathSwapReview,
                                 received: ContinuousClock.Instant) -> Bool {
        guard route.matches(review), received <= now(), received.duration(to: now()) < .seconds(30) else { return false }
        guard availableID != review.id || !isFresh(for: review) else { return true }
        if key != review.id {
            requestID = nil
            isComparing = false
        }
        install(route, for: review, received: received)
        comparisonPending = true
        appliedRequestID = requestID
        return true
    }

    @discardableResult func accept(_ route: OathLiFiRoutes.Route, for review: OathSwapReview,
                                   received: ContinuousClock.Instant) -> Bool {
        guard route.matches(review), received <= now(), received.duration(to: now()) < .seconds(30) else { return false }
        requestID = nil
        isComparing = false
        comparisonPending = false
        install(route, for: review, received: received)
        return true
    }

    private func install(_ route: OathLiFiRoutes.Route, for review: OathSwapReview, received: ContinuousClock.Instant) {
        generation = UUID()
        key = review.id
        value = route.steps.count == 1 ? .available(route) : .multipleSteps(route)
        displayed = (review.id, route)
        availableID = route.canPrepare ? review.id : nil
        updated = received
    }
    func isFresh(for review: OathSwapReview) -> Bool {
        key == review.id && remaining > .zero
    }
    func canOpenReview(for review: OathSwapReview) -> Bool {
        review.accounts != nil && availableID == review.id && isFresh(for: review)
    }
    func allowsAuthorization(of review: OathSwapReview, funded: Bool) -> Bool {
        guard funded, isFresh(for: review) else { return false }
        return availableID == review.id
    }
    func receivedExecutable(for id: OathSwapReview.ID, generation request: UUID, at received: ContinuousClock.Instant) {
        guard generation == request, availableID == id, let updated, received > updated, received <= now() else { return }
        self.updated = received
    }

    func reset(keepingDisplay: Bool = false) {
        requestID = nil; isComparing = false; comparisonPending = false
        generation = UUID(); key = nil; availableID = nil; value = .loading; updated = nil
        if !keepingDisplay { displayed = nil }
    }

    /// The editor owns this task. Edits and navigation cancel the wait along with the lookup.
    func loadForEditor(_ review: OathSwapReview, networks: [OathSwapNetwork], catalog: OathLiFiCatalog,
                       immediate: Bool, forceRefresh: Bool) async {
        var delay = Duration.seconds(3)
        var retrying = false
        while !Task.isCancelled {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await load(review, networks: networks, catalog: catalog,
                           immediate: immediate || retrying, forceRefresh: forceRefresh || retrying)
            }
            // A price-impact rejection stays actionable while the visible
            // editor checks for a better route at the normal quote interval.
            guard case .failed(let issue) = phase(for: review),
                  issue.retriesAutomatically || issue == .priceImpactTooHigh else { return }
            let failedGeneration = generation
            if issue == .rateLimited || issue == .priceImpactTooHigh { delay = .seconds(30) }
            do { try await Task.sleep(for: delay) } catch { return }
            guard generation == failedGeneration, !isComparing else { return }
            delay = min(delay * 2, .seconds(30))
            retrying = true
        }
    }

    func load(_ review: OathSwapReview, networks: [OathSwapNetwork], catalog: OathLiFiCatalog, immediate: Bool,
              forceRefresh: Bool = false) async {
        guard !Task.isCancelled, forceRefresh || comparisonPending || !isFresh(for: review) else { return }
        let request = UUID()
        OathSwapTiming.mark("Quote lookup started", request)
        if comparisonPending, isFresh(for: review), !forceRefresh {
            // The fee-adjusted Max quote is already one candidate in this comparison.
            // A replay of identical terms must not restart its in-flight funding check.
            appliedRequestID = request
        } else {
            comparisonPending = false
        }
        requestID = request
        isComparing = true
        defer {
            if requestID == request {
                requestID = nil
                isComparing = false
                if !Task.isCancelled { comparisonPending = false }
            }
        }
        // A refresh is a replacement attempt, not evidence that a still-fresh
        // quote is invalid. Keep its generation/funding checks until new terms
        // arrive. A different intent or an expired quote cannot use this path.
        if availableID != review.id || !isFresh(for: review) {
            generation = request
            availableID = nil
            // Avoid flashing an empty amount and hiding the recovery action
            // on each background retry. Edits still start a new lookup.
            switch phase(for: review) {
            case .failed: break
            default: value = .loading
            }
            key = review.id
            updated = nil
        }
        do {
            if !immediate { try await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, requestID == request else { return }
            // Max/review need an immediate display, not another forced network
            // round-trip. Only an explicit refresh bypasses the current cache.
            let route = try await catalog.route(for: review, networks: networks, refresh: forceRefresh) { route in
                await self.receive(route, for: review, request: request)
            }
            guard !Task.isCancelled, requestID == request else { return }
            if let route { receive(route, for: review, request: request) }
            else if availableID == nil || !isFresh(for: review) {
                availableID = nil
                value = .unavailable
            }
        } catch {
            // diagnostics: lifi-catalog-presentation
            // Navigation and edits cancel the lookup. The catalog records provider failures.
            guard !Task.isCancelled, requestID == request else { return }
            if availableID == nil || !isFresh(for: review) {
                availableID = nil
                let issue = OathSwapRouteIssue.transport(error)
                if issue == .priceImpactTooHigh { displayed = nil }
                value = .failed(issue)
            }
        }
    }

    private func receive(_ route: OathLiFiRoutes.Route, for review: OathSwapReview, request: UUID) {
        guard requestID == request, route.matches(review) else { return }
        if appliedRequestID == request, availableID == review.id, isFresh(for: review), let previous = displayed?.route {
            // A late replay or slower, worse provider cannot replace a better payout.
            if EVMSendAmount.less(route.comparablePayout, previous.comparablePayout) { return }
            if route.toAmount == previous.toAmount, route.toAmountMin == previous.toAmountMin,
               route.steps.map(\.toolDetails.name) == previous.steps.map(\.toolDetails.name) { return }
        }
        // Compare alternatives within this lookup, never against an older market
        // price. An identical or lower fresh replacement still needs new funding
        // validation and must be allowed to replace a quote that expires mid-read.
        appliedRequestID = request
        install(route, for: review, received: now())
        if route.canPrepare { OathSwapTiming.mark("Quote ready for review", request) }
    }
}
