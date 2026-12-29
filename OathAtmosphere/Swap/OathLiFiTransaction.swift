import Foundation
import OathAnkr

/// The immutable terms of the native confirmation. All token quantities are in base units.
struct OathLiFiIntent: Sendable {
    let source, destination: OathSwapAsset
    let sender, recipient, amount, minimum: String

    func withMinimum(_ newMinimum: String) -> Self {
        .init(source: source, destination: destination, sender: sender, recipient: recipient, amount: amount, minimum: newMinimum)
    }

    var query: [URLQueryItem] {
        var items: [URLQueryItem] = [
            .init(name: "fromChain", value: String(source.network.id)),
            .init(name: "toChain", value: String(destination.network.id)),
            .init(name: "fromToken", value: source.token.address),
            .init(name: "toToken", value: destination.token.address),
            .init(name: "fromAmount", value: amount),
            .init(name: "fromAddress", value: sender),
            .init(name: "toAddress", value: recipient),
            .init(name: "integrator", value: OathSwapService.integrator),
            .init(name: "slippage", value: "0.005"),
            .init(name: "order", value: "CHEAPEST"),
        ]
        if source.network.family == "SVM" { items.append(.init(name: "svmMaxSupportedTransactionVersion", value: "0")) }
        return items
    }
}

enum OathSwapFailure: Error { case changed, noRoute, unsupported, expired, failed }

/// A missing or unusable optional time estimate must never invalidate an executable quote.
struct OathLiFiDuration: Decodable, Sendable {
    let seconds: TimeInterval?

    init(seconds: TimeInterval) { self.seconds = seconds }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        let duration = (try? value.decode(Double.self)) ?? (try? value.decode(String.self)).flatMap(Double.init)
        seconds = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}

struct OathLiFiQuote: Decodable, Sendable {
    struct IncludedTools: Decodable, Sendable {
        struct Tool: Decodable, Sendable { let type, tool: String }
        let tools: [Tool]
        init(from decoder: Decoder) {
            var values: [Tool] = []
            if var parts = try? decoder.unkeyedContainer() {
                while !parts.isAtEnd, parts.currentIndex < 32, let part = try? parts.superDecoder() {
                    if let tool = try? Tool(from: part) { values.append(tool) }
                }
            }
            tools = values
        }
    }
    struct Action: Decodable, Sendable {
        let fromChainId, toChainId: UInt64
        let fromToken, toToken: OathLiFiRoutes.Token
        let fromAddress, toAddress, fromAmount: String
    }
    struct Estimate: Decodable, Sendable {
        struct Gas: Decodable, Sendable {
            let type, amount: String
            let limit: String?
            let token: OathLiFiRoutes.Token
        }
        struct Fee: Decodable, Sendable {
            struct Split: Decodable, Sendable {
                struct Recipient: Decodable, Sendable { let type, fee: String }
                let lifiFee, integratorFee: String?
                let recipients: [Recipient]?
            }
            var feeSplit: Split? = nil
            let token: OathLiFiRoutes.Token
            let amount: String
            let included: Bool

