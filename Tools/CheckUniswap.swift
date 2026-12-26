import Foundation
import OathAnkr

/// Uses actual unsigned provider calldata, not a duplicate encoder. No networking,
/// private keys or signing. Only deadlines are moved forward for repeatable checks.
enum CheckUniswap {
    static func run(directory: URL) async throws {
        let decoder = JSONDecoder()
        var count = 0, rejected = 0
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).sorted(by: { $0.path < $1.path }) where file.pathExtension == "json" {
            var fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            guard var object = fixture["quote"] as? [String: Any], let request = fixture["intent"] as? [String: Any],
                  var metadata = object["uniswap"] as? [String: Any], let old = metadata["deadline"] as? UInt64,
                  var transaction = object["transactionRequest"] as? [String: Any], let oldData = transaction["data"] as? String else { continue }
            let deadline = UInt64(Date.now.timeIntervalSince1970) + 600
            func word(_ value: UInt64) -> String { String(repeating: "0", count: 64 - String(value, radix: 16).count) + String(value, radix: 16) }
            transaction["data"] = oldData.replacingOccurrences(of: word(old), with: word(deadline))
            metadata["deadline"] = deadline
            object["uniswap"] = metadata; object["transactionRequest"] = transaction
            fixture["quote"] = object
            let id = (request["chainId"] as! NSNumber).uint64Value
            let chain = EVMSendNetwork.allCases.first { $0.chainID == id }!
            let appChain = OathImportChain(rawValue: chain.rawValue)!
            let evm = [id: appChain]
            let network = OathUniswapDeployments.networks(evm: evm).first!
            func asset(_ key: String, _ decimals: String) -> OathSwapAsset {
                let address = request[key] as! String
                if address == EVMPermissionRemoval.zero || network.isNative(address) {
                    return .init(network: network, token: network.nativeToken, walletReference: "native")
                }
                return .init(network: network, token: .init(chainId: id, address: address, symbol: "TOKEN", name: "Token",
                    decimals: request[decimals] as! Int, logoURI: nil, verificationStatus: nil), walletReference: address)
            }
            let source = asset("tokenIn", "decimalsIn"), destination = asset("tokenOut", "decimalsOut")
            let amount = try OathSwapBudget.scale(request["amount"] as! String, from: request["decimalsIn"] as! Int, to: source.token.decimals)
            let initial = OathLiFiIntent(source: source, destination: destination, sender: request["sender"] as! String,
                recipient: request["recipient"] as! String, amount: amount, minimum: "0")
            func bind(_ value: [String: Any]) throws -> OathLiFiQuote {
                let data = try JSONSerialization.data(withJSONObject: value)
                struct Envelope: Decodable { let uniswap: OathUniswapQuote }
                var m = try decoder.decode(Envelope.self, from: data).uniswap
                // Fixture setup represents the successful factory check. Mutated
                // transactions must still match this independently bound address.
                if m.version == "v1" { m.verifiedV1Exchange = transaction["to"] as? String }
                return try m.rebind(decoder.decode(OathLiFiQuote.self, from: data), intent: initial)
            }
            do {
                let quote = try bind(object), intent = initial.withMinimum(quote.estimate.toAmountMin)
                let built = try OathLiFiEVMTransaction(quote: quote, intent: intent)
                // Supply exactly enough for this recorded input and one measured
                // fee envelope. Token balances stay independent of that reserve.
                let balance = source.isNative ? try EVMSendAmount.add(amount, "17") : amount
                let funds = OathSwapBudget(asset: balance, native: source.isNative ? balance : "17", usesNativeBalance: source.isNative)
                let max = try await OathSwapMaximum.quoted(source: source, funds: funds) { requested in
                    if requested != amount {
                        try CheckSwapRoute.require(source.isNative && requested == balance, "Uniswap Max changed the token input")
                        throw OathSwapFundingError.measuredCapacity(amount)
                    }
                    return quote
                } fundingFee: { requested, reviewed in
                    try CheckSwapRoute.require(requested == reviewed.action.fromAmount, "Uniswap stale Max quote")
                    _ = try OathLiFiEVMTransaction(quote: reviewed, intent: intent)
                    return "17"
                }
                try CheckSwapRoute.require(max == amount, "Uniswap Max lost the reviewed input")
                let expectsApproval = !OathUniswapQuote.nativeValue(source) && quote.uniswap?.version != "unwrap"
                try CheckSwapRoute.require((built.allowance != nil) == expectsApproval && (built.reset != nil) == expectsApproval, "Uniswap approval mismatch: " + file.lastPathComponent)
                try CheckSwapRoute.require(quote.estimate.toAmount != "0", "missing payout")
                count += 1
                for change in ["recipient", "chain", "amount", "minimum", "router", "value", "truncated", "expiry"] {
                    var bad = object
                    var action = bad["action"] as! [String: Any], tx = bad["transactionRequest"] as! [String: Any]
                    var estimate = bad["estimate"] as! [String: Any], meta = bad["uniswap"] as! [String: Any]
                    switch change {
                    case "recipient": action["toAddress"] = "0x000000000000000000000000000000000000dead"
                    case "chain": tx["chainId"] = 999999
                    case "amount": action["fromAmount"] = "1"
                    case "minimum": estimate["toAmountMin"] = try EVMSendAmount.add(estimate["toAmount"] as! String, "1")
                    case "router": tx["to"] = "0x000000000000000000000000000000000000dead"
                    case "value": tx["value"] = "999999999999999999999999"
                    case "truncated": tx["data"] = String((tx["data"] as! String).prefix(8))
                    default: meta["deadline"] = 1
                    }
                    bad["action"] = action; bad["transactionRequest"] = tx; bad["estimate"] = estimate; bad["uniswap"] = meta
                    do { let b = try bind(bad); _ = try OathLiFiEVMTransaction(quote: b, intent: intent); fatalError("Accepted modified Uniswap " + change + " in " + file.lastPathComponent) }
                    catch { rejected += 1 }
                }
                // A failed independent provider must preserve the validated alternative.
                let selected = try OathSwapProviderChoice.quote(.failure(URLError(.timedOut)), .success(quote))
                try CheckSwapRoute.require(selected.tool == quote.tool, "provider fallback lost quote")
                if count == 1 { try await catalogChecks(quote: quote, intent: intent) }
                if file.lastPathComponent == "ethereum-V3-native.json" {
                    try await checkSharedClient(object, intent: initial)
                    var higher = object
                    var estimate = higher["estimate"] as! [String: Any]
                    estimate["toAmount"] = try EVMSendAmount.add(quote.estimate.toAmount, "100")
                    higher["estimate"] = estimate
                    try await progressiveChecks(quote: quote, better: bind(higher), intent: intent)
                }
            } catch { fatalError("Uniswap fixture failed: " + file.lastPathComponent + " (" + String(describing: error) + ")") }
        }
        try CheckSwapRoute.require(count >= 20, "Missing recorded Uniswap fixtures")
        print("Passed \(count) real Uniswap calldata fixtures and \(rejected) altered-transaction rejections, including native aliases, wrap and approvals.")
    }

    private static func checkSharedClient(_ object: [String: Any], intent: OathLiFiIntent) async throws {
        for strictFirst in [true, false] {
            UniswapClientFixture.state.configure(try JSONSerialization.data(withJSONObject: object))
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UniswapClientFixture.self]
            let client = OathUniswapClient(origin: URL(string: "https://uniswap.example")!, session: .init(configuration: config))
            let floor = try EVMSendAmount.add((object["estimate"] as! [String: Any])["toAmount"] as! String, "1")
            let strict = intent.withMinimum(floor)
            let first = Task { try await client.quote(strictFirst ? strict : intent) }
            try await Task.sleep(for: .milliseconds(10))
            let second = Task { try await client.quote(strictFirst ? intent : strict) }
            for (task, rejects) in [(first, strictFirst), (second, !strictFirst)] {
                do { _ = try await task.value; precondition(!rejects, "Shared quote bypassed caller minimum") }
                catch { precondition(rejects && error as? OathSwapRouteIssue == .priceChanged, "One observer poisoned the shared quote") }
            }
            _ = try await client.quote(intent)
            do { _ = try await client.quote(strict); fatalError("Cached quote ignored minimum") }
            catch { precondition(error as? OathSwapRouteIssue == .priceChanged) }
            precondition(UniswapClientFixture.state.count == 1, "Concurrent minimum checks duplicated discovery")
        }
        print("Passed shared Uniswap client checks: independent payout floors in both arrival orders, one request, and cached revalidation.")
    }

    private actor Probe {
        var calls = 0
        func hit() { calls += 1 }
    }

    @MainActor private static func progressiveChecks(quote: OathLiFiQuote, better: OathLiFiQuote,
                                                     intent: OathLiFiIntent) async throws {
        let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
                                   accounts: .init(sender: intent.sender, recipient: intent.recipient))
        for scenario in ["better", "worse", "failed", "quota", "fast-failure", "all-failed", "edit", "seed"] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UniswapCatalogFixture.self]
            let calls = Probe()
            let first = scenario == "worse" ? better : quote
            let catalog = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: scenario == "quota" ? "https://quota.example" : "https://offline.example")!,
                evm: [1: .ethereum], additionalNetworks: [intent.source.network], uniswapQuote: { _, pinned in
                    await calls.hit()
                    if pinned == "v1" {
                        try await Task.sleep(for: .milliseconds(400))
                        if ["failed", "all-failed", "quota"].contains(scenario) { throw OathSwapFailure.noRoute }
                        return scenario == "worse" ? quote : better
                    }
                    try await Task.sleep(for: .milliseconds(20))
                    if ["fast-failure", "all-failed"].contains(scenario) { throw OathSwapFailure.noRoute }
                    return first
                }, canonical: { value, _ in value.lowercased() })
            let model = OathSwapQuoteModel(), start = ContinuousClock.now
            if scenario == "seed" {
                precondition(model.seed(first.previewRoute(), for: review, received: .now))
                precondition(model.canOpenReview(for: review), "The fee-adjusted Max quote must open immediately")
                precondition(!model.allowsAuthorization(of: review, funded: false))
            }
            let task = Task { await model.load(review, networks: [intent.source.network], catalog: catalog, immediate: true) }
            // Poll only the host model; the slower provider is deliberately still pending.
            while (model.availableID == nil || !model.isComparing), start.duration(to: .now) < .milliseconds(300) {
                try await Task.sleep(for: .milliseconds(5))
            }
            if ["fast-failure", "all-failed"].contains(scenario) {
                precondition(model.availableID == nil && model.isComparing, "Failed fast provider ended a pending alternative")
                await task.value
                if scenario == "fast-failure" {
                    precondition(model.displayRoute(for: review)?.toAmount == better.estimate.toAmount && model.availableID == review.id)
                } else {
                    precondition(model.displayRoute(for: review) == nil && model.availableID == nil)
                    guard case .failed = model.phase(for: review) else { fatalError("All provider errors were hidden") }
                }
                precondition(!model.isComparing)
                continue
            }
            precondition(model.displayRoute(for: review)?.toAmount == first.estimate.toAmount && model.availableID == review.id,
                         "Fast valid quote was hidden behind the slow provider")
            precondition(model.isComparing, "Comparison ended before the slower provider returned")
            let generation = model.generation
            // Preparation must consume the already validated preview, not repeat provider discovery.
            let prepared = try await catalog.quoteForPreparation(intent, firstAvailable: true)
            precondition(prepared.estimate.toAmount == first.estimate.toAmount)
            precondition(start.duration(to: .now) < .milliseconds(300), "Preparation waited for the slow comparison")
            let count = await calls.calls
            precondition(count == 2, "Preparation duplicated provider requests")
            if scenario == "edit" {
                model.reset()
                task.cancel()
                await task.value
                precondition(model.displayRoute(for: review) == nil && model.availableID == nil && !model.isComparing,
                             "An edited amount received a stale quote")
            } else {
                if scenario == "seed" {
                    precondition(model.seed(first.previewRoute(), for: review, received: .now))
                    precondition(model.isComparing, "Max stopped an existing provider comparison")
                }
                await task.value
                let expected = ["failed", "quota"].contains(scenario) ? quote : better
                precondition(model.displayRoute(for: review)?.toAmount == expected.estimate.toAmount && !model.isComparing)
                if scenario == "quota" {
                    precondition(start.duration(to: .now) < .milliseconds(900), "Optional quota retry delayed the winner's refresh cycle")
                }
                if ["failed", "worse", "quota"].contains(scenario) {
                    precondition(model.generation == generation, "A worse or failed provider invalidated usable funding")
                } else {
                    precondition(model.generation != generation, "A better quote reused old funding approval")
                }
            }
        }
        for previous in [quote, better] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UniswapCatalogFixture.self]
            let catalog = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://offline.example")!,
                evm: [1: .ethereum], additionalNetworks: [intent.source.network], uniswapQuote: { _, pinned in
                    try await Task.sleep(for: .milliseconds(30))
                    if pinned == "v1" { throw OathSwapFailure.noRoute }
                    return quote
                }, canonical: { value, _ in value.lowercased() })
            var clock = ContinuousClock.now
            let model = OathSwapQuoteModel(now: { clock })
            precondition(model.accept(previous.previewRoute(), for: review, received: clock.advanced(by: .seconds(-29))))
            let generation = model.generation
            let refresh = Task { await model.load(review, networks: [intent.source.network], catalog: catalog,
                                                  immediate: true, forceRefresh: true) }
            await Task.yield()
            precondition(model.allowsAuthorization(of: review, funded: true), "Refresh prematurely invalidated current terms")
            clock = clock.advanced(by: .seconds(2))
            await refresh.value
            precondition(model.allowsAuthorization(of: review, funded: true), "Equal/lower fresh price was blocked by the expired quote")
            precondition(model.displayRoute(for: review)?.toAmount == quote.estimate.toAmount && model.generation != generation,
                         "New market terms reused old funding approval")
        }
        print("Passed progressive quote display, shared preparation, better-payout updates, worse/failed alternatives, all-provider failure, edit cancellation and Max seeding.")
        print("Passed equal/lower-price refreshes that expire during replacement, with new funding generations.")
    }

    private static func catalogChecks(quote: OathLiFiQuote, intent: OathLiFiIntent) async throws {
        let registry = Dictionary(uniqueKeysWithValues: EVMSendNetwork.allCases.compactMap { network -> (UInt64, OathImportChain)? in
            guard let chain = OathImportChain(rawValue: network.rawValue) else { return nil }
            return (network.chainID, chain)
        })
        let additions = OathUniswapDeployments.networks(evm: registry)
        let probe = Probe()
        func catalog(_ mode: String) -> OathLiFiCatalog {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UniswapCatalogFixture.self]
            return OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://\(mode).example")!,
                evm: registry, additionalNetworks: additions, additionalTokens: { OathUniswapDeployments.tokens(chain: $0) },
                uniswapQuote: { _, pinned in
                    if pinned == "v1" { throw OathSwapFailure.noRoute }
                    await probe.hit(); return quote
                }, canonical: { value, _ in value.lowercased() })
        }
        let offline = catalog("offline")
        let networks = try await offline.networks()
        try CheckSwapRoute.require(networks.count == 22, "Uniswap networks lost during LI.FI outage")
        for network in networks {
            let tokens = try await offline.tokens(on: network)
            try CheckSwapRoute.require(!tokens.isEmpty, "Offline catalog lost \(network.id)")
        }
        let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
                                   accounts: .init(sender: intent.sender, recipient: intent.recipient))
        for _ in 0..<2 {
            let route = try await offline.route(for: review, networks: networks)
            try CheckSwapRoute.require(route?.toAmount == quote.estimate.toAmount, "Provider winner lost to LI.FI cache")
        }
        let cachedCalls = await probe.calls
        try CheckSwapRoute.require(cachedCalls == 1, "Repeated preview did not reuse provider winner")
        _ = try await offline.route(for: review, networks: networks, refresh: true)
        let refreshedCalls = await probe.calls
        try CheckSwapRoute.require(refreshedCalls == 2, "Explicit retry reused stale provider winner")
        let prepared = try await offline.quoteForPreparation(intent)
        try CheckSwapRoute.require(prepared.tool == quote.tool, "LI.FI outage blocked Uniswap preparation")
        let independent = catalog("empty")
        for network in try await independent.networks() {
            // Fixture rejects every /tokens request: these networks must be
            // resolved from the independent catalog without contacting LI.FI.
            let tokens = try await independent.tokens(on: network)
            try CheckSwapRoute.require(!tokens.isEmpty, "Direct catalog empty")
        }
        let independentQuote = try await independent.quoteForPreparation(intent)
        try CheckSwapRoute.require(independentQuote.tool == quote.tool, "A LI.FI-only support check blocked Uniswap")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UniswapCatalogFixture.self]
        let noRoute = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://empty.example")!,
            evm: registry, additionalNetworks: additions,
            uniswapQuote: { _, _ in throw OathSwapFailure.noRoute }, canonical: { value, _ in value.lowercased() })
        do { _ = try await noRoute.quoteForPreparation(intent); fatalError("Expected supported Uniswap route absence") }
        catch { try CheckSwapRoute.require(OathSwapRouteIssue.transport(error) == .noRoute, "Ineligible LI.FI masked the eligible provider's no-route") }
        do {
            _ = try OathSwapProviderChoice.route(.success(nil), .failure(URLError(.timedOut)))
            fatalError("A provider outage became route absence")
        } catch { try CheckSwapRoute.require(OathSwapRouteIssue.transport(error) == .timedOut, "Lost the provider failure") }
        print("Passed 22-network catalog outage/coverage checks, independent-provider preparation, and preview cache refresh.")
    }
}

