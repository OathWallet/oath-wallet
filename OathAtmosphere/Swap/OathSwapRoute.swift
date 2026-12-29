import CryptoKit
import Foundation
import OathAnkr
import OathDiagnostics

enum OathSwapRouteLimit: Error { case fee }
struct OathRouteFeeShortage: Error { let network: OathSwapNetwork }

/// Provider payloads and calldata can be large. Prepare them away from the UI
/// actor; the caller still checks the live wallet and authorization before use.
actor OathSwapRouteWorker {
    static let shared = OathSwapRouteWorker()
    // The first step already passed preflight. Keep just its unsigned quote for
    // the journal observer, never a signing grant. Later legs must reprice.
    private struct ReviewedQuote {
        let terms: Data
        let quote: OathLiFiQuote
        let created: Date
    }
    private var reviewed: [UUID: ReviewedQuote] = [:]

    func rememberFirstQuote(_ quote: OathLiFiQuote, routeID: UUID, terms: Data, created: Date) {
        // Independent approvals can be authorized before either database observer runs.
        // Eviction only costs a fresh validated quote, never a transfer or a grant.
        let now = Date.now
        reviewed = reviewed.filter { now.timeIntervalSince($0.value.created) < 30 }
        reviewed[routeID] = ReviewedQuote(terms: terms, quote: quote, created: created)
        if reviewed.count > 16, let oldest = reviewed.min(by: { $0.value.created < $1.value.created })?.key {
            reviewed.removeValue(forKey: oldest)
        }
    }

    func takeFirstQuote(routeID: String, terms: Data, now: Date = .now) -> OathLiFiQuote? {
        guard let id = UUID(uuidString: routeID), let entry = reviewed.removeValue(forKey: id),
              entry.terms == terms, (0..<30).contains(now.timeIntervalSince(entry.created)) else { return nil }
        return entry.quote
    }
    private struct Pair: Decodable {
        struct Action: Decodable { let fromToken, toToken: OathLiFiToken }
        let action: Action
    }
    func decodeQuote(_ data: Data) throws -> (OathLiFiToken, OathLiFiToken, OathLiFiQuote) {
        try Task.checkCancellation()
        let pair = try JSONDecoder().decode(Pair.self, from: data).action
        let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: data)
        return (pair.fromToken, pair.toToken, quote)
    }
    /// Gas paid later by the original account also has to survive the first debit.
    /// Charges on other networks are funded independently during route review.
    func remainingSourceFees(_ route: OathLiFiRoutes.Route, network: OathSwapNetwork, sender: String,
                             solana: @Sendable () throws -> SolanaSendClient) async throws -> String {
        var total = "0"
        for step in route.steps.dropFirst() where step.action.fromChainId == network.id {
            guard let body = step.providerStep else { throw OathSwapFailure.changed }
            let (token, _, quote) = try decodeQuote(body)
            guard token.chainId == network.id, quote.action.fromChainId == network.id else { throw OathSwapFailure.changed }
            guard network.addressKey(quote.action.fromAddress) == network.addressKey(sender) else { continue }
            let asset = OathSwapAsset(network: network, token: token, walletReference: network.isNative(token.address) ? "native" : token.address)
            let gas = try await quote.deferredTransactionBudget(on: network, solana: solana)
            total = try EVMSendAmount.add(total, EVMSendAmount.add(gas, quote.extraSourceCosts(asset).native))
        }
        return total
    }

    func decodeTerms(_ data: Data) throws -> OathSwapRouteTerms {
        try Task.checkCancellation()
        return try JSONDecoder().decode(OathSwapRouteTerms.self, from: data)
    }
    func encode(_ terms: OathSwapRouteTerms) throws -> Data {
        try Task.checkCancellation()
        return try terms.encoded()
    }
    func validate(_ leg: OathSwapRouteTerms.Leg, quote: OathLiFiQuote, spending: String,
                  checkTransaction: Bool = false) throws {
        try Task.checkCancellation()
        try leg.validate(quote, spending: spending)
        if checkTransaction, quote.transactionRequest != nil, leg.source.network.family == "EVM" {
            _ = try OathLiFiEVMTransaction(quote: quote, intent: leg.intent(amount: spending))
        }
    }
}