            private enum CodingKeys: String, CodingKey { case token, amount, included, feeSplit }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                token = try c.decode(OathLiFiRoutes.Token.self, forKey: .token)
                amount = try c.decode(String.self, forKey: .amount)
                included = try c.decode(Bool.self, forKey: .included)
                // Optional provider metadata only permits a verified Bitcoin relay-dust adjustment.
                feeSplit = try? c.decode(Split.self, forKey: .feeSplit)
            }
        }
        let fromAmount, toAmount, toAmountMin: String
        let approvalAddress: String?
        let feeCosts: [Fee]?
        let gasCosts: [Gas]?
        var executionDuration: OathLiFiDuration? = nil
        var fromAmountUSD: OathLiFiToken.Price? = nil
        var toAmountUSD: OathLiFiToken.Price? = nil
    }
    struct Transaction: Decodable, Sendable {
        let from, to, value: String?
        let chainId: UInt64?
        let data: String
        let gasLimit, gasPrice: String?
    }
    let tool: String
    let action: Action
    let estimate: Estimate
    let transactionRequest: Transaction?
    let executionType: String?
    // Assigned only by Oath's native adapters; a LI.FI JSON field cannot change validation policy.
    var uniswap: OathUniswapQuote? = nil
    var thorchain: OathThorchainSwap? = nil
    var includedSteps: IncludedTools? = nil
    // Only filters from Oath's own request may be carried into a fee-saving retry.
    var routingExclusions: [URLQueryItem] = []
    private enum CodingKeys: String, CodingKey {
        case tool, action, estimate, transactionRequest, executionType, includedSteps
    }

    func validateTerms(_ intent: OathLiFiIntent) throws {
        func sameToken(_ actual: OathLiFiRoutes.Token, _ asset: OathSwapAsset) -> Bool {
            asset.matchesToken(chainID: actual.chainId, address: actual.address, decimals: actual.decimals)
        }
        func positiveUnits(_ value: String) -> Bool {
            value.utf8.count <= 78 && value.utf8.first.map { (49...57).contains($0) } == true &&
                value.utf8.allSatisfy { (48...57).contains($0) }
        }
        let source = intent.source.network, destination = intent.destination.network
        guard (tool == OathThorchainSwap.tool) == (thorchain != nil),
              sameToken(action.fromToken, intent.source), sameToken(action.toToken, intent.destination),
              action.fromChainId == source.id, action.toChainId == destination.id,
              source.addressKey(action.fromAddress) == source.addressKey(intent.sender),
              destination.addressKey(action.toAddress) == destination.addressKey(intent.recipient),
              action.fromAmount == intent.amount, estimate.fromAmount == intent.amount,
              [intent.amount, intent.minimum, estimate.toAmount, estimate.toAmountMin].allSatisfy(positiveUnits),
              OathLiFiToken.usableText(tool), tool.utf8.count <= 100,
              OathSendAmount.units(estimate.toAmount, decimals: intent.destination.token.decimals) != nil,
              OathSendAmount.validate(estimate.toAmountMin, balance: estimate.toAmount) == nil,
              OathSendAmount.validate(intent.minimum, balance: estimate.toAmountMin) == nil
        else { throw OathSwapFailure.changed }
        guard executionType == nil || executionType == "transaction" else { throw OathSwapFailure.unsupported }
    }

    func validate(_ intent: OathLiFiIntent) throws {
        try validateTerms(intent)
        let source = intent.source.network
        guard let tx = transactionRequest, !tx.data.isEmpty, tx.data.utf8.count <= 1_000_000
        else { throw OathSwapFailure.unsupported }
        if let thorchain { try thorchain.validate(self, intent: intent); return }
        if source.family == "EVM" {
            if let uniswap { try uniswap.validate(self, intent: intent); return }
            guard tx.chainId == source.id, tx.from?.lowercased() == intent.sender.lowercased(),
                  let target = tx.to?.lowercased(), let router = source.diamondAddress?.lowercased(),
                  target == router else { throw OathSwapFailure.changed }
        }
    }

    /// Native CELO can also be spent through its ERC-20 contract. LI.FI may decline to
    /// build the swap until that contract has an allowance for the verified chain router.
    func validateCeloApproval(_ intent: OathLiFiIntent) throws {
        let network = intent.source.network
        guard network.id == 42220, network.chain == .celo, intent.source.isNative,
              intent.source.token.address.lowercased() == "0x471ece3750da237f93b8e339c536989b8978a438" else { throw OathSwapFailure.changed }
        try validateRouteApproval(intent)
    }

    /// An unbuilt step can authorize only the locally constructed, exact token allowance.
    func validateRouteApproval(_ intent: OathLiFiIntent) throws {
        try validateTerms(intent)
        let network = intent.source.network
        let token = intent.source.token.address.lowercased()
        let celo = network.id == 42220 && network.chain == .celo && token == "0x471ece3750da237f93b8e339c536989b8978a438"
        guard network.family == "EVM", (!intent.source.isNative || celo), AnkrQuantity.address(token), token != EVMPermissionRemoval.zero,
              let router = network.diamondAddress, let spender = estimate.approvalAddress,
              network.addressKey(spender) == network.addressKey(router), transactionRequest == nil,
              try evmGasLimit(for: "SEND", network: network) != nil else { throw OathSwapFailure.changed }
    }
}

