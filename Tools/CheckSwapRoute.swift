import CryptoKit
import Foundation
import OathAnkr

/// Exercises the production route state machine without creating a wallet or broadcasting a transaction.
@main struct CheckSwapRoute {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { fatalError(message) }
    }

    static func rejects(_ action: () throws -> Void) {
        do { try action(); fatalError("Review bounds were not enforced") } catch { }
    }

    static func asset(_ network: UInt64, _ chain: OathImportChain, _ reference: String, _ symbol: String) -> OathSwapAsset {
        let native = OathLiFiToken(chainId: network, address: "native", symbol: "Gas", name: "Gas", decimals: 18,
                                   logoURI: nil, verificationStatus: nil)
        return .init(network: .init(id: network, chain: chain, family: "EVM", nativeToken: native, diamondAddress: "router"),
                     token: .init(chainId: network, address: reference, symbol: symbol, name: symbol, decimals: 18,
                                  logoURI: nil, verificationStatus: nil), walletReference: reference)
    }

    static func leg(_ from: OathSwapAsset, _ to: OathSwapAsset, _ input: String, _ output: String,
                    _ floor: String, extraAsset: String = "0") -> OathSwapRouteTerms.Leg {
        .init(id: UUID(), source: from, destination: to, senderID: from.network.chain.id, recipientID: to.network.chain.id,
              sender: "holder", recipient: "holder", tool: "exchange", amount: input, expected: output, minimum: floor,
              maxGas: "100", extraNative: "4", extraAsset: extraAsset, providerStep: nil)
    }

    static func action(_ index: Int, leg: OathSwapRouteTerms.Leg, stage: String = "swap", state: String,
                       credit: String? = nil, asset: String? = nil, receiver: String? = nil) -> OathSwapRouteTerms.Action {
        .init(id: "\(index)-\(stage)", index: index, stage: stage, outcome: state, recipientID: receiver ?? leg.recipientID,
              network: leg.destination.network.chain.id, reference: asset ?? leg.destination.walletReference,
              decimals: leg.destination.token.decimals, received: credit)
    }

    /// Accepts a public input account and the exact historic pair, never a private signing key.
    /// A first round builds the review terms. The second round applies those terms without any signature.
    static func live(routeURL: URL, origin: URL) async throws {
        let template = try JSONDecoder().decode(OathLiFiRoutes.Route.self, from: Data(contentsOf: routeURL))
        guard let sender = template.fromAddress, let recipient = template.toAddress else { throw OathSwapFailure.changed }
        let catalog = OathLiFiCatalog(session: .init(configuration: .ephemeral), origin: origin, evm: [16661: .zerog, 1329: .sei, 56: .bnb],
                                    canonical: { address, network in network.isEVM ? address.lowercased() : nil })
        let networks = try await catalog.networks()
        struct Pair: Decodable {
            struct Action: Decodable { let fromToken, toToken: OathLiFiToken }
            let action: Action
        }
        func assets(_ step: OathLiFiRoutes.Step) async throws -> (OathLiFiQuote, OathSwapAsset, OathSwapAsset, Data) {
            guard let data = step.providerStep else { throw OathSwapFailure.unsupported }
            let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: data)
            let pair = try JSONDecoder().decode(Pair.self, from: data).action
            guard let from = networks.first(where: { $0.id == pair.fromToken.chainId }),
                  let to = networks.first(where: { $0.id == pair.toToken.chainId }),
                  let source = await catalog.routeAsset(pair.fromToken, on: from),
                  let destination = await catalog.routeAsset(pair.toToken, on: to) else { throw OathSwapFailure.changed }
            return (quote, source, destination, data)
        }
        guard let first = template.steps.first, let last = template.steps.last else { throw OathSwapFailure.noRoute }
        let start = try await assets(first), end = try await assets(last)
        let review = OathSwapReview(source: start.1, destination: end.2, atomic: template.fromAmount, accounts: .init(sender: sender, recipient: recipient))
        guard let route = try await catalog.route(for: review, networks: networks, refresh: true), route.canPrepare else { throw OathSwapFailure.noRoute }
        let alternatives = await catalog.alternatives(for: review, after: route)
        typealias Built = (OathLiFiIntent, String, Data)
        let selected: [Built] = try await OathSwapRouteChoice.prepare([route] + alternatives) { path in
            var built: [Built] = []
            var expected = "0"
            for step in path.steps {
                let (raw, source, destination, data) = try await assets(step)
                let intent = OathLiFiIntent(source: source, destination: destination, sender: raw.action.fromAddress, recipient: raw.action.toAddress,
                                           amount: raw.action.fromAmount, minimum: raw.estimate.toAmountMin)
                print("Building", raw.tool, source.symbol, "→", destination.symbol)
                let quote = try await catalog.routeStep(data, intent: intent, tool: raw.tool, originalAmount: intent.amount, reviewing: true)
                let approved = intent.withMinimum(quote.estimate.toAmountMin)
                _ = try OathLiFiEVMTransaction(quote: quote, intent: approved)
                built.append((approved, quote.tool, data))
                expected = quote.estimate.toAmount
            }
            return (built, expected)
        }
        print("Live route passed native validation for all", selected.count, "unsigned transactions:", selected.map { $0.1 }.joined(separator: ", "))
        for (approved, tool, data) in selected {
            do {
                let fresh = try await catalog.routeStep(data, intent: approved, tool: tool, originalAmount: approved.amount)
                _ = try OathLiFiEVMTransaction(quote: fresh, intent: approved)
                print(tool, "second build accepted under approved minimum")
            } catch OathSwapFailure.changed { print(tool, "second build correctly paused for changed terms") }
              catch OathSwapRouteIssue.priceChanged { print(tool, "second build correctly paused for changed terms") }
        }
    }

    static func checkReceiptAndAuthentication() throws {
        try require(OathSwapSettlementIdentity.hash("AbCdEf", network: "solana", evm: false) == "AbCdEf", "Solana signature case was changed")
        try require(OathSwapSettlementIdentity.hash("AbCdEf", network: "sui", evm: false) == "AbCdEf", "Sui digest case was changed")
        try require(OathSwapSettlementIdentity.hash("0xAABB", network: "tron", evm: false) == "aabb", "TRON hash normalization")
        func pending(_ substatus: String = "WAIT_DESTINATION_TRANSACTION") throws -> OathLiFiTransferStatus {
            let raw: [String: Any] = ["status": "PENDING", "substatus": substatus,
                "sending": ["txHash": "0xaabb", "chainId": 56],
                "receiving": ["txHash": "dest", "chainId": 728126428, "amount": "33639177",
                    "token": ["chainId": 728126428, "address": "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb", "symbol": "TRX", "name": "TRON", "decimals": 6]]]
            return try JSONDecoder().decode(OathLiFiTransferStatus.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let reported = try pending()
        try require(reported.canVerifyDestination(hash: "0xAABB", source: 56, destination: 728126428, caseInsensitive: true), "provider lag hid a final destination receipt")
        try require(!reported.canVerifyDestination(hash: "other", source: 56, destination: 728126428, caseInsensitive: true), "unrelated source transaction accepted")
        try require(!reported.canVerifyDestination(hash: "0xaabb", source: 56, destination: 1, caseInsensitive: true), "wrong destination chain accepted")
        try require(!pending("REFUND_IN_PROGRESS").canVerifyDestination(hash: "0xaabb", source: 56, destination: 728126428, caseInsensitive: true), "refund mistaken for delivery")
        try require(OathSwapAuthentication(passcode: false, biometrics: false, availableSymbol: "faceid") == .none, "unprotected wallet")
        try require(OathSwapAuthentication(passcode: true, biometrics: false, availableSymbol: "faceid") == .passcode, "disabled biometry")
        try require(OathSwapAuthentication(passcode: true, biometrics: true, availableSymbol: nil) == .passcode, "unavailable biometry")
        for symbol in ["faceid", "touchid"] {
            let method = OathSwapAuthentication(passcode: true, biometrics: true, availableSymbol: symbol)
            try require(method == .biometric(symbol) && method.symbol == symbol, "biometric action")
        }
        let cases: [(String, String, String, Bool, OathSwapReceiptStatus)] = [
            ("swap", "pending", "signed", true, .submitting), ("swap", "pending", "submitted", true, .submitted),
            ("swap", "pending", "accepted", false, .submitted), ("swap", "pending", "confirmed", true, .delivery),
            ("swap", "pending", "confirmed", false, .pending), ("swap", "pending", "reorged", true, .pending),
            ("resetAllowance", "pending", "signed", true, .resettingAllowance),
            ("resetAllowance", "complete", "confirmed", false, .preparingApproval),
            ("approve", "pending", "signed", true, .preparingApproval),
            ("approve", "pending", "submitted", true, .approvalPending), ("approve", "complete", "confirmed", true, .approvalConfirmed),
            ("swap", "complete", "confirmed", true, .delivered), ("swap", "complete", "confirmed", false, .confirmed),
            ("swap", "failed", "confirmed", true, .failed), ("swap", "pending", "replaced", true, .failed),
            ("swap", "partial", "confirmed", true, .partial), ("swap", "refunded", "confirmed", true, .refunded)
        ]
        for (stage, outcome, chain, bridge, expected) in cases {
            try require(OathSwapReceiptStatus.transaction(stage: stage, outcome: outcome, chain: chain, bridge: bridge) == expected,
                        "wrong receipt status for " + stage + "/" + outcome + "/" + chain)
        }
        try require(OathSwapReceiptStatus.transaction(stage: "swap", outcome: "pending", chain: "confirmed",
                                                      bridge: true, refundPending: true) == .refunding, "pending refund")
        try require(OathSwapReceiptStatus.route(state: "active", reason: nil, latest: nil, bridge: true) == .preparing, "unsigned route")
        try require(OathSwapReceiptStatus.route(state: "active", reason: nil, latest: .delivered, bridge: true) == .preparing, "intermediate delivery")
        try require(OathSwapReceiptStatus.route(state: "active", reason: nil, latest: .confirmed, bridge: true) == .pending, "source confirmation before final credit")
        try require(OathSwapReceiptStatus.route(state: "active", reason: nil, latest: .approvalConfirmed, bridge: false) == .approvalConfirmed, "confirmed approval")
        try require(OathSwapReceiptStatus.route(state: "active", reason: nil, latest: .confirmed, bridge: true, finalPaid: true) == .delivered, "verified final credit before route bookkeeping")
        try require(OathSwapReceiptStatus.route(state: "active", reason: "gas", latest: .approvalConfirmed, bridge: false) == .feeRequired, "waiting for gas")
        try require(OathSwapReceiptStatus.route(state: "completed", reason: nil, latest: .delivered, bridge: true, finalPaid: true) == .delivered, "settled bridge")
        try require(OathSwapReceiptStatus.route(state: "paused", reason: "gas", latest: .delivered, bridge: true, finalPaid: true) == .delivered, "verified final credit after route pause")
        try require(OathSwapReceiptStatus.route(state: "paused", reason: nil, latest: .delivered, bridge: true) == .paused, "intermediate credit cannot complete paused route")
        try require(!OathSwapReceiptStatus.failed.showsEstimate && !OathSwapReceiptStatus.paused.showsEstimate, "ETA on stopped transaction")
        for raw in ["27", "1.5", #""90""#, "0", "-1", #""unknown""#, "{}"] {
            let duration = try JSONDecoder().decode(OathLiFiDuration.self, from: Data(raw.utf8))
            try require(duration.seconds == ["27": 27, "1.5": 1.5, #""90""#: 90][raw], "invalid duration decoding")
        }
        let base = ["fromAmount": "100", "toAmount": "99", "toAmountMin": "98"]
        func estimate(_ extra: [String: Any]) throws -> OathLiFiQuote.Estimate {
            let fields = (base as [String: Any]).merging(extra) { _, value in value }
            return try JSONDecoder().decode(OathLiFiQuote.Estimate.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let quoted = try estimate(["executionDuration": 24, "fromAmountUSD": "5.125"])
        try require(quoted.executionDuration?.seconds == 24 && quoted.fromAmountUSD?.value == Decimal(5125) / 1000, "read ETA and payment value from quote")
        for missing in [[:], ["executionDuration": NSNull(), "fromAmountUSD": NSNull()],
                        ["executionDuration": "unknown", "fromAmountUSD": "5.12 invalid"]] as [[String: Any]] {
            let quote = try estimate(missing)
            try require(quote.executionDuration?.seconds == nil && quote.fromAmountUSD?.value == nil && quote.toAmount == "99", "missing display metadata must preserve executable amounts")
        }
    }

    static func main() async throws {
        #if THORCHAIN_SIGNING_TESTS
        if CommandLine.arguments.dropFirst().first == "--thorchain-signing" {
            try await CheckThorchainSigning.run()
            return
        }
        #endif
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--write-wallet-networks" {
            try await CheckSwapChainMatrix.writeWalletNetworks(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 3, ["--chain-matrix", "--review-latency"].contains(CommandLine.arguments[1]) {
            try await CheckSwapChainMatrix.live(output: CommandLine.arguments[2], measureLatency: CommandLine.arguments[1] == "--review-latency")
            return
        }
        if CommandLine.arguments.dropFirst().first == "--thorchain-live" {
            try await CheckThorchainLive.run(filter: Set(CommandLine.arguments.dropFirst(2)))
            return
        }
        try await CheckThorchainSwap.run()
        if let directory = ProcessInfo.processInfo.environment["OATH_UNISWAP_FIXTURES"] {
            try await CheckUniswap.run(directory: URL(fileURLWithPath: directory))
        }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--live-quotes", let origin = URL(string: CommandLine.arguments[3]) {
            try await CheckSwapQuoteRecovery.live(file: CommandLine.arguments[2], origin: origin)
            return
        }
        try await CheckSwapChainMatrix.checkPrivateKeyNetworks()
        try await CheckSwapConsent.check()
        try await CheckSwapQuoteRecovery.run()
        try await CheckSwapChainMatrix.host()
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--live-route", let origin = URL(string: CommandLine.arguments[3]) {
            do {
                try await live(routeURL: URL(fileURLWithPath: CommandLine.arguments[2]), origin: origin)
            } catch {
                print("Unsigned route check ended:", (error as? OathSwapFailure).map { String(describing: $0) }
                      ?? (error as? OathSwapRouteIssue).map { String(describing: $0) } ?? "\((error as NSError).domain) \((error as NSError).code)")
                exit(1)
            }
            return
        }
        try checkReceiptAndAuthentication()
        let first = asset(16661, .zerog, "native", "0G"), middle = asset(56, .bnb, "w0g", "W0G")
        let stable = asset(56, .bnb, "usdt", "USDT"), final = asset(1, .ethereum, "usdc", "USDC")
        let legs = [leg(first, middle, "1000", "990", "970"), leg(middle, stable, "990", "980", "945"),
                    leg(stable, final, "980", "975", "940")]
        let now = Date(), master = SymmetricKey(size: .bits256)
        let route = OathSwapRouteTerms(id: UUID(), walletID: "owned", created: now, expiry: now.addingTimeInterval(3600), legs: legs)
        try route.check(now: now)
        var timedLegs = legs
        func estimate() -> TimeInterval? {
            OathSwapRouteTerms(id: route.id, walletID: route.walletID, created: route.created, expiry: route.expiry, legs: timedLegs).estimatedSeconds
        }
        timedLegs[0].estimatedSeconds = 30
        try require(estimate() == nil, "invented ETA for missing legs")
        timedLegs[1].estimatedSeconds = 60
        timedLegs[2].estimatedSeconds = 12
        try require(estimate() == 102, "serial bridge time")
        let worker = OathSwapRouteWorker.shared
        let data = try await worker.encode(route), key = OathSwapRouteSeal.key(walletID: route.walletID, master: master)
        let decoded = try await worker.decodeTerms(data)
        try require(decoded.next([], now: now) == .sign(index: 0, amount: "1000"), "background decoding lost route terms")
        try require(data == route.encoded(), "background encoding changed the sealed authorization")
        // Older single-address routes keep their original encoded authorization.
        try require(decoded.legs.allSatisfy { $0.quoteSender == nil }, "invented a source pool for an older route")
        try require(decoded.legs[0].intent(amount: "1000").sender == legs[0].sender, "legacy sender changed")
        var bitcoinLeg = legs[0]
        bitcoinLeg.quoteSender = "receiving;change"
        let pinnedPool = try JSONDecoder().decode(OathSwapRouteTerms.Leg.self, from: JSONEncoder().encode(bitcoinLeg))
        try require(pinnedPool.intent(amount: "1000").sender == "receiving;change", "route recovery lost the reviewed Bitcoin source pool")
        try require(pinnedPool.sender == legs[0].sender && pinnedPool.senderID == legs[0].senderID, "source pool replaced the owning account")
        var prompts = 0
        func confirmOnce() -> Data { prompts += 1; return OathSwapRouteSeal.create(data, key: key) }
        let seal = confirmOnce()
        func resume(_ rows: [OathSwapRouteTerms.Action], at time: Date = now) throws -> OathSwapRouteTerms.Next {
            precondition(OathSwapRouteSeal.verifies(seal, data: data, key: key))
            return try JSONDecoder().decode(OathSwapRouteTerms.self, from: data).next(rows, now: time)
        }

        let approval = action(1, leg: legs[1], stage: "approve", state: "pending")
        let approved = action(1, leg: legs[1], stage: "approve", state: "complete")
        let firstPending = action(0, leg: legs[0], state: "pending")
        let landed = action(0, leg: legs[0], state: "complete", credit: "975")
        let second = action(1, leg: legs[1], state: "complete", credit: "1005")
        let last = action(2, leg: legs[2], state: "complete", credit: "944")
        try require(resume([]) == .sign(index: 0, amount: "1000"), "wrong first transaction")
        try require(resume([firstPending]) == .settle(firstPending.id), "signed bridge repeated")
        try require(resume([landed]) == .sign(index: 1, amount: "975"), "used an estimate instead of actual credit")
        let reset = action(1, leg: legs[1], stage: "resetAllowance", state: "pending")
        let cleared = action(1, leg: legs[1], stage: "resetAllowance", state: "complete")
        try require(resume([landed, reset]) == .settle(reset.id), "reset must confirm before approval")
        try require(resume([landed, cleared, approval]) == .settle(approval.id), "pending approval cannot be skipped")
        try require(resume([landed, cleared, approved]) == .sign(index: 1, amount: "975"), "reset and approval must continue without a new prompt")
        try require(resume([landed, action(1, leg: legs[1], stage: "approve", state: "failed")]) == .finish("failed"), "failed approval must stop the swap")
        try require(resume([landed, approval]) == .settle(approval.id), "approval repeated")
        try require(resume([landed, approved]) == .sign(index: 1, amount: "975"), "stalled after approval")
        try require(resume([landed, approved, second]) == .sign(index: 2, amount: "980"), "used excess credit")
        try require(resume([landed, approved, second, last], at: now.addingTimeInterval(3601)) == .finish("completed"), "lost final receipt")
        try require(prompts == 1, "prompted again after restart")
        for result in ["partial", "refunded", "failed"] {
            try require(resume([action(0, leg: legs[0], state: result)]) == .finish(result), "terminal state spent again")
        }
        rejects { _ = try resume([action(0, leg: legs[0], state: "complete", credit: "969")]) }
        rejects { _ = try resume([action(0, leg: legs[0], state: "complete", credit: "990", asset: "native")]) }
        rejects { _ = try resume([action(0, leg: legs[0], state: "complete", credit: "990", receiver: "other")]) }
        rejects { _ = try resume([landed], at: now.addingTimeInterval(3601)) }
        try legs[1].checkGas(spent: "24", remaining: "76")
        rejects { try legs[1].checkGas(spent: "24", remaining: "77") }
        let tokenHop = leg(middle, stable, "990", "980", "945", extraAsset: "7")
        try require(tokenHop.input(afterCredit: "990") == "983", "Later token fees must come out of route proceeds")
        rejects { _ = try tokenHop.input(afterCredit: "7") }
        let nativeHop = leg(first, middle, "1000", "990", "970")
        try require(nativeHop.fundedInput("975", balance: .init(asset: "1000", native: "1000", usesNativeBalance: true), spentGas: "0") == "896", "intermediate gas reserve")
        try require(nativeHop.fundedInput("975", balance: .init(asset: "2000", native: "2000", usesNativeBalance: true), spentGas: "0") == "975", "spent more than the verified credit")
        var altered = data; altered[altered.startIndex] ^= 1
        try require(!OathSwapRouteSeal.verifies(seal, data: altered, key: key), "altered route accepted")
        try require(!OathSwapRouteSeal.verifies(seal, data: data, key: OathSwapRouteSeal.key(walletID: "other", master: master)), "cross-wallet grant")
        let reordered = OathSwapRouteTerms(id: UUID(), walletID: "owned", created: now, expiry: now.addingTimeInterval(60), legs: [legs[1], legs[0]])
        rejects { try reordered.check(now: now) }

        func path(_ payout: String) -> OathLiFiRoutes.Route {
            let token = OathLiFiRoutes.Token(chainId: 56, address: "token", decimals: 18)
            return .init(fromChainId: 56, toChainId: 56, fromToken: token, toToken: token, fromAmount: "1000",
                         toAmount: payout, toAmountMin: "900", gasCostUSD: nil, steps: [])
        }
        let candidates = [path("990"), path("980"), path("910")]
        var tried: [String] = []
        let chosen: String = try await OathSwapRouteChoice.prepare(candidates) { item in
            tried.append(item.toAmount)
            if item.toAmount == "990" { throw OathSwapRouteIssue.priceChanged }
            return (item.toAmount, "977")
        }
        try require(chosen == "980" && tried == ["990", "980"], "unbuildable price hid the next available provider")
        let repriced: String = try await OathSwapRouteChoice.prepare(candidates) { item in
            (item.toAmount, item.toAmount == "990" ? "950" : item.toAmount)
        }
        try require(repriced == "980", "picked the best advertised estimate over the better prepared payout")
        let fundable: String = try await OathSwapRouteChoice.prepare(candidates) { item in
            if item.toAmount == "990" { throw OathRouteFeeShortage(network: middle.network) }
            return (item.toAmount, item.toAmount)
        }
        try require(fundable == "980", "a route requiring extra BNB hid a route that could pay its fees")

        let source = legs[1].source, destination = legs[1].destination
        func raw(_ asset: OathSwapAsset) -> [String: Any] { ["chainId": asset.network.id, "address": asset.token.address, "decimals": asset.token.decimals] }
        func quote(tool: String = "exchange", floor: String = "945", recipient: String = "holder", router: String = "router",
                   extra: String = "4") throws -> OathLiFiQuote {
            let action: [String: Any] = ["fromChainId": 56, "toChainId": 56, "fromAddress": "holder", "toAddress": recipient,
                                          "fromAmount": "975", "fromToken": raw(source), "toToken": raw(destination)]
            let fee: [String: Any] = ["amount": extra, "included": false, "token": ["chainId": 56, "address": "native", "decimals": 18]]
            let envelope: [String: Any] = ["tool": tool, "action": action, "estimate": ["fromAmount": "975", "toAmount": "980", "toAmountMin": floor, "feeCosts": [fee]] as [String: Any],
                                           "transactionRequest": ["chainId": 56, "from": "holder", "to": router, "data": "0xabcdef"] as [String: Any]]
            return try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: envelope))
        }
        try await worker.validate(legs[1], quote: quote(), spending: "975")
        for invalid in [try quote(floor: "944"), try quote(tool: "other"), try quote(recipient: "other"),
                        try quote(router: "other"), try quote(extra: "5")] {
            do { try await worker.validate(legs[1], quote: invalid, spending: "975"); fatalError("Background validation accepted changed terms") }
            catch { }
        }
        rejects { try legs[1].validate(quote(floor: "944"), spending: "975") }
        rejects { try legs[1].validate(quote(tool: "other"), spending: "975") }
        rejects { try legs[1].validate(quote(recipient: "other"), spending: "975") }
        rejects { try legs[1].validate(quote(router: "other"), spending: "975") }
        rejects { try legs[1].validate(quote(extra: "5"), spending: "975") }
        print("Controlled 3-leg route passed with one confirmation, a destination approval, persisted recovery, verified credits, scoped gas and payout limits, and terminal outcomes.")
    }
}