/// Compare only fully prepared paths to the same asset. A provider that cannot build its
/// advertised price must not hide another usable route, or change a route after consent.
enum OathSwapRouteChoice {
    private static func rejectsTransaction(_ error: any Error) -> Bool {
        switch error {
        case EVMSendFeeFailure.feeLimitExceeded, EVMSendFeeFailure.gasLimitTooHigh, EVMSendFeeFailure.gasLimitTooLow,
             EVMSendError.feeTooHigh, EVMSendError.simulationFailed, EVMSendError.rpc(3),
             SolanaSendError.simulationFailed, SolanaSendError.expired, SuiSendError.simulationFailed,
             TronSendError.simulation, StellarSendError.simulation: true
        default: false
        }
    }

    /// Before consent, prefer the highest payout whose actual transaction passes the wallet's checks.
    static func preflight<Value>(_ quote: OathLiFiQuote, intent: OathLiFiIntent, catalog: OathLiFiCatalog,
                                 pinnedTool: String? = nil, measuringMaximum: Bool = false, isolation: isolated (any Actor)? = #isolation,
                                 check: (OathLiFiQuote) async throws -> Value) async throws -> Value {
        func tokenFeeShortage(_ error: any Error) -> Bool {
            guard measuringMaximum, !intent.source.isNative, pinnedTool == nil else { return false }
            if let funding = error as? SolanaSwapFundingShortfall { return funding.reason != .amount }
            return error is SendFeeFundingError || error is EVMSwapFeeShortfall || error as? SuiSendError == .insufficientGas
        }
        do { return try await check(quote) }
        catch {
            try Task.checkCancellation()
            guard rejectsTransaction(error) || tokenFeeShortage(error) else { throw error }
            let context = ["chain": intent.source.network.chain.id, "stage": "quote"]
            OathDiagnostics.record(error, component: "swap", operation: "recover_wallet_preflight", context: context)
            var rejected = quote
            var original = error
            if intent.source.network.family == "SVM", quote.thorchain == nil, !tokenFeeShortage(error) {
                // A cached preview can contain a stale blockhash or an invalid
                // program quote. Rebuild once, before signing, for the same tool.
                let fresh = try await catalog.rebuildSolanaQuote(intent, rejected: quote, pinnedTool: pinnedTool)
                try Task.checkCancellation()
                do { return try await check(fresh) }
                catch {
                    try Task.checkCancellation()
                    // A second rejection of the same program needs a different route.
                    // A measured funding shortfall must flow back to Max unchanged.
                    guard pinnedTool == nil, error as? SolanaSendError == .simulationFailed || tokenFeeShortage(error) else { throw error }
                    OathDiagnostics.record(error, component: "swap", operation: "check_rebuilt_quote", context: context)
                    rejected = fresh
                    original = error
                }
            }
            let alternatives: [OathLiFiQuote]
            do {
                alternatives = try await catalog.walletAlternatives(intent, rejected: rejected, pinnedTool: pinnedTool)
            } catch {
                try Task.checkCancellation()
                switch error {
                case OathSwapFailure.noRoute, OathSwapRouteIssue.noRoute, OathSwapRouteIssue.unavailable,
                     OathSwapRouteIssue.timedOut, OathSwapRouteIssue.rateLimited, OathSwapRouteIssue.offline,
                     URLError.badServerResponse, URLError.timedOut, URLError.notConnectedToInternet:
                    OathDiagnostics.record(error, component: "swap", operation: "quote_alternative", context: context)
                    throw original
                default: throw error
                }
            }
            for candidate in alternatives {
                try Task.checkCancellation()
                do { return try await check(candidate) }
                catch {
                    try Task.checkCancellation()
                    guard rejectsTransaction(error) || tokenFeeShortage(error) else { throw error }
                    OathDiagnostics.record(error, component: "swap", operation: "check_wallet_alternative", context: context)
                }
            }
            throw original
        }
    }