struct OathLiFiTransferStatus: Decodable, Sendable {
    struct Quote: Decodable, Sendable {
        struct Action: Decodable, Sendable { let fromChainId, toChainId: UInt64? }
        let action: Action?
    }
    let quote: Quote?
    struct Leg: Decodable, Sendable {
        let txHash: String?
        let chainId: UInt64?
        let token: OathLiFiToken?
        let amount: String?
    }
    let status: String
    let substatus: String?
    let sending, receiving: Leg?
    let fromAddress, toAddress, tool: String?

    /// Refunds can arrive back on the source chain. The original route then
    /// identifies the operation, while only the executed receiving leg can identify a payout.
    func destinationChain(from source: UInt64, requested: UInt64?) -> UInt64? {
        let quoted = quote?.action?.fromChainId == source ? quote?.action?.toChainId : nil
        if substatus == "REFUNDED" || status == "FAILED" { return requested ?? quoted ?? receiving?.chainId }
        return receiving?.chainId ?? requested ?? quoted
    }

    enum Outcome: String, Codable, Sendable { case pending, complete, partial, refunded, failed }
    /// A destination transaction can finalize before LI.FI changes its aggregate
    /// status. Only its fully identified receiving leg may be checked directly.
    func canVerifyDestination(hash: String, source: UInt64, destination: UInt64, caseInsensitive: Bool) -> Bool {
        guard status == "PENDING", !["REFUND_IN_PROGRESS", "NOT_PROCESSABLE_REFUND_NEEDED", "REFUNDED"].contains(substatus ?? ""),
              let sent = sending?.txHash, sending?.chainId == source,
              receiving?.chainId == destination, receiving?.token?.chainId == destination,
              receiving?.txHash?.isEmpty == false, receiving?.amount != nil else { return false }
        return caseInsensitive ? sent.caseInsensitiveCompare(hash) == .orderedSame : sent == hash
    }
    func outcome(hash: String, source: UInt64, destination: UInt64, caseInsensitive: Bool) throws -> Outcome {
        if status == "NOT_FOUND" || (status == "PENDING" && sending?.txHash == nil) { return .pending }
        guard let reported = sending?.txHash, sending?.chainId == source,
              caseInsensitive ? reported.caseInsensitiveCompare(hash) == .orderedSame : reported == hash
        else { throw OathSwapFailure.changed }
        switch (status, substatus) {
        case ("DONE", "REFUNDED"), ("FAILED", "REFUNDED"):
            guard let chain = receiving?.chainId, chain == source || chain == destination, receiving?.txHash?.isEmpty == false else { return .pending }
            return .refunded
        case ("DONE", "PARTIAL"):
            return receiving?.chainId == destination && receiving?.txHash?.isEmpty == false ? .partial : .pending
        case ("DONE", "COMPLETED"), ("DONE", nil):
            guard receiving?.chainId == destination, receiving?.txHash?.isEmpty == false else { return .pending }
            return .complete
        case ("FAILED", "NOT_PROCESSABLE_REFUND_NEEDED"): return .pending
        case ("FAILED", _): return .failed
        default: return .pending
        }
    }
}

enum OathSwapSettlementIdentity {
    static func hash(_ raw: String, network: String, evm: Bool) -> String {
        if evm { return raw.lowercased() }
        if ["thorchain", "xrpl"].contains(network) { return raw.uppercased() }
        if ["tron", "stellar", "bitcoin", "litecoin", "dogecoin", "bitcoincash"].contains(network) {
            let value = raw.lowercased()
            return value.hasPrefix("0x") ? String(value.dropFirst(2)) : value
        }
        return raw // Solana and Sui use case-sensitive base58 transaction IDs.
    }
}

/// The foreground signer and the recovery worker share ownership through the journal commit and first send.
final class OathSwapBroadcastGate: @unchecked Sendable {
    static let shared = OathSwapBroadcastGate()
    private let lock = NSLock()
    private var active: Set<String> = []

    func claim(_ id: String) -> Bool { lock.withLock { active.insert(id).inserted } }
    func release(_ id: String) { lock.withLock { _ = active.remove(id) } }
}
