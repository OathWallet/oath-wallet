import Foundation

@main struct CheckSwapBackground {
    actor Reads {
        var active = 0
        var peak = 0
        var cancellations = 0
        func read(_ value: Int, delay: Duration = .milliseconds(100)) async throws -> Int {
            active += 1; peak = max(peak, active)
            defer { active -= 1 }
            do { try await Task.sleep(for: delay) }
            catch { cancellations += 1; throw error }
            return value
        }
    }
    enum Failure: Error { case balance }
    @MainActor static func main() async throws {
        try await CheckSwapPreview.main()
        try await CheckSwapMaximum.main()
        try await parallelReads()
        try await displayContinuity()
        try await bridgeCache()
        try await automaticRecovery()
        try await basePriceImpact()
        print("Background checks passed: immediate Max wiring, parallel reads, cancellation, error propagation, exact quote display and expiry gates.")
    }

    @MainActor static func basePriceImpact() async throws {
        let fixture = ProviderFixture.state
        fixture.mode("baseImpact")
        defer { fixture.mode("normal") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderFixture.self]
        let catalog = OathLiFiCatalog(session: URLSession(configuration: configuration), evm: [8453: .base],
            uniswapQuote: { _, _ in throw OathSwapFailure.noRoute }, canonical: { value, _ in value.lowercased() })
        let networks = try await catalog.networks()
        let base = networks.first { $0.id == 8453 }!
        func asset(_ address: String, _ symbol: String) -> OathSwapAsset {
            .init(network: base, token: .init(chainId: 8453, address: address, symbol: symbol, name: symbol,
                decimals: 6, logoURI: nil, verificationStatus: nil), walletReference: address)
        }
        let item = OathSwapReview(source: asset(ProviderFixture.baseAUSD, "AUSD"), destination: asset(ProviderFixture.baseUSDC, "USDC"),
            atomic: "12281529", accounts: .init(sender: ProviderFixture.owner, recipient: ProviderFixture.owner))
        let model = OathSwapQuoteModel()
        precondition(model.phase(for: item).missingAmountTitle == .exploreLoading)
        let blocked = Task {
            await model.loadForEditor(item, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
        }
        defer { blocked.cancel() }
        for _ in 0..<100 {
            if case .failed = model.phase(for: item) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed(.priceImpactTooHigh) = model.phase(for: item) else { fatalError("Masked price-impact rejection") }
        precondition(model.phase(for: item).missingAmountTitle == .sendFeeUnavailable)
        precondition(!model.canOpenReview(for: item) && !model.allowsAuthorization(of: item, funded: true))
        precondition(model.displayRoute(for: item) == nil)
        blocked.cancel()
        await blocked.value
        let changed = OathSwapReview(source: item.source, destination: item.destination, atomic: "100000", accounts: item.accounts)
        precondition(model.phase(for: changed).missingAmountTitle == .exploreLoading)
        fixture.mode("baseImpactAlternate")
        await model.load(item, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
        precondition(model.phase(for: item).missingAmountTitle == nil && model.canOpenReview(for: item))
        precondition(model.displayRoute(for: item)?.toAmount == "12200000" && model.displayRoute(for: changed) == nil)
        precondition(!model.allowsAuthorization(of: item, funded: false))
        model.reset(keepingDisplay: true)
        fixture.mode("baseImpact")
        await model.load(item, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
        precondition(model.displayRoute(for: item) == nil && !model.canOpenReview(for: item))
        print("Passed Base AUSD price-impact rejection, valid alternate route, edit isolation and stale payout removal.")
    }

    @MainActor static func automaticRecovery() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderFixture.self]
        let catalog = CheckSwapPreview.makeCatalog(session: URLSession(configuration: configuration), evm: [1: .ethereum, 56: .bnb])
        let fixture = ProviderFixture.state
        fixture.mode("normal")
        defer { fixture.mode("normal") }
        let networks = try await catalog.networks()
        let eth = networks.first { $0.id == 1 }!, bnb = networks.first { $0.id == 56 }!
        let usdc = try await catalog.tokens(on: eth).first { $0.token.address == CheckSwapPreview.usdc }!
        let pay = OathSwapAsset(network: eth, token: eth.nativeToken, walletReference: "native")
        let bridge = OathSwapAsset(network: bnb, token: bnb.nativeToken, walletReference: "native")
        for destination in [usdc, bridge] {
            let item = OathSwapReview(source: pay, destination: destination, atomic: "10000000000000000")
            let model = OathSwapQuoteModel()
            let before = fixture.count("routes")
            fixture.mode("outage")
            let lookup = Task {
                await model.loadForEditor(item, networks: networks, catalog: catalog, immediate: true, forceRefresh: false)
            }
            defer { lookup.cancel() }
            for _ in 0..<100 {
                if case .failed = model.phase(for: item) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard case .failed(.unavailable) = model.phase(for: item) else { fatalError("Missing outage") }
            precondition(!model.allowsAuthorization(of: item, funded: true))
            fixture.mode("normal")
            for _ in 0..<100 where model.availableID == nil { try await Task.sleep(for: .milliseconds(50)) }
            precondition(model.availableID == item.id && fixture.count("routes") == before + 2)
            await lookup.value

            fixture.mode("outage")
            model.reset()
            let cancelled = Task {
                await model.loadForEditor(item, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
            }
            for _ in 0..<100 {
                if case .failed = model.phase(for: item) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard case .failed = model.phase(for: item) else { fatalError("Missing failure before edit") }
            cancelled.cancel()
            await cancelled.value
            precondition(fixture.count("routes") == before + 3 && model.availableID == nil)
        }
        precondition(!OathSwapRouteIssue.noRoute.retriesAutomatically && !OathSwapRouteIssue.tooLow.retriesAutomatically)
        print("Passed automatic swap and bridge recovery, authorization gating and cancellation during retry.")
    }

    @MainActor static func bridgeCache() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderFixture.self]
        ProviderFixture.state.mode("normal")
        let catalog = OathLiFiCatalog(session: URLSession(configuration: configuration), evm: [1: .ethereum, 56: .bnb],
            uniswapQuote: { _, _ in fatalError("A bridge requested a same-chain Uniswap quote") }, canonical: { value, _ in value.lowercased() })
        let networks = try await catalog.networks()
        let from = networks.first { $0.id == 1 }!, to = networks.first { $0.id == 56 }!
        let review = OathSwapReview(source: .init(network: from, token: from.nativeToken, walletReference: "native"),
            destination: .init(network: to, token: to.nativeToken, walletReference: "native"), atomic: "10000000000000000")
        let before = ProviderFixture.state.count("routes")
        for _ in 0..<2 {
            let route = try await catalog.route(for: review, networks: networks)
            precondition(route?.matches(review) == true)
        }
        precondition(ProviderFixture.state.count("routes") == before + 1, "Enabling Uniswap disabled the bridge preview cache")
        _ = try await catalog.route(for: review, networks: networks, refresh: true)
        precondition(ProviderFixture.state.count("routes") == before + 2, "Explicit bridge refresh did not request a new route")
        print("Passed bridge quote caching and explicit refresh with both providers enabled.")
    }

    @MainActor static func parallelReads() async throws {
        var serial: [Double] = [], parallel: [Double] = []
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        for _ in 0..<5 {
            let baseline = Reads(), clock = ContinuousClock()
            var start = clock.now
            _ = try await baseline.read(1)
            _ = try await baseline.read(2)
            serial.append(milliseconds(start.duration(to: clock.now)))
            let reads = Reads()
            start = clock.now
            let task = Task { await OathSwapBackgroundRead.pair({ try await reads.read(1) }, { try await reads.read(2) }) }
            // A main-actor action must remain runnable while provider reads are suspended.
            try await Task.sleep(for: .milliseconds(20))
            let active = await reads.active
            precondition(active == 2, "Independent reads were serialized or blocked the main actor")
            let (balance, quote) = await task.value
            let balanceValue = try balance.get(), quoteValue = try quote.get()
            precondition(balanceValue == 1 && quoteValue == 2)
            parallel.append(milliseconds(start.duration(to: clock.now)))
            let peak = await reads.peak
            precondition(peak == 2)
        }
        let reads = Reads()
        let (failure, success) = await OathSwapBackgroundRead.pair({ () async throws -> Int in throw Failure.balance }, { try await reads.read(7) })
        if case .failure(Failure.balance) = failure {} else { fatalError("Original balance error was lost") }
        let successfulValue = try success.get()
        precondition(successfulValue == 7, "Balance failure erased an independent quote")
        let cancelled = Reads()
        let task = Task { await OathSwapBackgroundRead.pair({ try await cancelled.read(1, delay: .seconds(5)) }, { try await cancelled.read(2, delay: .seconds(5)) }) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        let outcomes = await task.value
        for outcome in [outcomes.0, outcomes.1] {
            if case .failure(is CancellationError) = outcome {} else { fatalError("Cancellation escaped the task tree") }
        }
        let count = await cancelled.cancellations
        precondition(count == 2)
        let a = serial.sorted()[2], b = parallel.sorted()[2]
        print(String(format: "Controlled independent-read benchmark (5 runs, 100 ms per read): serial %.1f ms, parallel %.1f ms; %.1f%% shorter. No live-network latency claim.", a, b, (a-b)/a*100))
    }

    @MainActor static func displayContinuity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderFixture.self]
        let catalog = CheckSwapPreview.makeCatalog(session: URLSession(configuration: configuration), evm: [1: .ethereum, 56: .bnb])
        ProviderFixture.state.mode("normal")
        let networks = try await catalog.networks()
        let source = networks.first { $0.id == 1 }!
        let destination = networks.first { $0.id == 56 }!
        let tokens = try await catalog.tokens(on: destination)
        let pay = OathSwapAsset(network: source, token: source.nativeToken, walletReference: "native")
        let receive = tokens.first { $0.token.address == CheckSwapPreview.usdc } ?? tokens[0]
        let review = OathSwapReview(source: pay, destination: receive, atomic: "10000000000000000")
        let route = try JSONDecoder().decode(OathLiFiRoutes.Route.self, from: JSONSerialization.data(withJSONObject:
            CheckSwapPreview.route(56, address: receive.token.address, decimals: receive.token.decimals)))
        final class Clock { var instant = ContinuousClock.now }
        let clock = Clock()
        let model = OathSwapQuoteModel(now: { clock.instant })
        precondition(model.accept(route, for: review, received: clock.instant))
        precondition(model.displayRoute(for: review)?.toAmount == route.toAmount)
        precondition(model.allowsAuthorization(of: review, funded: true))
        clock.instant = clock.instant.advanced(by: .seconds(31))
        precondition(!model.allowsAuthorization(of: review, funded: true))
        precondition(model.displayRoute(for: review)?.toAmount == route.toAmount)
        model.reset(keepingDisplay: true)
        precondition(model.displayRoute(for: review)?.toAmount == route.toAmount && model.availableID == nil)
        let changed = OathSwapReview(source: pay, destination: receive, atomic: "20000000000000000")
        precondition(model.displayRoute(for: changed) == nil)
        precondition(!model.accept(route, for: changed, received: clock.instant))
        precondition(!model.accept(route, for: review, received: clock.instant.advanced(by: .seconds(1))))
        let refresh = Task { await model.load(review, networks: networks, catalog: catalog, immediate: false) }
        try await Task.sleep(for: .milliseconds(20))
        precondition(model.displayRoute(for: review)?.toAmount == route.toAmount)
        precondition(!model.allowsAuthorization(of: review, funded: true))
        refresh.cancel()
        await refresh.value
        precondition(model.availableID == nil)
        precondition(model.accept(route, for: review, received: clock.instant))
        precondition(!model.allowsAuthorization(of: review, funded: false))
        model.reset()
        precondition(model.displayRoute(for: review) == nil && model.availableID == nil)

        let pending = Task { await model.load(review, networks: networks, catalog: catalog, immediate: false) }
        for _ in 0..<100 where !model.isComparing { await Task.yield() }
        precondition(model.isComparing, "The regression must reset an in-flight quote")
        model.reset()
        await pending.value
        precondition(model.displayRoute(for: review) == nil && model.availableID == nil && !model.isComparing,
                     "An old quote must not restore receive amounts after submission clears the editor")
        print("Passed submitted amount reset: token/currency input, preserved review terms and late quote invalidation.")
    }
}