private final class UniswapCatalogFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, empty = url.host == "empty.example", quota = url.host == "quota.example"
        precondition(!empty || url.path == "/v1/chains", "Requested LI.FI data for an independent-only network")
        let body = empty ? "{\"chains\":[]}" : "{\"message\":\"unavailable\"}"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: empty ? 200 : quota ? 429 : 503,
            httpVersion: nil, headerFields: quota ? ["Retry-After": "1"] : nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class UniswapClientFixture: URLProtocol {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data(), requests = 0
        func configure(_ value: Data) { lock.lock(); defer { lock.unlock() }; data = value; requests = 0 }
        func reply() -> Data { lock.lock(); defer { lock.unlock() }; requests += 1; return data }
        var count: Int { lock.lock(); defer { lock.unlock() }; return requests }
    }
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let data = Self.state.reply()
        // A short controlled provider latency lets both observers attach.
        Thread.sleep(forTimeInterval: 0.1)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Host-only replacement for the wallet service. Deployment reads use a fixed
/// test chain/code response; live matrix results do not claim RPC simulation.
actor OathEVMSendService {
    static let shared = OathEVMSendService()
    func connection(_ network: EVMSendNetwork) throws -> EVMSendClient {
        try EVMSendClient(network: network, endpoints: [URL(string: "https://deployment.example")!],
            transport: UniswapDeploymentFixture(chain: network.chainID))
    }
}
private struct UniswapDeploymentFixture: AnkrTransport {
    let chain: UInt64
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let object = try JSONSerialization.jsonObject(with: request.httpBody!)
        func reply(_ body: [String: Any]) -> [String: Any] {
            let method = body["method"] as! String
            precondition(["eth_chainId", "eth_getCode"].contains(method), "Unexpected fixture RPC")
            let result = method == "eth_chainId" ? "0x" + String(chain, radix: 16) : "0x6000"
            return ["jsonrpc": "2.0", "id": body["id"]!, "result": result]
        }
        let response: Any = (object as? [[String: Any]]).map { $0.map(reply) } ?? reply(object as! [String: Any])
        return (try JSONSerialization.data(withJSONObject: response), 200)
    }
}
