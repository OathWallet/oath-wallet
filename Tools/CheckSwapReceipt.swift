import Foundation
import OathDatabase

@main struct ReceiptCheck {
    typealias Receipt = OathSwapReceiptPresentation
    static func check(_ value: @autoclosure () -> Bool, _ reason: String) {
        precondition(value(), reason)
    }
    static func payout(_ network: String = "bnb", _ reference: String = "usdt", amount: String = "4990000", decimals: Int = 6) throws -> NativeSwapPayout {
        try JSONDecoder().decode(NativeSwapPayout.self, from: JSONSerialization.data(withJSONObject: [
            "network": network, "reference": reference, "symbol": "USDT", "amount": amount, "decimals": decimals, "hash": "credit"
        ]))
    }
    static func order(_ id: String, index: Int, state: String, credit: NativeSwapPayout? = nil) throws -> NativeSwapOrder {
        var json: [String: Any] = ["id": id, "walletID": "fixture", "accountID": "sender", "network": "bnb", "tool": "test",
            "stage": "swap", "pay": "BNB", "receive": "USDT", "source": 56, "destination": 1,
            "hash": id, "outcome": state, "chainState": "confirmed", "createdAt": 100, "routeLeg": index]
        if let credit { json["payout"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(credit)) }
        return try JSONDecoder().decode(NativeSwapOrder.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @MainActor static func main() async throws {
        checkFeeTotals()
        try checkReviewFeeTotals()
        try CheckSwapActivity.run()
        try await CheckSwapSettlementLoop.run()
        let source = NativeSwapReceiptAsset(network: "bnb", reference: "native", symbol: "BNB", decimals: 18, unitPrice: 500)
        let destination = NativeSwapReceiptAsset(network: "bnb", reference: "usdt", symbol: "USDT", decimals: 6, unitPrice: 1)
        let details = NativeSwapReceiptDetails(amount: "10000000000000000", decimals: 18, fiat: 5, currency: "ILS", estimatedSeconds: 60,
            sourceAsset: source, destinationAsset: destination, expectedReceive: "5000000", maximumFees: [.init(asset: source, amount: "1000000000000")])
        let now = Date(timeIntervalSince1970: 120)
        func receipt(_ status: OathSwapReceiptStatus, _ credit: NativeSwapPayout? = nil, end: TimeInterval? = nil) -> Receipt {
            .init(status: status, details: details, payout: credit, startedAt: 100, settledAt: end, payWasSent: true)
        }

        for (state, bridge, sent, expected) in [
            (OathSwapReceiptStatus.submitting, false, false, OathStringKey.swapSwapping),
            (.submitting, true, false, .swapBridging), (.submitted, false, false, .swapConfirming),
            (.pending, false, false, .swapConfirming), (.pending, false, true, .assetConfirmed),
            (.resettingAllowance, false, false, .historyApprovalRemoval), (.preparingApproval, false, false, .historyTokenApproval),
            (.approvalPending, false, false, .wcApprovalPending), (.approvalConfirmed, false, false, .wcApprovalConfirmed),
            (.delivery, true, true, .swapBridging), (.delivered, true, true, .swapDelivered),
            (.confirmed, false, true, .swapSwapped)
        ] {
            check(state.headline(bridge: bridge, sourceConfirmed: sent) == expected, "Incorrect transfer stage")
        }
        for state in OathSwapReceiptStatus.allCases {
            if state != .confirmed {
                check(state.headline(bridge: false, sourceConfirmed: true) != .swapSwapped, "No success without final payout")
            }
            let value = receipt(state)
            let action = value.action(hasHistory: true, canReceiveFee: true, canReview: true, canViewFunds: true)
            switch state {
            case .confirmed, .delivered, .refunded: check(action == .close, "Final receipt closes without authorizing another payment")
            case .feeRequired: check(action == .receiveFee, "Missing gas opens Receive")
            case .unavailable, .delayed: check(action == .checkStatus, "Unknown state never starts a second swap")
            case .readyForReview, .quoteChanged, .cancelled, .notSubmitted, .paused, .failed: check(action == .review, "A fresh review is required before a new signature")
            case .partial: check(action == .viewFunds, "Partial delivery opens actual received funds")
            default: check(action == .history, "Background operation stays available in History")
            }
            let fallback = value.action(hasHistory: false, canReceiveFee: false, canReview: false, canViewFunds: false)
            check([.close, .checkStatus].contains(fallback), "No recovery button without a real destination")
        }
        check(receipt(.feeRequired).action(hasHistory: false, canReceiveFee: false, canReview: true, canViewFunds: false) == .review,
              "An unsigned fee failure with no deposit address offers fresh review instead of polling an absent transaction")
        for state in [OathSwapReceiptStatus.submitting, .submitted, .pending, .delivery, .feeRequired, .unavailable, .quoteChanged] {
            check(receipt(state).hero?.atomic == "5000000", "Keep the estimate during a recoverable wait")
            check(receipt(state).hero?.estimated == true, "Pending estimate is not an executed payout")
        }
        for state in [OathSwapReceiptStatus.cancelled, .failed, .paused, .notSubmitted] {
            check(receipt(state).hero?.atomic == nil, "Stopped transfers must not display a projected payout")
        }
        let credit = try payout()
        for state in [OathSwapReceiptStatus.confirmed, .delivered, .partial, .refunded] {
            let value = receipt(state, credit, end: 115)
            check(value.hero?.atomic == "4990000" && value.hero?.exact == "4.99", "Actual payout replaces quote exactly")
            check(value.hero?.fiat == Decimal(string: "4.99"), "Fiat uses actual payout units")
            check(value.hero?.estimated == false, "Actual payout never marked estimated")
            check(value.timing(now: now) == (state == .partial ? .elapsed(15) : .completed(15)), "Persisted observed duration")
            check(value.timing(now: Date(timeIntervalSince1970: 100000)) == value.timing(now: now), "Reopening must not restart elapsed completion time")
        }
        check(receipt(.pending).timing(now: now) == .estimated(40), "Remaining estimate subtracts elapsed time")
        check(receipt(.pending).timing(now: Date(timeIntervalSince1970: 161)) == .delayed, "Expired ETA must not claim completion")
        check(receipt(.pending).timing(now: Date(timeIntervalSince1970: 99)) == .unavailable, "A backwards clock must not restart the estimate")
        check(receipt(.confirmed, credit).timing(now: now) == .none, "Unknown historical completion time stays unknown")
        check(receipt(.refunding).hero?.atomic == nil && receipt(.refunding).timing(now: now) == .unavailable, "No invented refund amount or ETA")
        check(receipt(.refunding).hero == nil, "Refund asset is unknown until the returned credit is verified")
        check(receipt(.unavailable).timing(now: now) == .unavailable, "No countdown when status cannot be refreshed")
        check(receipt(.waiting).timing(now: now) == .unavailable, "No deadline while a route is waiting for a prerequisite")
        check(receipt(.failed).hero?.atomic == nil, "A failed transaction did not receive the quoted payout")
        let alternative = try payout("polygon", "different-contract", amount: "999999999", decimals: 9)
        var reopened = receipt(.confirmed, credit, end: 115)
        reopened.payoutUnitPrice = 2
        check(reopened.hero?.fiat == Decimal(string: "4.99"), "Reopening preserves the reviewed valuation basis")
        check(receipt(.partial, alternative).hero?.asset.network == "polygon", "Actual returned network")
        check(receipt(.partial, alternative).hero?.asset.reference == "different-contract", "Actual returned asset")
        check(receipt(.partial, alternative).hero?.fiat == nil, "Identical symbols never borrow another token price")

        for decimals in [0, 6, 7, 8, 9, 18, 24, 96, 255] {
            let tiny = Receipt.Amount(asset: .init(network: "test", reference: "native", symbol: "COIN", decimals: decimals), atomic: "1", fiat: nil, estimated: false)
            check(tiny.exact == OathSendAmount.units("1", decimals: decimals), "All supported precisions preserve the atomic amount")
            check(tiny.compact != "0", "Nonzero amounts must not display as zero")
        }
        let old = try JSONDecoder().decode(NativeSwapReceiptDetails.self,
            from: Data(#"{"amount":"100","decimals":6,"currency":"EUR","estimatedSeconds":25}"#.utf8))
        check(old.sourceAsset == nil && old.expectedReceive == nil && old.fiat == nil, "Old receipts decode without fabricated data")
        let decoded = try JSONDecoder().decode(NativeSwapReceiptDetails.self, from: JSONEncoder().encode(details))
        check(decoded == details, "Receipt snapshot round trip")
        let first = try order("first", index: 0, state: "complete", credit: credit)
        let second = try order("second", index: 1, state: "pending")
        check(Receipt.availablePayout(in: [first]) == credit, "Paused intermediate credit is available")
        check(Receipt.availablePayout(in: [first, second]) == nil, "Signed next step has committed the intermediate credit")
        let failed = try order("second", index: 1, state: "failed")
        check(Receipt.availablePayout(in: [first, failed]) == credit, "Failed next step retains earlier verified credit")
        check(OathSwapReceiptStatus.route(state: "completed", reason: nil, latest: .confirmed, bridge: true) == .waiting,
              "Route bookkeeping alone is not payout evidence")
        check(OathSwapReceiptStatus.transaction(stage: "swap", outcome: "pending", chain: "confirmed", bridge: false) == .pending,
              "Source confirmation alone is not same-chain payout evidence")
        check(OathSwapReceiptStatus.route(state: "active", reason: "gas", latest: .confirmed, bridge: true) == .feeRequired, "Route gas recovery")
        check(OathSwapReceiptStatus.route(state: "active", reason: "provider", latest: .refunding, bridge: true) == .refunding, "Do not hide a known refund during retry")
        check(OathSwapReceiptStatus.route(state: "refunded", reason: nil, latest: .pending, bridge: true) == .refunding, "Legacy refund requires actual credit evidence")
        check(OathSwapReceiptStatus.route(state: "partial", reason: nil, latest: .pending, bridge: true) == .waiting, "Legacy partial result requires actual credit evidence")
        check(OathSwapReceiptStatus.transaction(stage: "swap", outcome: "pending", chain: "canceled", bridge: true) == .failed, "Canceled transaction cannot remain pending")
        print("Receipt policy passed: all \(OathSwapReceiptStatus.allCases.count) statuses, exact amounts, timing, safe actions, refunds, route credits, and legacy snapshots.")
    }

    static func checkFeeTotals() {
        let bnb = NativeSwapReceiptAsset(network: "bnb", reference: "native", symbol: "BNB", decimals: 18)
        let approval = OathSwapReceiptPaidFee(id: "bnb:approval", asset: bnb, amount: "2300000000000", fiat: Decimal(string: "0.001276"))
        let swap = OathSwapReceiptPaidFee(id: "bnb:swap", asset: bnb, amount: "8190000000000", fiat: Decimal(string: "0.004527"))
        let total = OathSwapReceiptFeeTotal([approval, swap])
        check(total?.components.count == 1 && total?.components.first?.amount == "10490000000000", "Approval and bridge fees become one exact native total")
        check(total?.fiat == Decimal(string: "0.005803"), "Fiat fees add before display rounding")
        check(OathSwapReceiptFeeTotal([approval, swap, approval]) == total, "The same indexed transaction is counted only once")
        let conflicting = OathSwapReceiptPaidFee(id: approval.id, asset: bnb, amount: "1", fiat: nil)
        check(OathSwapReceiptFeeTotal([approval, conflicting]) == nil, "Conflicting copies never produce an invented total")
        let eth = NativeSwapReceiptAsset(network: "base", reference: "native", symbol: "ETH", decimals: 18)
        let base = OathSwapReceiptPaidFee(id: "base:swap", asset: eth, amount: "300000000000", fiat: Decimal(string: "0.0005"))
        let mixed = OathSwapReceiptFeeTotal([approval, swap, base])
        check(mixed?.components.count == 2 && mixed?.components.first?.amount == "10490000000000", "Different networks and fee currencies stay distinct")
        check(mixed?.fiat == Decimal(string: "0.006303"), "Different fee currencies share one complete fiat total")
        let unpriced = OathSwapReceiptPaidFee(id: base.id, asset: eth, amount: base.amount, fiat: nil)
        check(OathSwapReceiptFeeTotal([approval, unpriced])?.fiat == nil, "Missing prices must not understate the total")
        let token = NativeSwapReceiptAsset(network: "base", reference: "other-token", symbol: "ETH", decimals: 18)
        check(OathSwapReceiptFeeTotal([base, .init(id: "token", asset: token, amount: "1", fiat: nil)])?.components.count == 2,
              "Matching symbols do not merge different assets")
        for decimals in [0, 6, 7, 8, 9, 18, 24, 96, 255] {
            let asset = NativeSwapReceiptAsset(network: "fixture", reference: "native", symbol: "COIN", decimals: decimals)
            let tiny = OathSwapReceiptFeeTotal([.init(id: "one", asset: asset, amount: "1", fiat: nil), .init(id: "two", asset: asset, amount: "1", fiat: nil)])
            check(tiny?.components.first?.amount == "2", "Every precision sums atomic units exactly")
        }
        let large = OathSwapReceiptFeeTotal([.init(id: "one", asset: bnb, amount: "99999999999999999999999999999999999999", fiat: nil),
                                            .init(id: "two", asset: bnb, amount: "1", fiat: nil)])
        check(large?.components.first?.amount == "100000000000000000000000000000000000000", "No Double or Decimal rounding of native fees")
        let caps = OathSwapReceiptFeeTotal.maximum([.init(asset: bnb, amount: approval.amount), .init(asset: bnb, amount: swap.amount)])
        check(caps?.components == total?.components && caps?.fiat == nil, "Pending maximum fees also share one total without becoming paid fees")
        check(OathSwapReceiptFeeTotal([]) == nil, "Absent fee data stays unknown")
        check(OathSwapReceiptFeeTotal([.init(id: "zero", asset: bnb, amount: "0", fiat: nil)])?.fiat == 0, "A verified zero fee does not need a market price")
        check(OathSwapReceiptFeeTotal([.init(id: "invalid", asset: bnb, amount: "not-an-amount", fiat: 1)]) == nil, "Malformed values do not become totals")
        print("Fee totals passed: approval plus swap, exact precision, duplicate transactions, mixed assets, missing prices, and maximum fee caps.")
    }

    static func checkReviewFeeTotals() throws {
        let bnb = NativeSwapReceiptAsset(network: "bnb", reference: "native", symbol: "BNB", decimals: 18, unitPrice: 500)
        // One prepared leg already covers reset, approval and swap. Its authorized
        // budget appears once, independently of an optional provider USD estimate.
        let limit = NativeSwapReceiptFee(asset: bnb, amount: "20980000000000")
        let review = OathSwapReceiptFeeTotal.maximum([limit], valuing: true)
        check(review?.components.count == 1 && review?.components.first?.amount == limit.amount,
              "A prepared approval route retains its entire native fee budget once")
        check(review?.fiat == Decimal(string: "0.01049"), "Review fees derive fiat from native amounts without provider gasCostUSD")
        let repeated = OathSwapReceiptFeeTotal.maximum([limit, limit], valuing: true)
        check(repeated?.components.count == 1 && repeated?.components.first?.amount == "41960000000000",
              "Two distinct route legs with equal budgets both count, then share one native total")
        check(repeated?.fiat == Decimal(string: "0.02098"), "Route fee valuations sum before rounding")

        let eth = NativeSwapReceiptAsset(network: "base", reference: "native", symbol: "ETH", decimals: 18, unitPrice: 2000)
        let base = NativeSwapReceiptFee(asset: eth, amount: "300000000000")
        let mixed = OathSwapReceiptFeeTotal.maximum([limit, base], valuing: true)
        check(mixed?.components.count == 2 && mixed?.fiat == Decimal(string: "0.01109"),
              "Cross-chain fees use the correct native currency and a complete combined valuation")
        let unpriced = NativeSwapReceiptFee(asset: .init(network: "arc", reference: "native", symbol: "USDC", decimals: 6), amount: "37")
        let incomplete = OathSwapReceiptFeeTotal.maximum([limit, base, unpriced], valuing: true)
        check(incomplete?.components.count == 3 && incomplete?.fiat == nil,
              "One missing market price preserves every native fee instead of a partial fiat total or unavailable fee")
        for invalidPrice in [Decimal.zero, -1, Decimal.nan] {
            let asset = NativeSwapReceiptAsset(network: "bnb", reference: "native", symbol: "BNB", decimals: 18, unitPrice: invalidPrice)
            let total = OathSwapReceiptFeeTotal.maximum([.init(asset: asset, amount: limit.amount)], valuing: true)
            check(total?.components.first?.amount == limit.amount && total?.fiat == nil,
                  "An invalid fiat price never discards a known native fee or becomes zero")
        }
        check(OathSwapReceiptFeeTotal.maximum(nil, valuing: true) == nil, "No prepared fees remain unknown")
        check(OathSwapReceiptFeeTotal.maximum([], valuing: true) == nil, "An empty route is not a free route")
        check(OathSwapReceiptFeeTotal.maximum([.init(asset: bnb, amount: "invalid")], valuing: true) == nil,
              "Malformed atomic fee amounts are not displayed as numbers")

        struct Catalog: Decodable {
            struct Chain: Decodable {
                struct Token: Decodable { let symbol: String; let decimals: Int }
                let id: UInt64
                let chainType: String
                let nativeToken: Token
            }
            let chains: [Chain]
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        check(!catalog.chains.isEmpty, "Fee regression must cover the bundled supported networks")
        for chain in catalog.chains {
            let token = chain.nativeToken
            let asset = NativeSwapReceiptAsset(network: String(chain.id), reference: "native", symbol: token.symbol,
                                               decimals: token.decimals, unitPrice: 2)
            let atomicUnit = "1" + String(repeating: "0", count: token.decimals)
            let total = OathSwapReceiptFeeTotal.maximum([.init(asset: asset, amount: atomicUnit), .init(asset: asset, amount: atomicUnit)], valuing: true)
            check(total?.components.count == 1 && total?.components.first?.amount == "2" + String(repeating: "0", count: token.decimals),
                  "Every supported network adds exact atomic fee units")
            check(total?.fiat == 4, "Every network values using its own catalog decimals, including Arc USDC")
            let tiny = OathSwapReceiptFeeTotal.maximum([.init(asset: asset, amount: "1")], valuing: true)
            check(tiny?.components.first?.amount == "1" && (tiny?.fiat ?? 0) > 0,
                  "The smallest native fee is preserved, including BTC, TRX, SOL, XLM and SUI")
            let zero = OathSwapReceiptFeeTotal.maximum([.init(asset: asset, amount: "0")], valuing: true)
            check(zero?.fiat == 0, "A known zero fee is different from an unavailable fee")
        }
        print("Review fee regression passed: approval budgets, multiple legs, native fallback, optional prices, and \(catalog.chains.count) supported network fixtures.")
    }
}
