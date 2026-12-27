import Foundation
import OathAnkr

// Public account fixtures replace the vault and signed payloads in this host target.
// Consent arithmetic, route decoding and all comparisons come from the app sources.
struct OathSwapCheckout: Sendable {
    struct Account: Equatable, Sendable {
        let address: String
        var id: String { address }
        let walletID = "fixture"
    }
    let id = UUID(), selection = "fixture"
    let source, destination: OathSwapAsset
    let sender, recipient: Account
    var atomic: String
    var quoteSender: String { sender.address }
    var intent: OathLiFiIntent {
        .init(source: source, destination: destination, sender: quoteSender, recipient: recipient.address, amount: atomic, minimum: "0")
    }
    init(_ review: OathSwapReview) {
        source = review.source; destination = review.destination; atomic = review.atomic
        sender = .init(address: review.accounts!.sender); recipient = .init(address: review.accounts!.recipient)
    }
    func withAmount(_ value: String) -> Self { var copy = self; copy.atomic = value; return copy }
    func matchesTerms(of other: Self) -> Bool {
        source.walletKey == other.source.walletKey && destination.walletKey == other.destination.walletKey &&
        sender == other.sender && recipient == other.recipient && atomic == other.atomic
    }
}
enum OathSwapSigner {
    struct Prepared: Sendable {
        enum Stage { case swap, approve }
        let quote: OathLiFiQuote, fundingFee: String
        var stage = Stage.swap
        let created = Date()
    }
}
struct OathSwapPreparation: Sendable {
    let checkout: OathSwapCheckout
    let plan: OathSwapSigner.Prepared
    func matches(_ order: OathSwapCheckout, maximumAge: Duration) -> Bool { order.matchesTerms(of: checkout) }
}
struct OathSwapRoutePreparation: Sendable {
    let terms: OathSwapRouteTerms, encodedTerms: Data, first: OathSwapSigner.Prepared, order: OathSwapCheckout
}

