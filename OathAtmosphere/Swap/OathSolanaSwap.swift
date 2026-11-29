import Foundation
import OathAnkr

enum OathSolanaSwap {
    static func request(_ quote: OathLiFiQuote, sender: String) throws -> WalletConnectSolanaRequest {
        guard let transaction = quote.transactionRequest else { throw OathSwapFailure.unsupported }
        return try WalletConnectSolanaRequest(method: "solana_signAndSendTransaction",
            chain: SolanaSendNetwork.mainnet.walletConnectChain, account: sender,
            params: JSONEncoder().encode(["pubkey": sender, "transaction": transaction.data]))
    }

    static func review(_ request: WalletConnectSolanaRequest, intent: OathLiFiIntent, quote: OathLiFiQuote,
                       client: SolanaSendClient, maximum: Bool = false, retainedForRoute: UInt64 = 0) async throws -> WalletConnectSolanaReview {
        guard request.transactions.count == 1 else { throw OathSwapFailure.unsupported }
        let input = intent.source.isNative ? intent.amount : "0"
        guard let nativeInput = UInt64(input) else { throw OathSwapFailure.changed }
        let extra = try additionalSOL(intent: intent, quote: quote)
        let spend = SolanaSwapSpend(nativeInput: nativeInput, additionalSOL: extra, maximum: maximum, retainedForRoute: retainedForRoute)
        let reviews = try await client.walletConnectReview(request, measureAccountRent: true, swapSpend: spend)
        guard let review = reviews.first else { throw OathSwapFailure.unsupported }
        try validate(review, intent: intent, quote: quote)
        return review
    }

    /// Only Max may lower the input. Each candidate gets its own quote and the same unsigned
    /// preflight as confirmation. A price change or an unrelated program failure never authorizes a reduction.
    static func maximum(_ selection: OathLiFiIntent, catalog: OathLiFiCatalog, client: SolanaSendClient,
                        isolation: isolated (any Actor)? = #isolation,
                        firstStep: ((OathLiFiIntent) async throws -> (OathLiFiIntent, OathLiFiQuote, String))? = nil) async throws -> (amount: UInt64, quote: OathLiFiQuote, received: ContinuousClock.Instant) {
        guard selection.source.network.family == "SVM", selection.source.isNative,
              var candidate = UInt64(selection.amount), candidate > 0 else { throw OathSwapFailure.changed }
        var retriesRemaining = 4
        while true {
            try Task.checkCancellation()
            let intent = OathLiFiIntent(source: selection.source, destination: selection.destination,
                sender: selection.sender, recipient: selection.recipient, amount: String(candidate), minimum: "0")
            let bound: OathLiFiIntent, quote: OathLiFiQuote, reserve: String
            if let firstStep { (bound, quote, reserve) = try await firstStep(intent) }
            else { bound = intent; reserve = "0"; quote = try await catalog.quoteForPreparation(intent) }
            guard let retained = UInt64(reserve) else { throw OathSwapFailure.changed }
            let received = ContinuousClock.now
            let transaction = try request(quote, sender: intent.sender)
            do {
                _ = try await review(transaction, intent: bound, quote: quote, client: client, maximum: true, retainedForRoute: retained)
                return (candidate, quote, received)
            } catch let funding as SolanaSwapFundingShortfall {
                guard retriesRemaining > 0, funding.suggestedInput > 0, funding.suggestedInput < candidate else { throw funding }
                candidate = funding.suggestedInput
                retriesRemaining -= 1
            }
        }
    }

    private static func additionalSOL(intent: OathLiFiIntent, quote: OathLiFiQuote) throws -> UInt64 {
        guard let total = UInt64(try quote.extraSourceCosts(intent.source).native) else { throw OathSwapFailure.changed }
        return total
    }

    private static func validate(_ review: WalletConnectSolanaReview, intent: OathLiFiIntent, quote: OathLiFiQuote) throws {
        guard !review.incomplete else { throw OathSwapFailure.unsupported }
        let overhead = try EVMSendAmount.add(String(review.fee), String(review.newTokenAccountRent))
        let costs = try EVMSendAmount.add(overhead, String(additionalSOL(intent: intent, quote: quote)))
        let nativeLimit = try EVMSendAmount.add(intent.source.isNative ? intent.amount : "0", costs)
        let tokenLimit = try EVMSendAmount.add(intent.amount, quote.extraSourceCosts(intent.source).asset)
        for debit in review.changes where !debit.increase {
            if debit.reference == "native" {
                guard !EVMSendAmount.less(nativeLimit, String(debit.amount)) else { throw OathSwapFailure.changed }
            } else {
                guard !intent.source.isNative, debit.reference == intent.source.token.address,
                      !EVMSendAmount.less(String(debit.amount), intent.amount), !EVMSendAmount.less(tokenLimit, String(debit.amount))
                else { throw OathSwapFailure.changed }
            }
        }
        if !intent.source.isNative {
            guard review.changes.contains(where: { !$0.increase && $0.reference == intent.source.token.address })
            else { throw OathSwapFailure.changed }
        }
        if intent.source.network.id == intent.destination.network.id, intent.sender == intent.recipient {
            let reference = intent.destination.isNative ? "native" : intent.destination.token.address
            let change = review.changes.first { $0.reference == reference }
            let before = String(change?.before ?? 0), after = String(change?.after ?? 0)
            let credit = try EVMSendAmount.add(after, intent.destination.isNative ? overhead : "0")
            let required = try EVMSendAmount.add(before, quote.estimate.toAmountMin)
            guard !EVMSendAmount.less(credit, required) else { throw OathSwapFailure.changed }
        }
    }
}
