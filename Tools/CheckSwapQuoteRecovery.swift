import Foundation
import OathAnkr

/// Uses the production catalog and EVM transaction validator. The optional live check
/// accepts public accounts and uses read-only chain calls for simulation and funding checks.
enum CheckSwapQuoteRecovery {
    static let owner = "0x" + String(repeating: "1", count: 40)
    static let router = "0x" + String(repeating: "2", count: 40)
    static let zero = EVMPermissionRemoval.zero
    static let registry: [UInt64: OathImportChain] = [137: .polygon, 999: .hyperevm, 56: .bnb, 10: .optimism, 1: .ethereum]

    static func run() async throws {
        try await checkRateLimits()
        try await checkRemainingSourceFees()
        try await checkFirstQuote()
        let modes = ["best", "cached", "other-chain", "same-chain", "next-step", "all-revert", "wrong-router", "wrong-recipient",
                     "solana-simulation", "solana-expired", "solana-exhausted", "solana-alternate", "solana-pinned", "solana-floor", "solana-owner", "solana-provider",
                     "wrong-amount", "approved-floor", "pinned", "wrong-tool", "erc20-approval", "bad-approval", "rate-limit", "server-error", "stellar-unfunded", "cancelled",
                     "wallet-sui", "wallet-stellar", "wallet-tron", "wallet-outage", "wallet-fee", "wallet-other-chain", "wallet-pinned", "wallet-floor", "wallet-exhausted", "wallet-owner", "wallet-combined",
                     "wallet-max-approval", "wallet-max-pinned-approval", "wallet-manual-approval", "wallet-max-native",
                     "wrapper-refresh", "wrapper-floor", "wrapper-wrong-tool", "max-route-outage", "max-route-http"]
        for mode in modes {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [QuoteRecoveryFixture.self]
            let catalog = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://" + mode + ".example")!,
                                         evm: registry, canonical: { value, _ in value })
            let networks = try await catalog.networks()
            let pair = QuoteRecoveryFixture.pair(mode)
            let source = networks.first { $0.id == pair.0 }!, destination = networks.first { $0.id == pair.1 }!
            let token = pair.0 == pair.1 ? OathLiFiToken(chainId: pair.1, address: router, symbol: "USD", name: "USD", decimals: 18,
                                                         logoURI: nil, verificationStatus: nil) : destination.nativeToken
            let payingToken = mode.hasSuffix("approval") ? OathLiFiToken(chainId: pair.0, address: QuoteRecoveryFixture.erc20, symbol: "USD",
                name: "USD", decimals: 18, logoURI: nil, verificationStatus: nil) : source.nativeToken
            let intent = OathLiFiIntent(source: .init(network: source, token: payingToken, walletReference: payingToken.address),
                                        destination: .init(network: destination, token: token, walletReference: token.address),
                                        sender: owner, recipient: owner, amount: "120", minimum: mode == "approved-floor" ? "110" : (mode == "wallet-floor" ? "101" : "0"))
            do {
                if mode.hasPrefix("solana-") {
                    let data = try JSONSerialization.data(withJSONObject: QuoteRecoveryFixture.step(mode, built: true))
                    let original = try JSONDecoder().decode(OathLiFiQuote.self, from: data)
                    var checks = 0
                    let bound = intent.withMinimum("110")
                    let pinned = mode == "solana-pinned" ? original.tool : nil
                    let prepared = try await OathSwapRouteChoice.preflight(original, intent: bound, catalog: catalog, pinnedTool: pinned) { candidate in
                        checks += 1
                        precondition(checks <= (["solana-alternate", "solana-exhausted"].contains(mode) ? 4 : 2))
                        if mode == "solana-owner" { throw SolanaSendError.wrongOwner }
                        if mode == "solana-expired" && checks == 1 { throw SolanaSendError.expired }
                        if checks == 1 || mode == "solana-exhausted" || mode == "solana-pinned" ||
                            (mode == "solana-alternate" && candidate.tool == original.tool) { throw SolanaSendError.simulationFailed }
                        return candidate
                    }
                    if mode == "solana-alternate" {
                        precondition(checks == 3 && prepared.tool == "bridge-b" && prepared.action.fromAmount == bound.amount)
                        continue
                    }
                    precondition(["solana-simulation", "solana-expired"].contains(mode))
                    precondition(checks == 2 && prepared.estimate.toAmount == "119" && prepared.tool == original.tool)
                    continue
                }
                if mode.hasPrefix("max-route-") {
                    if mode == "max-route-http" { _ = try await catalog.quoteForPreparation(intent, firstAvailable: true) }
                    let route = try await catalog.routeForMaximum(intent, networks: networks)
                    let direct = try await catalog.quoteForPreparation(intent, firstAvailable: true)
                    try CheckSwapRoute.require(route == nil && direct.action.fromAmount == intent.amount &&
                                               direct.transactionRequest != nil, "Max lost the executable bridge after a route lookup failed")
                    continue
                }
                if mode.hasPrefix("wallet-") {
                    let data = try JSONSerialization.data(withJSONObject: QuoteRecoveryFixture.step(mode, built: true))
                    var original = try JSONDecoder().decode(OathLiFiQuote.self, from: data)
                    if mode == "wallet-combined" { original.routingExclusions = [.init(name: "denyExchanges", value: "previous-exchange")] }
                    let pinned = ["wallet-pinned", "wallet-max-pinned-approval"].contains(mode) ? "bridge-a" : nil
                    let prepared = try await OathSwapRouteChoice.preflight(original, intent: intent, catalog: catalog, pinnedTool: pinned,
                                                                           measuringMaximum: mode.hasPrefix("wallet-max-")) { candidate in
                        if mode.hasPrefix("wallet-max-") || mode == "wallet-manual-approval" {
                            precondition(candidate.action.fromAmount == intent.amount)
                            if candidate.estimate.toAmount != "105" { throw SendFeeFundingError.insufficientNativeBalance }
                            return candidate
                        }
                        if mode == "wallet-owner" { throw EVMSendError.wrongOwner }
                        if candidate.estimate.toAmount == "120" {
                            switch source.family {
                            case "MVM": throw SuiSendError.simulationFailed
                            case "STL": throw StellarSendError.simulation
                            case "TVM": throw TronSendError.simulation
                            default: break
                            }
                        }
                        if candidate.estimate.toAmount == "120", mode == "wallet-other-chain" { throw EVMSendError.rpc(3) }
                        if candidate.estimate.toAmount == "120" || mode == "wallet-exhausted" ||
                            (mode == "wallet-fee" && candidate.estimate.toAmount == "108") { throw EVMSendFeeFailure.feeLimitExceeded }
                        return candidate
                    }
                    precondition(!["wallet-owner", "wallet-exhausted", "wallet-max-pinned-approval", "wallet-manual-approval", "wallet-max-native"].contains(mode))
                    precondition(prepared.estimate.toAmount == (["wallet-fee", "wallet-pinned", "wallet-max-approval"].contains(mode) ? "105" : "108"))
                    continue
                }
                if mode == "cached" {
                    let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: intent.amount,
                                                accounts: .init(sender: owner, recipient: owner))
                    let route = try await catalog.route(for: review, networks: networks)
                    precondition(route?.steps.count == 1)
                }
                let quote: OathLiFiQuote
                if mode.hasPrefix("wrapper-") {
                    let data = try JSONSerialization.data(withJSONObject: QuoteRecoveryFixture.step(mode))
                    quote = try await catalog.routeStep(data, intent: intent.withMinimum(mode == "wrapper-floor" ? "110" : "90"),
                                                        tool: "wrapper", originalAmount: "130")
                } else if mode == "pinned" || mode == "wrong-tool" {
                    let data = try JSONSerialization.data(withJSONObject: QuoteRecoveryFixture.step(mode))
                    quote = try await catalog.routeStep(data, intent: intent.withMinimum("90"), tool: "bridge-a", originalAmount: "120")
                } else { quote = try await catalog.quoteForPreparation(intent) }
                if mode == "erc20-approval" {
                    let terms = intent.withMinimum(quote.estimate.toAmountMin)
                    try quote.validateRouteApproval(terms)
                    let approval = try OathLiFiEVMTransaction.approvals(quote: quote, intent: terms)
                    precondition(quote.transactionRequest == nil && approval.approve.recipient == QuoteRecoveryFixture.erc20)
                    continue
                }
                _ = try OathLiFiEVMTransaction(quote: quote, intent: intent.withMinimum(quote.estimate.toAmountMin))
                switch mode {
                case "best", "cached", "other-chain": precondition(quote.estimate.toAmount == "108" && quote.tool == "bridge-b")
                case "same-chain", "pinned", "wrapper-refresh": precondition(quote.estimate.toAmount == "105")
                case "next-step": precondition(quote.estimate.toAmount == "109")
                default: fatalError("Accepted invalid recovery: " + mode)
                }
            } catch {
                switch mode {
                case "solana-exhausted", "solana-pinned": precondition(error as? SolanaSendError == .simulationFailed)
                case "solana-owner": precondition(error as? SolanaSendError == .wrongOwner)
                case "solana-floor": precondition(error as? OathSwapRouteIssue == .priceChanged)
                case "solana-provider": precondition(error as? OathSwapFailure == .changed)
                case "all-revert", "approved-floor", "wrapper-floor": precondition(error as? OathSwapRouteIssue == .priceChanged)
                case "stellar-unfunded": precondition(error as? OathSwapRouteIssue == .stellarSenderUnfunded)
                case "bad-approval": precondition(error as? OathSwapRouteIssue == .simulationFailed)
                case "server-error": precondition((error as? URLError)?.code == .badServerResponse)
                case "rate-limit": precondition(error as? OathSwapRouteIssue == .rateLimited)
                case "wrong-router", "wrong-recipient", "wrong-amount", "wrong-tool", "wrapper-wrong-tool": precondition(error as? OathSwapFailure == .changed)
                case "cancelled": precondition((error as? URLError)?.code == .cancelled || error is CancellationError)
                case "wallet-exhausted", "wallet-outage": precondition(error as? EVMSendFeeFailure == .feeLimitExceeded)
                case "wallet-owner": precondition(error as? EVMSendError == .wrongOwner)
                case "wallet-max-pinned-approval", "wallet-manual-approval", "wallet-max-native":
                    precondition(error as? SendFeeFundingError == .insufficientNativeBalance)
                default:
                    FileHandle.standardError.write(Data(("Quote recovery scenario failed: " + mode + "\n").utf8))
                    throw error
                }
            }
        }
        print("Passed", modes.count, "quote recovery checks for payout ranking, wallet preflight, scoped alternatives, cache reuse, token approvals, rejected terms, quota and cancellation.")
    }

    private static func checkFirstQuote() async throws {
        let worker = OathSwapRouteWorker(), id = UUID(), now = Date()
        let bytes = try JSONSerialization.data(withJSONObject: QuoteRecoveryFixture.step("best", built: true))
        let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: bytes)
        func take(_ route: UUID, _ terms: Data = Data([1])) async -> OathLiFiQuote? {
            await worker.takeFirstQuote(routeID: route.uuidString, terms: terms, now: now)
        }
        await worker.rememberFirstQuote(quote, routeID: id, terms: Data([1]), created: now)
        let other = await take(UUID()), first = await take(id), replay = await take(id)
        precondition(other == nil && first?.tool == quote.tool && replay == nil)
        await worker.rememberFirstQuote(quote, routeID: id, terms: Data([1]), created: now)
        let changed = await take(id, Data([2]))
        await worker.rememberFirstQuote(quote, routeID: id, terms: Data([1]), created: now.addingTimeInterval(-30))
        let stale = await take(id)
        precondition(changed == nil && stale == nil)
        print("Passed reviewed first quote reuse, identity, terms, expiry and replay checks.")
    }

    private static func checkRemainingSourceFees() async throws {
        let coin = OathLiFiToken(chainId: 56, address: zero, symbol: "BNB", name: "BNB", decimals: 18, logoURI: nil, verificationStatus: nil)
        let network = OathSwapNetwork(id: 56, chain: .bnb, family: "EVM", nativeToken: coin)
        let native = QuoteRecoveryFixture.token(56, zero)
        func step(sender: String) throws -> OathLiFiRoutes.Step {
            var payload = QuoteRecoveryFixture.step("erc20-approval")
            var action = payload["action"] as! [String: Any]
            action["fromAddress"] = sender
            payload["action"] = action
            var estimate = payload["estimate"] as! [String: Any]
            estimate["feeCosts"] = [["included": false, "amount": "12", "token": native],
                                    ["included": true, "amount": "100", "token": native]]
            payload["estimate"] = estimate
            return try JSONDecoder().decode(OathLiFiRoutes.Step.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let first = try step(sender: owner)
        let remote = OathLiFiRoutes.Step(toolDetails: .init(name: "destination"), action: .init(fromChainId: 10, toChainId: 56))
        let route = OathLiFiRoutes.Route(fromChainId: 56, toChainId: 10,
            fromToken: .init(chainId: 56, address: zero, decimals: 18), toToken: .init(chainId: 10, address: zero, decimals: 18),
            fromAmount: "120", toAmount: "110", toAmountMin: "105", gasCostUSD: nil,
            steps: [first, first, remote, try step(sender: router)])
        let reserved = try await OathSwapRouteWorker.shared.remainingSourceFees(route, network: network, sender: owner) {
            preconditionFailure("Non-Solana routes must not fetch rent")
        }
        precondition(reserved == "4012", "Reserve later same-account gas and on-top native fees exactly once")
    }

    struct LiveCases: Decodable {
        struct Pair: Decodable {
            let from, to: UInt64
            let amount, sender, recipient: String
            let rpc: URL?
            let verifyNativeFunding: Bool?
        }
        let registry: [String: OathImportChain]
        let pairs: [Pair]
    }

    struct LiveLeg {
        let intent: OathLiFiIntent
        let quote: OathLiFiQuote
    }

    private static func verifyNativeFunding(_ leg: LiveLeg, rpc: URL) async throws {
        let source = leg.intent.source
        guard source.isNative,
              let network = EVMSendNetwork.allCases.first(where: { !$0.isTestnet && $0.chainID == source.network.id }) else {
            throw OathSwapFailure.unsupported
        }
        let call = try OathLiFiEVMTransaction(quote: leg.quote, intent: leg.intent).swap
        let client = try EVMSendClient(network: network, endpoints: [rpc])
        let nativeValue = source.token.address.lowercased() == EVMPermissionRemoval.zero
        async let balances = client.swapBalances(sender: call.sender, reference: nativeValue ? "native" : source.token.address,
                                                decimals: nativeValue ? 18 : source.token.decimals, reservations: [])
        let plan = try await client.quote(sender: call.sender, recipient: call.recipient, reference: "native",
                                          decimals: 18, amount: call.value, request: call, walletSwap: true)
        guard call.matches(plan) else { throw OathSwapFailure.changed }
        let balance = try await balances
        let native = try OathSwapBudget.scale(balance.native, from: 18, to: source.network.nativeToken.decimals)
        let asset = nativeValue ? try OathSwapBudget.scale(balance.asset, from: 18, to: source.token.decimals) : balance.asset
        let funds = OathSwapBudget(asset: asset, native: native, usesNativeBalance: true)
        let fee = try OathSwapBudget.scale(String(plan.fee), from: 18, to: source.network.nativeToken.decimals, roundUp: true)
        try funds.checkPayment(leg.intent.amount, fee: fee, extras: leg.quote.extraSourceCosts(source))
        try await client.preflight(plan)
    }

    private static func checkWallet(_ quote: OathLiFiQuote, intent: OathLiFiIntent, catalog: OathLiFiCatalog,
                                    rpc: URL?, pinnedTool: String? = nil) async throws -> OathLiFiQuote {
        guard let rpc else { return quote }
        return try await OathSwapRouteChoice.preflight(quote, intent: intent, catalog: catalog, pinnedTool: pinnedTool) { candidate in
            try await verifyNativeFunding(.init(intent: intent.withMinimum(candidate.estimate.toAmountMin), quote: candidate), rpc: rpc)
            return candidate
        }
    }

    static func routeLegs(_ route: OathLiFiRoutes.Route, catalog: OathLiFiCatalog, networks: [OathSwapNetwork],
                                  order: OathLiFiIntent, rpc: URL?) async throws -> [LiveLeg] {
        struct Pair: Decodable {
            struct Action: Decodable { let fromToken, toToken: OathLiFiToken }
            let action: Action
        }
        func owner(_ network: OathSwapNetwork) -> String? {
            if network.family == order.source.network.family { return order.sender }
            if network.family == order.destination.network.family { return order.recipient }
            return nil
        }
        var legs: [LiveLeg] = []
        for step in route.steps {
            guard let body = step.providerStep else { throw OathSwapFailure.unsupported }
            let original = try JSONDecoder().decode(OathLiFiQuote.self, from: body)
            let action = try JSONDecoder().decode(Pair.self, from: body).action
            guard let from = networks.first(where: { $0.id == action.fromToken.chainId }),
                  let to = networks.first(where: { $0.id == action.toToken.chainId }),
                  let source = await catalog.routeAsset(action.fromToken, on: from),
                  let destination = await catalog.routeAsset(action.toToken, on: to),
                  let sender = owner(from), let recipient = owner(to),
                  from.addressKey(original.action.fromAddress) == from.addressKey(sender),
                  to.addressKey(original.action.toAddress) == to.addressKey(recipient) else { throw OathSwapFailure.changed }
            if let last = legs.last { guard last.intent.destination.walletKey == source.walletKey else { throw OathSwapFailure.changed } }
            let amount = OathSwapBudget.minimum(original.action.fromAmount, legs.last?.quote.estimate.toAmount ?? order.amount)
            let intent = OathLiFiIntent(source: source, destination: destination, sender: sender, recipient: recipient, amount: amount, minimum: "0")
            let initial = try await catalog.routeStep(body, intent: intent, tool: original.tool, originalAmount: original.action.fromAmount, reviewing: true)
            let built = try await checkWallet(initial, intent: intent, catalog: catalog, rpc: legs.isEmpty ? rpc : nil, pinnedTool: original.tool)
            let terms = intent.withMinimum(built.estimate.toAmountMin)
            if built.transactionRequest == nil { try built.validateRouteApproval(terms) }
            else if from.family == "EVM" { _ = try OathLiFiEVMTransaction(quote: built, intent: terms) }
            else { try built.validate(terms) }
            legs.append(.init(intent: terms, quote: built))
        }
        guard legs.first?.intent.source.walletKey == order.source.walletKey, legs.first?.intent.amount == order.amount,
              legs.last?.intent.destination.walletKey == order.destination.walletKey else { throw OathSwapFailure.changed }
        return legs
    }

    static func live(file: String, origin: URL) async throws {
        let batch = try JSONDecoder().decode(LiveCases.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        let evm = Dictionary(uniqueKeysWithValues: batch.registry.compactMap { key, chain in UInt64(key).map { ($0, chain) } })
        let catalog = OathLiFiCatalog(session: URLSession(configuration: .ephemeral), origin: origin, evm: evm, canonical: { value, _ in value })
        let networks = try await catalog.networks()
        for pair in batch.pairs {
            guard let from = networks.first(where: { $0.id == pair.from }), let to = networks.first(where: { $0.id == pair.to }) else {
                print(pair.from, "→", pair.to, "outside current catalog")
                continue
            }
            let source = OathSwapAsset(network: from, token: from.nativeToken, walletReference: "native")
            let destination = OathSwapAsset(network: to, token: to.nativeToken, walletReference: "native")
            let intent = OathLiFiIntent(source: source, destination: destination, sender: pair.sender, recipient: pair.recipient, amount: pair.amount, minimum: "0")
            let review = OathSwapReview(source: source, destination: destination, atomic: pair.amount, accounts: .init(sender: pair.sender, recipient: pair.recipient))
            var result: [String: String] = ["from": from.chain.name, "to": to.chain.name, "input": pair.amount]
            do {
                let walletRPC = pair.verifyNativeFunding == true ? pair.rpc : nil
                guard pair.verifyNativeFunding != true || walletRPC != nil else { throw OathSwapFailure.unsupported }
                guard let route = try await catalog.route(for: review, networks: networks) else { throw OathSwapFailure.noRoute }
                result["indicative"] = route.toAmount
                result["steps"] = String(route.steps.count)
                let sourceLeg: LiveLeg
                if route.steps.count == 1 {
                    let initial = try await catalog.quoteForPreparation(intent)
                    let quote = try await checkWallet(initial, intent: intent, catalog: catalog, rpc: walletRPC)
                    if walletRPC != nil { result["walletRerouted"] = String(initial.routingExclusions != quote.routingExclusions) }
                    let terms = intent.withMinimum(quote.estimate.toAmountMin)
                    if quote.transactionRequest == nil {
                        try quote.validateRouteApproval(terms)
                        _ = try OathLiFiEVMTransaction.approvals(quote: quote, intent: terms)
                        result["preparation"] = "approvalTermsOnly"
                    } else {
                        try quote.validate(terms)
                        if from.family == "EVM" { _ = try OathLiFiEVMTransaction(quote: quote, intent: terms) }
                        if from.family == "SVM" { _ = try OathSolanaSwap.request(quote, sender: intent.sender) }
                        if from.family == "STL", let data = quote.transactionRequest?.data {
                            _ = try WalletConnectStellarRequest(method: "stellar_signAndSubmitXDR", chain: StellarSendNetwork.mainnet.walletConnectChain,
                                                               account: intent.sender, params: JSONEncoder().encode(["xdr": data]))
                        }
                    }
                    result["quote"] = quote.estimate.toAmount
                    result["minimum"] = quote.estimate.toAmountMin
                    result["tool"] = quote.tool
                    sourceLeg = .init(intent: terms, quote: quote)
                } else {
                    let options = await catalog.alternatives(for: review, after: route)
                    let legs = try await OathSwapRouteChoice.prepare([route] + options) { candidate in
                        let built = try await routeLegs(candidate, catalog: catalog, networks: networks, order: intent, rpc: walletRPC)
                        guard let last = built.last else { throw OathSwapFailure.changed }
                        return (built, last.quote.estimate.toAmount)
                    }
                    guard let first = legs.first, let last = legs.last else { throw OathSwapFailure.changed }
                    result["quote"] = last.quote.estimate.toAmount
                    result["minimum"] = last.quote.estimate.toAmountMin
                    result["tool"] = legs.map { $0.quote.tool }.joined(separator: ",")
                    result["steps"] = String(legs.count)
                    sourceLeg = first
                }
                if let rpc = pair.rpc, let tx = sourceLeg.quote.transactionRequest {
                    var request = URLRequest(url: rpc, timeoutInterval: 15)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let call = ["from": tx.from, "to": tx.to, "value": tx.value, "data": tx.data].compactMapValues { $0 }
                    request.httpBody = try JSONSerialization.data(withJSONObject: ["id": 1, "jsonrpc": "2.0", "method": "eth_estimateGas", "params": [call]])
                    let (data, _) = try await URLSession.shared.data(for: request)
                    let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if let amount = envelope?["result"] as? String { result["gas"] = try AnkrQuantity.decimal(amount) }
                    else { result["gasError"] = String((envelope?["error"] as? [String: Any])?["code"] as? Int ?? 0) }
                }
                if walletRPC != nil { result["nativeFundingPreflight"] = "passed" }
            } catch {
                result["outcome"] = (error as? OathSwapRouteIssue).map { String(describing: $0) } ??
                    (error as? OathSwapFailure).map { String(describing: $0) } ??
                    (error as? EVMSendFeeFailure).map { String(describing: $0) } ??
                    (error as? EVMSendError).map { String(describing: $0) } ?? "\((error as NSError).domain) \((error as NSError).code)"
            }
            let line = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            FileHandle.standardOutput.write(line + Data([10]))
        }
    }
}

private final class QuoteRecoveryFixture: URLProtocol {
    typealias Suite = CheckSwapQuoteRecovery
    static let erc20 = "0x" + String(repeating: "4", count: 40)
    static func pair(_ mode: String) -> (UInt64, UInt64) {
        if mode.hasPrefix("solana-") { return (1_151_111_081_099_710, 999) }
        if mode == "wallet-sui" { return (9_270_000_000_000_000, 999) }
        if mode == "wallet-stellar" { return (1_201_081_091_099_710, 999) }
        if mode == "wallet-tron" { return (728_126_428, 999) }
        if mode.hasPrefix("wrapper-") { return (1, 1) }
        return switch mode { case "stellar-unfunded": (1_201_081_091_099_710, 999); case "other-chain", "wallet-other-chain", "erc20-approval", "bad-approval": (56, 10); case "same-chain": (1, 1); default: (137, 999) }
    }
    static func token(_ id: UInt64, _ address: String) -> [String: Any] {
        ["chainId": id, "address": address, "name": "Asset", "symbol": "TEST", "decimals": 18]
    }
    static func step(_ mode: String, tool: String = "bridge-a", amount: String = "120", minimum: String = "115", built: Bool = false) -> [String: Any] {
        let (from, to) = pair(mode)
        let provider = mode.hasPrefix("wrapper-") ? (mode == "wrapper-wrong-tool" && built ? "unreviewed" : "wrapper") :
            (from == to ? (built ? "exchange-b" : "exchange-a") : tool)
        let action: [String: Any] = ["fromChainId": from, "toChainId": to, "fromAmount": mode == "wrong-amount" && built ? "119" : "120",
                                    "fromToken": token(from, mode.hasSuffix("approval") ? erc20 : Suite.zero), "toToken": token(to, from == to ? Suite.router : Suite.zero),
                                    "fromAddress": Suite.owner, "toAddress": mode == "wrong-recipient" && built ? Suite.router : Suite.owner]
        var included = [["type": "protocol", "tool": "feeCollection"], ["type": "swap", "tool": "exchange-a"]]
        if from != to { included.append(["type": "cross", "tool": tool]) }
        if mode.hasPrefix("wrapper-") { included = [["type": "protocol", "tool": "wrapper"]] }
        var result: [String: Any] = ["type": "lifi", "tool": provider, "action": action, "includedSteps": included,
                                    "estimate": ["fromAmount": "120", "toAmount": amount, "toAmountMin": minimum]]
        result["toolDetails"] = ["name": provider]
        if mode.hasSuffix("approval") {
            var estimate = result["estimate"] as! [String: Any]
            estimate["approvalAddress"] = mode == "bad-approval" ? Suite.owner : Suite.router
            estimate["gasCosts"] = [["type": "SEND", "amount": "1000", "limit": "30000", "token": token(from, Suite.zero)]]
            result["estimate"] = estimate
        }
        if built {
            result["transactionRequest"] = ["from": Suite.owner, "to": mode == "wrong-router" ? Suite.owner : Suite.router,
                                            "chainId": from, "value": mode.hasSuffix("approval") ? "0x0" : "0x78", "data": "0x12345678"]
        }
        return result
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private func bodyJSON() -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 2048)
            while true {
                let count = stream.read(&bytes, maxLength: bytes.count)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
    override func startLoading() {
        let url = request.url!, mode = url.host!.components(separatedBy: ".")[0]
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let message = "Step simulation failed: InsufficientReturnAmount()"
        var status = 200
        var result: [String: Any]
        switch url.path {
        case "/v1/chains":
            var chains = Suite.registry.keys.map { ["id": $0, "chainType": "EVM", "mainnet": true,
                                                           "nativeToken": Self.token($0, Suite.zero), "diamondAddress": Suite.router] as [String: Any] }
            if mode.hasPrefix("solana-") { chains.append(["id": Self.pair(mode).0, "chainType": "SVM", "mainnet": true,
                                                         "nativeToken": Self.token(Self.pair(mode).0, Suite.zero)]) }
            if let family = ["wallet-sui": "MVM", "wallet-stellar": "STL", "wallet-tron": "TVM"][mode] {
                chains.append(["id": Self.pair(mode).0, "chainType": family, "mainnet": true,
                               "nativeToken": Self.token(Self.pair(mode).0, Suite.zero)])
            }
            if mode == "stellar-unfunded" { chains.append(["id": Self.pair(mode).0, "chainType": "STL", "mainnet": true,
                                                          "nativeToken": Self.token(Self.pair(mode).0, Suite.zero)]) }
            result = ["chains": chains]
        case "/v1/advanced/routes":
            if mode == "max-route-http" { status = 503; result = [:]; break }
            if mode == "max-route-outage" {
                result = ["routes": [], "unavailableRoutes": ["failed": [["subpaths": ["hop": [["code": "RPC_ERROR"]]]]]]]
                break
            }
            precondition(!["pinned", "wrong-tool", "rate-limit", "server-error", "stellar-unfunded", "cancelled"].contains(mode))
            if mode == "cached" {
                let body = bodyJSON()
                precondition((body["options"] as? [String: Any])?["allowSwitchChain"] as? Bool == true,
                             "Fetched a second route instead of using the current account-bound estimate")
                let complete: [String: Any] = ["fromChainId": 137, "toChainId": 999, "fromToken": Self.token(137, Suite.zero),
                    "toToken": Self.token(999, Suite.zero), "toAmount": "120", "toAmountMin": "115", "fromAmount": "120", "steps": [Self.step(mode)]]
                result = ["routes": [complete]]
                break
            }
            var routes = [["steps": [Self.step(mode)]]]
            if mode == "next-step" { routes.append(["steps": [Self.step(mode, tool: "bridge-c", amount: "109", minimum: "103")]]) }
            result = ["routes": routes]
        case "/v1/advanced/stepTransaction":
            let step = bodyJSON()
            if step["tool"] as? String == "bridge-c" { result = Self.step(mode, tool: "bridge-c", amount: "109", minimum: "103", built: true) }
            else { status = 422; result = ["code": 1004, "message": message] }
        case "/v1/quote":
            let pair = Self.pair(mode), pinned = mode == "pinned" || mode == "wrong-tool"
            precondition(query["fromAmount"] == "120" && query["fromChain"] == String(pair.0) && query["toChain"] == String(pair.1))
            precondition(query["fromAddress"] == Suite.owner && query["toAddress"] == Suite.owner && query["fromToken"] == (mode.hasSuffix("approval") ? Self.erc20 : Suite.zero))
            precondition(query["toToken"] == (pair.0 == pair.1 ? Suite.router : Suite.zero))
            precondition(query["order"] == "CHEAPEST" && query["slippage"] == (pinned || mode.hasPrefix("wrapper-") ? "0.001" : "0.005"))
            if mode.hasPrefix("solana-") {
                precondition(mode != "solana-owner" && query["svmMaxSupportedTransactionVersion"] == "0")
                if query["allowBridges"] == nil {
                    precondition(["solana-alternate", "solana-exhausted"].contains(mode))
                    let bridge = query["denyBridges"] == "bridge-a"
                    precondition(bridge || query["denyExchanges"] == "exchange-a")
                    result = Self.step(mode, tool: bridge ? "bridge-b" : "bridge-a", amount: bridge ? "118" : "117",
                                       minimum: "115", built: true)
                    break
                }
                precondition(query["allowBridges"] == "bridge-a")
                result = Self.step(mode, tool: mode == "solana-provider" ? "bridge-b" : "bridge-a",
                                   amount: "119", minimum: mode == "solana-floor" ? "109" : "115", built: true)
                break
            }
            precondition(query["allowBridges"] == (pinned || mode == "wallet-pinned" ? "bridge-a" : nil))
            if mode.hasPrefix("wrapper-") {
                precondition(query["allowExchanges"] == nil && query["denyExchanges"] == nil,
                             "Protocol wrapper was sent as an exchange filter")
                result = Self.step(mode, amount: "105", minimum: "99", built: true)
            } else if mode.hasPrefix("max-route-") {
                result = Self.step(mode, built: true)
            } else if mode == "wallet-outage" {
                status = 503
                result = [:]
            } else if mode.hasPrefix("wallet-") {
                precondition(mode != "wallet-owner")
                let bridge = query["denyBridges"] != nil
                if bridge {
                    precondition(mode != "wallet-pinned" && query["denyBridges"] == "bridge-a")
                    precondition(query["denyExchanges"] == (mode == "wallet-combined" ? "previous-exchange" : nil))
                } else { precondition(query["denyExchanges"] == (mode == "wallet-combined" ? "exchange-a,previous-exchange" : "exchange-a")) }
                result = Self.step(mode, tool: bridge ? "bridge-b" : "bridge-a", amount: bridge ? "108" : "105", minimum: bridge ? "104" : "99", built: true)
            } else if mode.hasSuffix("approval") { status = 422; result = ["code": 1001, "message": "Step simulation failed: TransferFromFailed()"] }
            else if mode == "stellar-unfunded" { status = 422; result = ["code": 1004, "message": "Stellar sender account is not funded"] }
            else if mode == "server-error" { status = 503; result = [:] }
            else if mode == "rate-limit" { status = 429; result = ["code": 1005] }
            else if mode == "cancelled" { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)); return }
            else if let id = query["denyExchanges"] {
                precondition(id == "exchange-a" && query["denyBridges"] == nil)
                result = Self.step(mode, tool: mode == "wrong-tool" ? "unreviewed" : "bridge-a", amount: "105", minimum: "99", built: true)
            } else if let id = query["denyBridges"] {
                precondition(!pinned && id == "bridge-a")
                result = Self.step(mode, tool: "bridge-b", amount: "108", minimum: "104", built: true)
            } else {
                status = 422
                // A provider's optional structured errors must not mask the top-level failure.
                result = ["code": "1001", "message": "None of the available routes could successfully generate a tx. " + message, "errors": []]
            }
            if mode == "all-revert" { status = 422; result = ["message": message, "code": 1004] }
        default: fatalError("Unexpected quote recovery endpoint")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
            headerFields: status == 429 ? ["Retry-After": "120"] : nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: result))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension CheckSwapQuoteRecovery {
    @MainActor static func checkRateLimits() async throws {
        let url = URL(string: "https://quota.example")!
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        for (headers, expected): ([String: String], Double) in [
            (["Retry-After": "2"], 2), (["Retry-After": "0"], 1), (["ratelimit-reset": "120"], 120),
            (["Retry-After": "invalid", "ratelimit-reset": "120"], 120), (["Retry-After": "NaN"], 60),
            (["Retry-After": "Sun, 09 Sep 2001 01:48:40 GMT"], 120), ([:], 60)
        ] {
            let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers)!
            precondition(OathLiFiCatalog.quotaRetryDelay(response, now: date) == expected)
        }
        for mode in ["shared", "short", "long", "persistent", "cancel", "alternative"] {
            let state = QuotaFixture.state
            state.reset()
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [QuotaFixture.self]
            let catalog = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://" + mode + ".example")!,
                evm: registry, now: { state.now() }, canonical: { value, _ in value })
            let networks = try await catalog.networks()
            let source = networks.first { $0.id == 137 }!, destination = networks.first { $0.id == 999 }!
            let intent = OathLiFiIntent(source: .init(network: source, token: source.nativeToken, walletReference: "native"),
                destination: .init(network: destination, token: destination.nativeToken, walletReference: "native"),
                sender: owner, recipient: owner, amount: "120", minimum: "0")
            let review = OathSwapReview(source: intent.source, destination: intent.destination, atomic: "120",
                accounts: .init(sender: owner, recipient: owner))
            let model = OathSwapQuoteModel()
            await model.load(review, networks: networks, catalog: catalog, immediate: true)
            precondition(model.displayRoute(for: review) != nil && !model.allowsAuthorization(of: review, funded: false))
            model.reset(keepingDisplay: true)
            await model.load(review, networks: networks, catalog: catalog, immediate: true)
            precondition(state.count("advanced/routes") == 1, "Immediate Max/review display must not force another route request")
            if mode == "cancel" {
                let pending = Task { try await catalog.quoteForPreparation(intent, firstAvailable: true) }
                for _ in 0..<200 where state.count("quote") == 0 { try await Task.sleep(for: .milliseconds(5)) }
                precondition(state.count("quote") == 1)
                pending.cancel()
                do { _ = try await pending.value; fatalError("Cancelled quota wait returned a quote") }
                catch { precondition(error is CancellationError || (error as? URLError)?.code == .cancelled) }
                precondition(state.count("quote") == 1)
                continue
            }
            if mode == "long" || mode == "persistent" {
                do { _ = try await catalog.quoteForPreparation(intent, firstAvailable: true); fatalError("Missing transaction became usable") }
                catch { precondition(error as? OathSwapRouteIssue == .rateLimited) }
                precondition(state.count("quote") == (mode == "long" ? 1 : 2), "Automatic retries must be bounded")
                if mode == "long" {
                    do { _ = try await catalog.status(hash: "test", source: 137); fatalError("Shared cooldown was ignored") }
                    catch { precondition(error as? OathSwapRouteIssue == .rateLimited) }
                    precondition(state.count("status") == 0)
                }
                precondition(model.displayRoute(for: review) != nil && !model.allowsAuthorization(of: review, funded: false))
                continue
            }
            let quotes = try await withThrowingTaskGroup(of: OathLiFiQuote.self) { group in
                for _ in 0..<6 { group.addTask { try await catalog.quoteForPreparation(intent, firstAvailable: true) } }
                var result: [OathLiFiQuote] = []
                for try await quote in group { result.append(quote) }
                return result
            }
            precondition(quotes.count == 6 && quotes.allSatisfy { $0.estimate.toAmount == "120" })
            let expectedRequests = mode == "short" ? 2 : 1
            precondition(state.count("quote") == expectedRequests, "Identical bridge preparation requests were duplicated")
            if mode == "short" {
                let dates = state.times("quote")
                precondition(dates[1].timeIntervalSince(dates[0]) >= 0.95, "Retried before provider deadline")
            }
            _ = try await catalog.quoteForPreparation(intent, firstAvailable: true)
            precondition(state.count("quote") == expectedRequests, "Fresh executable quote was fetched again")
            if mode == "shared" {
                do { _ = try await catalog.status(hash: "fixture", source: 137); fatalError("Expected background quota response") }
                catch { precondition(error as? OathSwapRouteIssue == .rateLimited) }
                _ = try await catalog.quoteForPreparation(intent, firstAvailable: true)
                precondition(state.count("quote") == expectedRequests, "Background status quota blocked the cached executable")
                precondition(model.allowsAuthorization(of: review, funded: true), "Background status quota blocked a funded review")
                // Minimum payout is checked separately for every observer, even
                // when requests share a source/account/amount cache key.
                do { _ = try await catalog.quoteForPreparation(intent.withMinimum("121"), firstAvailable: true); fatalError("Ignored payout floor") }
                catch { precondition(error as? OathSwapRouteIssue == .priceChanged) }
                state.advance(121)
                _ = try await catalog.quoteForPreparation(intent, firstAvailable: true)
                precondition(state.count("quote") == 2, "Expired preparation was reused")
                let changed = OathLiFiIntent(source: intent.source, destination: intent.destination,
                    sender: owner, recipient: router, amount: "121", minimum: "0")
                let fresh = try await catalog.quoteForPreparation(changed, firstAvailable: true)
                precondition(state.count("quote") == 3 && fresh.action.toAddress == router && fresh.action.fromAmount == "121")
                await model.load(review, networks: networks, catalog: catalog, immediate: true, forceRefresh: true)
                precondition(state.count("advanced/routes") == 2, "Explicit refresh must still obtain new route terms")
            }
            precondition(model.displayRoute(for: review) != nil)
        }
        print("Passed quota regressions: six bridge checks share one request; fresh reuse, expiry/identity/floor checks, retry timing, bounded retries, cancellation and valid alternative preservation.")
    }
}