enum CheckSwapConsent {
    static func check() async throws {
        let native = CheckSwapRoute.asset(1, .ethereum, "native", "ETH")
        let token = CheckSwapRoute.asset(1, .ethereum, "usd-token", "USD")
        let owner = CheckSwapQuoteRecovery.owner
        let review = OathSwapReview(source: native, destination: token, atomic: "1000", accounts: .init(sender: owner, recipient: owner))
        let order = OathSwapCheckout(review)
        func quote(_ amount: String = "1000", floor: String = "90", spender: String? = nil, reverse: Bool = false) -> OathLiFiQuote {
            let a = OathLiFiRoutes.Token(chainId: 1, address: "native", decimals: 18)
            let b = OathLiFiRoutes.Token(chainId: 1, address: "usd-token", decimals: 18)
            return .init(tool: "bridge", action: .init(fromChainId: 1, toChainId: 1, fromToken: reverse ? b : a, toToken: reverse ? a : b,
                fromAddress: owner, toAddress: owner, fromAmount: amount),
                estimate: .init(fromAmount: amount, toAmount: "100", toAmountMin: floor, approvalAddress: spender, feeCosts: nil,
                    gasCosts: [.init(type: "SEND", amount: "5", limit: nil, token: a)]), transactionRequest: nil, executionType: nil)
        }
        let route = quote().previewRoute()
        func consent(_ maximum: String? = nil) -> OathSwapConsent {
            OathSwapConsent(order: order, route: route, networks: [native.network], maximumDebit: maximum,
                            expiry: .now.advanced(by: .seconds(30)))!
        }
        func plan(_ amount: String, fee: String = "5", floor: String = "90", spender: String? = nil) -> OathReviewedSwap {
            .direct(.init(checkout: order.withAmount(amount), plan: .init(quote: quote(amount, floor: floor, spender: spender), fundingFee: fee)))
        }
        precondition(consent().canAuthorizePreview)
        let tokenOrder = OathSwapCheckout(OathSwapReview(source: token, destination: native, atomic: "1000",
            accounts: .init(sender: owner, recipient: owner)))
        let approval = OathSwapConsent(order: tokenOrder, route: quote(spender: "router", reverse: true).previewRoute(),
            networks: [native.network], maximumDebit: nil, expiry: .now.advanced(by: .seconds(30)))
        precondition(approval?.canAuthorizePreview == false, "Approval requires an executable plan and visible spender")
        let worker = OathSwapRouteWorker()
        let ids = (0..<8).map { _ in UUID() }
        let now = Date.now
        await withTaskGroup(of: Void.self) { group in
            for (index, id) in ids.enumerated() {
                let first = quote(String(index + 1))
                group.addTask {
                    await worker.rememberFirstQuote(first, routeID: id, terms: Data([UInt8(index)]), created: now)
                }
            }
        }
        for (index, id) in ids.enumerated().reversed() {
            let terms = Data([UInt8(index)])
            let value = await worker.takeFirstQuote(routeID: id.uuidString, terms: terms, now: now)
            precondition(value?.action.fromAmount == String(index + 1), "Concurrent route lost its own quote")
            let second = await worker.takeFirstQuote(routeID: id.uuidString, terms: terms, now: now)
            precondition(second == nil)
        }
        for (terms, age) in [(Data([1]), 0.0), (Data([0]), 30.0)] {
            await worker.rememberFirstQuote(quote(), routeID: order.id, terms: Data([0]), created: now)
            let value = await worker.takeFirstQuote(routeID: order.id.uuidString, terms: terms, now: now.addingTimeInterval(age))
            precondition(value == nil, "Changed or expired quote reused")
        }
        try consent().validate(plan("1000"))
        try consent("1000").validate(plan("995"))
        CheckSwapRoute.rejects { try consent().validate(plan("995")) }
        CheckSwapRoute.rejects { try consent("1000").validate(plan("996")) }
        CheckSwapRoute.rejects { try consent().validate(plan("1000", fee: "21")) }
        CheckSwapRoute.rejects { try consent().validate(plan("1000", floor: "89")) }
        CheckSwapRoute.rejects { try consent().validate(plan("1000", spender: "new-spender")) }
        // A sealed route can contain an approval before its swap. The same consent
        // must constrain the unsigned first action and the gas budget it seals.
        func routed(_ amount: String, legCap: String, firstFee: String, encodeDifferentTerms: Bool = false) throws -> OathReviewedSwap {
            let leg = OathSwapRouteTerms.Leg(id: UUID(), source: native, destination: token, senderID: owner,
                recipientID: owner, sender: owner, recipient: owner, tool: "bridge", amount: amount, expected: "100",
                minimum: "90", maxGas: legCap, extraNative: "0", extraAsset: "0", providerStep: nil, approvalSpender: "")
            let terms = OathSwapRouteTerms(id: UUID(), walletID: order.sender.walletID, created: .now,
                expiry: .now.addingTimeInterval(60), legs: [leg])
            return .route(.init(terms: terms, encodedTerms: encodeDifferentTerms ? Data() : try terms.encoded(),
                first: .init(quote: quote(amount), fundingFee: firstFee, stage: .approve), order: order.withAmount(amount)))
        }
        try consent("1000").validate(routed("990", legCap: "10", firstFee: "5"))
        CheckSwapRoute.rejects { try consent().validate(routed("1000", legCap: "21", firstFee: "5")) }
        CheckSwapRoute.rejects { try consent().validate(routed("1000", legCap: "4", firstFee: "5")) }
        CheckSwapRoute.rejects { try consent("1000").validate(routed("991", legCap: "10", firstFee: "5")) }
        CheckSwapRoute.rejects { try consent().validate(routed("1000", legCap: "10", firstFee: "5", encodeDifferentTerms: true)) }
        let sol = CheckSwapChainMatrix.native(.init(id: 1_151_111_081_099_710, chain: .solana, family: "SVM",
            nativeToken: .init(chainId: 1_151_111_081_099_710, address: "native", symbol: "SOL", name: "Solana",
                               decimals: 9, logoURI: nil, verificationStatus: nil)))
        let sender = CheckSwapChainMatrix.owner("SVM")
        let bridge = OathSwapCheckout(.init(source: sol, destination: native, atomic: "1000000000",
                                             accounts: .init(sender: sender, recipient: owner)))
        func earlyConsent(_ tool: String) -> OathSwapConsent? {
            let from = OathLiFiRoutes.Token(chainId: sol.network.id, address: "native", decimals: 9)
            let q = OathLiFiQuote(tool: tool, action: .init(fromChainId: sol.network.id, toChainId: 1, fromToken: from,
                toToken: .init(chainId: 1, address: "native", decimals: 18), fromAddress: sender, toAddress: owner,
                fromAmount: bridge.atomic), estimate: .init(fromAmount: bridge.atomic, toAmount: "100", toAmountMin: "90",
                approvalAddress: nil, feeCosts: nil, gasCosts: [.init(type: "SEND", amount: "135000", limit: nil, token: from)]),
                transactionRequest: nil, executionType: nil)
            return OathSwapConsent(order: bridge, route: q.previewRoute(), networks: [sol.network, native.network],
                                   maximumDebit: nil, expiry: .now.advanced(by: .seconds(30)))
        }
        precondition(earlyConsent("mayan") == nil, "A gas hint cannot cover unmeasured Swift order rent")
        precondition(earlyConsent("mayanFastMCTP") == nil, "Fast MCTP needs a measured ledger and escrow")
        precondition(earlyConsent("other")?.legs.first?.cap == "540000")
        print("Passed direct and routed consent, Max total debit, payout floors, approval spenders, sealed terms and native fee caps.")
    }
}