    static func prepare<Value>(_ routes: [OathLiFiRoutes.Route], isolation: isolated (any Actor)? = #isolation,
                               build: (OathLiFiRoutes.Route) async throws -> (Value, String)) async throws -> Value {
        var best: (Value, String)?
        var fundingFailure: Error?
        var failure: Error = OathSwapFailure.noRoute
        for route in routes {
            try Task.checkCancellation()
            if let best, !EVMSendAmount.less(best.1, route.comparablePayout) { break }
            do {
                let candidate = try await build(route)
                if best.map({ EVMSendAmount.less($0.1, candidate.1) }) ?? true { best = candidate }
            } catch {
                try Task.checkCancellation()
                OathDiagnostics.record(error, component: "swap", operation: "prepare_route_alternative", context: ["stage": "quote"])
                if rejectsTransaction(error) {
                    if fundingFailure == nil { fundingFailure = error }
                    continue
                }
                switch error {
                case is OathRouteFeeShortage, is EVMSwapFeeShortfall, is SolanaSwapFundingShortfall,
                     is OathSwapFundingError, SendFeeFundingError.insufficientNativeBalance:
                    if fundingFailure == nil { fundingFailure = error }
                case OathSwapFailure.changed, OathSwapFailure.noRoute, OathSwapFailure.unsupported, OathSwapRouteIssue.priceChanged,
                     OathSwapRouteIssue.priceImpactTooHigh, OathSwapRouteIssue.simulationFailed,
                     OathSwapRouteIssue.noRoute, OathSwapRouteIssue.liquidity: failure = error
                default:
                    if let best { return best.0 }
                    throw error
                }
            }
        }
        guard let best else { throw fundingFailure ?? failure }
        return best.0
    }
}

/// Exact, wallet-owned actions shown together at confirmation. No transaction signature or secret is stored here.
struct OathSwapRouteTerms: Codable, Sendable, Identifiable {
    struct Leg: Codable, Sendable, Identifiable {
        let id: UUID
        let source, destination: OathSwapAsset
        let senderID, recipientID, sender, recipient: String
        let tool, amount, expected, minimum: String
        let maxGas, extraNative, extraAsset: String
        let providerStep: Data?
        var templateAmount: String? = nil
        var estimatedSeconds: TimeInterval? = nil
        var quoteSender: String? = nil
        /// Absent only on mandates saved before spender binding. Empty means no spender.
        var approvalSpender: String? = nil

        func intent(amount: String) -> OathLiFiIntent {
            .init(source: source, destination: destination, sender: quoteSender ?? sender, recipient: recipient, amount: amount, minimum: minimum)
        }

        func validate(_ quote: OathLiFiQuote, spending units: String) throws {
            guard !EVMSendAmount.less(amount, units), quote.tool == tool else { throw OathSwapFailure.changed }
            if let approvalSpender {
                guard source.network.addressKey(quote.estimate.approvalAddress ?? "") == approvalSpender else { throw OathSwapFailure.changed }
            }
            let approved = intent(amount: units)
            if quote.transactionRequest == nil { try quote.validateRouteApproval(approved) }
            else { try quote.validate(approved) }
            let extra = try quote.extraSourceCosts(source)
            guard !EVMSendAmount.less(extraNative, extra.native), !EVMSendAmount.less(extraAsset, extra.asset)
            else { throw OathSwapFailure.changed }
        }

        func checkGas(spent: String, remaining: String) throws {
            guard !EVMSendAmount.less(maxGas, try EVMSendAmount.add(spent, remaining)) else { throw OathSwapRouteLimit.fee }
        }

