import Foundation
import OathDatabase

enum CheckSwapActivity {
    static func run() throws {
        func check(_ value: @autoclosure () throws -> Bool, _ message: String) rethrows {
            let result = try value(); precondition(result, message)
        }
        let source = NativeSwapReceiptAsset(network: "bnb", reference: "usdt", symbol: "USDT", decimals: 18)
        let target = NativeSwapReceiptAsset(network: "tron", reference: "native", symbol: "TRX", decimals: 6)
        let details = NativeSwapReceiptDetails(amount: "10114230540000000000", decimals: 18, fiat: nil, currency: "USD", estimatedSeconds: 30,
            sourceAsset: source, destinationAsset: target, expectedReceive: "33636047")
        let payout = try JSONDecoder().decode(NativeSwapPayout.self, from: Data(#"{"network":"tron","reference":"native","symbol":"TRX","amount":"33639177","decimals":6,"hash":"payout"}"#.utf8))
        func row(stage: String = "swap", leg: Int = 0, outcome: String = "pending", chain: String = "confirmed", credit: NativeSwapPayout? = nil) throws -> NativeSwapOrder {
            var value: [String: Any] = ["id":"swap:fixture", "walletID":"wallet", "accountID":"source", "network":"bnb",
                "tool":"fixture", "stage":stage, "pay":"USDT", "receive":"TRX", "source":56, "destination":728126428,
                "hash":"source", "outcome":outcome, "chainState":chain, "createdAt":90, "signedAt":100, "settledAt":139,
                "routeID":"route", "routeLeg":leg,
                "receiptDetails":try JSONSerialization.jsonObject(with: JSONEncoder().encode(details))]
            if let credit { value["payout"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(credit)) }
            return try JSONDecoder().decode(NativeSwapOrder.self, from: JSONSerialization.data(withJSONObject: value))
        }
        func route(_ rows: [NativeSwapOrder], state: String = "active", count: Int = 1) throws -> OathSwapActivityItem {
            let record = try JSONDecoder().decode(NativeSwapRouteRecord.self, from: JSONSerialization.data(withJSONObject: [
                "id":"route", "walletID":"wallet", "state":state, "terms":"AQ==", "seal":"AQ==", "createdAt":99, "settledAt":120]))
            return .route(.init(route: record, actions: rows), details: details, legCount: count)
        }
        let pending = try route([row()])
        check(pending.status == .delivery && !pending.isComplete, "Source confirmation must not complete destination delivery")
        check(pending.receipt.hero?.atomic == "33636047" && pending.receipt.hero?.estimated == true, "Pending payout stays explicitly estimated")
        let completed = try route([row(outcome: "complete", credit: payout)], state: "paused")
        check(completed.status == .delivered && completed.receipt.hero?.atomic == "33639177", "Verified destination credit overrides a paused route")
        check(completed.elapsed(now: Date(timeIntervalSince1970: 150)) == "00:40", "Use actual last settlement, not the earlier pause timestamp")
        check(completed.elapsed(now: Date(timeIntervalSince1970: 5000)) == "00:40", "Completion clock remains fixed when reopened")
        try check(try route([row(outcome: "complete", credit: payout)], count: 2).isComplete == false, "Intermediate payout does not complete a multi-leg bridge")
        try check(try route([row(stage: "approve", outcome: "complete")]).status == .approvalConfirmed, "Approval is a step inside the operation")
        try check(try route([row(outcome: "complete")], state: "completed").isComplete == false, "Legacy provider completion without payout remains unresolved")
        try check(try route([row(outcome: "refunded", credit: payout)], state: "refunded").status == .refunded, "Refund credit resolves the refund state")
        let sameChainDetails = NativeSwapReceiptDetails(amount: details.amount, decimals: 18, fiat: nil, currency: "USD", estimatedSeconds: 30,
            sourceAsset: source, destinationAsset: source, expectedReceive: "9990000000000000000")
        for status in OathSwapReceiptStatus.allCases {
            let item = OathSwapActivityItem(id: "status", walletID: "wallet", routeID: nil, source: source, destination: source,
                receipt: .init(status: status, details: sameChainDetails, payout: nil, startedAt: 100, settledAt: 120, payWasSent: false),
                orders: [], createdAt: 100)
            check(!item.isBridge, "Same-chain swaps keep the swap label for every status")
            if status.isTerminal { check(!item.isRunning, "Final states never display an animated loading ring") }
            if [.feeRequired, .paused, .readyForReview, .quoteChanged, .unavailable].contains(status) { check(item.needsAttention && !item.isRunning, "Action-needed states remain visible without a false loading state") }
        }
        check(OathSwapActivityItem.amount("10114230540000000000", decimals: 18) == "10.11423", "Six decimals and no invented trailing zeroes")
        check(OathSwapActivityItem.amount("33639177", decimals: 6) == "33.639177", "TRX actual payout")
        check(OathSwapActivityItem.amount("16473", decimals: 8) == "0.000164", "Bitcoin truncates without overstating payout")
        check(OathSwapActivityItem.amount("99999999999999999999999999", decimals: 6) == "99999999999999999999.999999", "Large values never pass through Double")
        for decimals in [6, 7, 8, 9, 18, 24, 96, 255] {
            check(OathSwapActivityItem.amount("1", decimals: decimals) == (decimals == 6 ? "0.000001" : "<0.000001"), "Tiny real values never become zero")
        }
        check(OathSwapActivityItem.amount(nil, decimals: 6) == "—", "Unknown amount stays unknown")
        check(OathSwapActivityItem.amount("1000000", decimals: 6, estimated: true) == "≈1", "Quotes keep the estimate marker")
        check(pending.elapsed(now: Date(timeIntervalSince1970: 98)) == nil, "Backward clock does not invent elapsed time")
        check(pending.displayStatus(now: Date(timeIntervalSince1970: 140)) == .delayed, "Expired estimate shows a delay, never success")
        var notices = OathSwapActivityNotices()
        check(notices.accept([completed]).isEmpty && notices.unread.isEmpty, "Reopening does not announce old completions")
        _ = notices.accept([pending])
        check(notices.accept([completed]) == ["route"] && notices.unread == ["route"], "A new verified completion is announced once")
        check(notices.accept([completed]).isEmpty, "Duplicate observations do not repeat banners")
        notices.acknowledge("route")
        check(notices.unread.isEmpty, "Explicit inspection clears the completion indicator")
        print("Activity policy passed: all receipt states, route boundaries, verified payouts, clocks, six-decimal amounts, and announcement deduplication.")
    }
}
