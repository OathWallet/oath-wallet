import Foundation
import OathDatabase

// No wallet, credentials, transaction payloads or network in this host test.
typealias OathSwapReview = Int
typealias OathSwapNotice = Int
typealias OathWalletAddress = Int
struct OathReviewedSwap {
    struct Sender { let walletID: String }
    struct Order { let sender: Sender }
    struct Plan { let created: Date }
    let order: Order, first: Plan
}

enum CheckSwapActivity {
    @MainActor static func run() throws {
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
        func route(_ rows: [NativeSwapOrder], state: String = "active", count: Int = 1, reason: String = "") throws -> OathSwapActivityItem {
            var value: [String: Any] = ["id":"route", "walletID":"wallet", "state":state, "terms":"AQ==", "seal":"AQ==", "createdAt":99, "settledAt":120]
            if !reason.isEmpty { value["reason"] = reason }
            let record = try JSONDecoder().decode(NativeSwapRouteRecord.self, from: JSONSerialization.data(withJSONObject: value))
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
        // A different pair may be in the editor when this saved receipt is loaded.
        let changed = try route([], state: "paused", reason: "terms")
        check(changed.status == .quoteChanged && changed.elapsed(now: Date(timeIntervalSince1970: 5000)) == "00:21",
              "An unsigned quote change has a fixed end time, not an in-flight transfer")
        let history = OathSwapActivityModel()
        history.setWallet("wallet")
        history.setAvailable(true)
        history.applySnapshot([changed])
        check(history.items == [changed] && history.editorTransfer == nil && history.sheet == nil && history.banner == nil,
              "Loading history must not hijack an empty Swap editor or announce a past pause")
        history.openDetails(changed.id)
        history.resetEditorPresentation()
        history.applySnapshot([changed])
        check(history.sheet == nil && history.editorTransfer == nil && history.takeRetry() == nil,
              "Entering Swap clears stale presentation without retrying")
        history.openList()
        check(history.sheet != nil && history.sheet?.transferID == nil, "Activity starts at the list")
        history.sheetClosed()
        check(history.sheet == nil && history.requestReview(changed.id, fresh: 77) &&
              history.takeRetry()?.review == 77 && history.takeRetry() == nil, "Explicit review is consumed once")
        check(history.requestReview(changed.id, fresh: 77), "A fresh quote may be requested from Activity")
        history.applySnapshot([pending])
        check(history.takeRetry() == nil, "A late signed order cancels an unconsumed review request")
        for blocked in [try route([], state: "paused", reason: "account"),
                        try route([row(stage: "approve", outcome: "complete")], state: "paused", reason: "terms"),
                        try route([row()], state: "paused", reason: "terms"), pending, completed] {
            history.applySnapshot([blocked])
            check(!history.requestReview(blocked.id, fresh: 77) && history.takeRetry() == nil &&
                  history.sheet == nil && history.editorTransfer == nil, "Late journal evidence must prevent a duplicate review")
        }
        let model = OathSwapActivityModel()
        model.reviewOpened(walletID: "wallet")
        model.setAvailable(false)
        func publish(_ id: String, _ status: OathSwapReceiptStatus) {
            let item = OathSwapActivityItem(id: id, walletID: "wallet", routeID: nil, source: source, destination: target,
                receipt: .init(status: status, details: details, payout: nil, startedAt: 100, settledAt: nil, payWasSent: false),
                orders: [], createdAt: 100)
            model.handoff(item, review: 42, notice: status == .notSubmitted ? 123 : nil)
        }
        model.followHandoff("draft")
        publish("draft", .preparing)
        check(model.preparation { $0 == 42 }?.id == "draft" && model.preparation { $0 == 7 } == nil,
              "Only the matching unsigned preparation blocks a second checkout")
        publish("draft", .notSubmitted)
        model.reviewClosed()
        check(model.banner == nil, "Presentation must wait for an active host")
        model.setAvailable(true)
        check(model.bannerItem?.status == .notSubmitted, "Fast failure surfaces after dismissal")
        model.dismissBanner(model.banner!.id)
        check(model.editorTransfer?.status == .notSubmitted && model.recovery(for: "draft")?.notice == 123,
              "A missed banner must leave the failure and reason accessible")
        model.openList()
        check(model.sheet != nil && model.items.count == 1, "Activity opens independently of the banner")
        model.acknowledge("draft")
        model.requestReview("draft")
        check(model.editorTransfer == nil && model.takeRetry()?.review == 42 && model.takeRetry() == nil,
              "Review can be requested exactly once without automatically submitting")
        model.sheet = nil
        model.sheetClosed()
        model.followHandoff("temporary")
        publish("temporary", .preparing)
        model.openDetails("temporary")
        model.removePreparation("temporary", replacingWith: "order")
        publish("order", .submitting)
        check(model.item("temporary")?.id == "order" && model.editorTransfer?.status == .submitting,
              "An open receipt follows its preparation to the real order")
        model.resetEditorPresentation()
        publish("order", .paused)
        check(model.editorTransfer == nil && model.sheet == nil && model.item("order")?.status == .paused,
              "Background updates must not repin a previous visit's transfer")
        model.setWallet("fresh")
        model.reviewOpened(walletID: "wallet")
        model.setAvailable(true)
        model.followHandoff("live")
        publish("live", .preparing)
        publish("independent", .submitted)
        model.removePreparation("live", replacingWith: "signed")
        publish("signed", .approvalPending)
        check(model.item("live")?.id == "signed" && model.sheet == nil, "Review follows its own journal without a second presentation")
        model.acknowledge("signed")
        publish("signed", .confirmed)
        model.acknowledge("signed")
        model.reviewClosed()
        check(model.item("live") == nil && model.item("signed")?.status == .confirmed,
              "Closing the sheet must only release the temporary navigation identity")
        check(model.bannerItem?.id == "independent", "Acknowledging one receipt must preserve concurrent activity")
        if let banner = model.banner { model.dismissBanner(banner.id) }
        check(model.banner == nil, "Updates already seen in the sheet must not replay")
        model.setWallet("other")
        publish("order", .notSubmitted)
        check(model.editorTransfer == nil && model.item("temporary") == nil && model.sheet == nil && model.banner == nil,
              "Late callbacks cannot expose another wallet's activity")
        print("Activity policy passed: all receipt states, route boundaries, verified payouts, clocks, six-decimal amounts, and announcement deduplication.")
    }
}