        /// Subsequent actions can only spend the actual proceeds of the preceding transaction,
        /// up to the amount reviewed. Extra source-token costs also come out of those proceeds.
        func input(afterCredit credit: String?) throws -> String {
            guard let credit else { return amount }
            guard EVMSendAmount.less(extraAsset, credit) else { throw OathSwapFailure.changed }
            let available = try EVMSendAmount.subtract(credit, extraAsset)
            return EVMSendAmount.less(available, amount) ? available : amount
        }

        func fundedInput(_ intended: String, balance: OathSwapBudget, spentGas: String) throws -> String {
            guard source.isNative else { return intended }
            try checkGas(spent: spentGas, remaining: "0")
            let reserve = try EVMSendAmount.subtract(maxGas, spentGas)
            let capacity = try balance.capacity(fee: reserve, nativeExtra: extraNative, assetExtra: extraAsset)
            guard capacity != "0" else { throw SendFeeFundingError.insufficientNativeBalance }
            return OathSwapBudget.minimum(intended, capacity)
        }
    }
    let id: UUID
    let walletID: String
    let created, expiry: Date
    let legs: [Leg]

    var estimatedSeconds: TimeInterval? {
        let durations = legs.compactMap(\.estimatedSeconds)
        guard !durations.isEmpty, durations.count == legs.count else { return nil }
        let total = durations.reduce(0, +)
        return total.isFinite && total > 0 ? total : nil
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    func check(now: Date) throws {
        guard created <= now, now < expiry, expiry.timeIntervalSince(created) <= 3600 else { throw OathSwapFailure.expired }
        guard (1...16).contains(legs.count), Set(legs.map(\.id)).count == legs.count else { throw OathSwapFailure.changed }
        for (previous, next) in zip(legs, legs.dropFirst()) {
            guard previous.destination.walletKey == next.source.walletKey, previous.recipientID == next.senderID,
                  next.source.network.addressKey(previous.recipient) == next.source.network.addressKey(next.sender),
                  !EVMSendAmount.less(previous.expected, next.amount) else { throw OathSwapFailure.changed }
        }
    }
}

extension OathSwapRouteTerms {
    /// Projection of a journal entry for advancing an authorized route. Only committed signatures appear here.
    struct Action: Sendable {
        let id: String
        let index: Int?
        let stage, outcome: String
        let recipientID, network, reference: String?
        let decimals: Int?
        let received: String?
    }

    enum Next: Equatable {
        case settle(String), sign(index: Int, amount: String), finish(String)
    }

    func next(_ actions: [Action], now: Date) throws -> Next {
        var credit: String?
        for (index, leg) in legs.enumerated() {
            let records = actions.filter { $0.index == index }
            if let terminal = records.first(where: { ["failed", "refunded", "partial"].contains($0.outcome) }) {
                return .finish(terminal.outcome)
            }
            if let pending = records.first(where: { $0.outcome == "pending" }) { return .settle(pending.id) }
            if let swap = records.first(where: { $0.stage == "swap" }) {
                guard swap.outcome == "complete", let amount = swap.received, let reference = swap.reference,
                      swap.recipientID == leg.recipientID, swap.network == leg.destination.network.chain.id,
                      leg.destination.network.addressKey(reference) == leg.destination.walletKey.reference,
                      swap.decimals == leg.destination.token.decimals, try EVMSendAmount.checked(amount) == amount,
                      !EVMSendAmount.less(amount, leg.minimum) else { throw OathSwapFailure.changed }
                credit = amount
            } else {
                // Expiration blocks new signatures. An already committed transaction can still settle afterwards.
                try check(now: now)
                return .sign(index: index, amount: try leg.input(afterCredit: credit))
            }
        }
        return .finish("completed")
    }
}

/// Domain separation prevents a saved route authorization being used as another wallet credential.
enum OathSwapRouteSeal {
    static func key(walletID: String, master: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: Data(walletID.utf8),
                              info: Data("Oath native swap consent v1".utf8), outputByteCount: 32)
    }
    static func create(_ data: Data, key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: key))
    }
    static func verifies(_ seal: Data, data: Data, key: SymmetricKey) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(seal, authenticating: data, using: key)
    }
}