private final class QuotaFixture: URLProtocol {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [String: [Date]] = [:]
        private var offset: Double = 0
        func reset() { lock.lock(); defer { lock.unlock() }; requests = [:]; offset = 0 }
        func hit(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; requests[path, default: []].append(.now); return requests[path]!.count }
        func times(_ path: String) -> [Date] { lock.lock(); defer { lock.unlock() }; return requests[path] ?? [] }
        func count(_ path: String) -> Int { times(path).count }
        func advance(_ seconds: Double) { lock.lock(); defer { lock.unlock() }; offset += seconds }
        func now() -> Date { lock.lock(); defer { lock.unlock() }; return Date().addingTimeInterval(offset) }
    }
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, path = String(url.path.dropFirst(4)), mode = url.host!.components(separatedBy: ".")[0]
        let count = Self.state.hit(path)
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let chain: (UInt64) -> [String: Any] = { id in ["id": id, "chainType": "EVM", "mainnet": true,
            "nativeToken": QuoteRecoveryFixture.token(id, CheckSwapQuoteRecovery.zero), "diamondAddress": CheckSwapQuoteRecovery.router] }
        var status = 200, headers: [String: String] = [:]
        var result: [String: Any]
        switch path {
        case "chains": result = ["chains": [chain(137), chain(999)]]
        case "status":
            status = 429; headers["Retry-After"] = "120"; result = ["code": 1005]
        case "advanced/routes":
            let a = QuoteRecoveryFixture.step("best")
            let steps = mode == "alternative" ? [a, QuoteRecoveryFixture.step("best", tool: "bridge-b", amount: "119", minimum: "110")] : [a]
            result = ["routes": steps.map { step in ["fromChainId": 137, "toChainId": 999, "fromAmount": "120",
                "fromToken": QuoteRecoveryFixture.token(137, CheckSwapQuoteRecovery.zero),
                "toToken": QuoteRecoveryFixture.token(999, CheckSwapQuoteRecovery.zero), "fromAddress": CheckSwapQuoteRecovery.owner,
                "toAddress": CheckSwapQuoteRecovery.owner, "toAmount": "120", "toAmountMin": "115", "steps": [step]] }]
        case "quote", "advanced/stepTransaction":
            if (mode == "alternative" && path == "advanced/stepTransaction" && count == 2) || mode == "long" || mode == "persistent" || mode == "cancel" || (mode == "short" && count == 1) {
                status = 429; headers["Retry-After"] = ["long", "alternative"].contains(mode) ? "120" : "1"
                result = ["code": 1005]
            } else if mode == "alternative" && path == "quote" {
                status = 422; result = ["code": 1004, "message": "Step simulation failed: InsufficientReturnAmount()"]
            } else {
                result = QuoteRecoveryFixture.step("best", built: true)
                var action = result["action"] as! [String: Any]
                action["fromAmount"] = query["fromAmount"] ?? "120"
                action["toAddress"] = query["toAddress"] ?? CheckSwapQuoteRecovery.owner
                result["action"] = action
                var estimate = result["estimate"] as! [String: Any]
                estimate["fromAmount"] = query["fromAmount"] ?? "120"
                result["estimate"] = estimate
                var tx = result["transactionRequest"] as! [String: Any]
                tx["value"] = "0x" + String(UInt64(query["fromAmount"] ?? "120")!, radix: 16)
                result["transactionRequest"] = tx
            }
        default: fatalError("Unexpected quota fixture endpoint")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: result))
        client?.urlProtocolDidFinishLoading(self)
    }
}
