import Foundation
import OathDatabase

/// Display-only evidence. Neither a timer nor a provider estimate can complete a transfer.
struct OathSwapActivityItem: Identifiable, Equatable, Sendable {
    let id, walletID: String
    let routeID: String?
    let source, destination: NativeSwapReceiptAsset?
    let receipt: OathSwapReceiptPresentation
    let orders: [NativeSwapOrder]
    let createdAt: TimeInterval

    var isBridge: Bool {
        if let source, let destination { return source.network != destination.network }
        return orders.first.map { $0.source != $0.destination } ?? false
    }
    var status: OathSwapReceiptStatus { receipt.status }
    var needsAttention: Bool {
        [.feeRequired, .readyForReview, .quoteChanged, .paused, .failed, .partial, .unavailable, .notSubmitted].contains(status)
    }
    var isRunning: Bool { !status.isTerminal && ![.paused, .feeRequired, .readyForReview, .quoteChanged, .unavailable].contains(status) }
    var isComplete: Bool { [.confirmed, .delivered, .refunded].contains(status) }

    func displayStatus(now: Date) -> OathSwapReceiptStatus {
        if receipt.timing(now: now) == .delayed, status.showsEstimate { return .delayed }
        return status
    }

    /// Decimal strings avoid rounding a large integer through Double. Small
    /// positive values never become zero. Exact values remain in the receipt.
    static func amount(_ atomic: String?, decimals: Int, estimated: Bool = false) -> String {
        guard let atomic, let units = OathSendAmount.units(atomic, decimals: decimals) else { return "—" }
        let parts = units.split(separator: ".", omittingEmptySubsequences: false)
        let fraction = parts.count > 1 ? String(parts[1].prefix(6)).replacingOccurrences(of: "0+$", with: "", options: .regularExpression) : ""
        if parts[0] == "0", fraction.isEmpty, atomic.contains(where: { $0 != "0" }) { return "<0.000001" }
        return (estimated ? "≈" : "") + parts[0] + (fraction.isEmpty ? "" : "." + fraction)
    }

    func elapsed(now: Date) -> String? {
        guard let start = receipt.startedAt, start.isFinite, start > 0, start <= now.timeIntervalSince1970 else { return nil }
        let end: TimeInterval
        if status.isTerminal || status == .paused {
            guard let settled = receipt.settledAt else { return nil }
            end = settled
        } else { end = now.timeIntervalSince1970 }
        guard end.isFinite, end >= start, end <= now.timeIntervalSince1970 else { return nil }
        let seconds = Int(min(end - start, Double(Int32.max)))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    static func direct(_ order: NativeSwapOrder) -> Self {
        var status = OathSwapReceiptStatus.transaction(stage: order.stage, outcome: order.verifiedOutcome,
            chain: order.chainState, bridge: order.source != order.destination, refundPending: order.progress == "refunding")
        if !status.isTerminal, status != .refunding, order.progress == "unavailable" { status = .unavailable }
        return .init(id: order.id, walletID: order.walletID, routeID: nil, source: order.receiptDetails?.sourceAsset,
            destination: order.receiptDetails?.destinationAsset,
            receipt: .init(status: status, details: order.receiptDetails, payout: order.payout,
                startedAt: order.signedAt, settledAt: order.settledAt,
                payWasSent: order.stage == "swap" && (order.chainState == "confirmed" || order.payout != nil)),
            orders: [order], createdAt: order.createdAt)
    }

    static func route(_ snapshot: NativeSwapRouteReceipt, details: NativeSwapReceiptDetails?, legCount: Int) -> Self {
        let record = snapshot.route, rows = snapshot.actions
        let latest = rows.last.map {
            OathSwapReceiptStatus.transaction(stage: $0.stage, outcome: $0.verifiedOutcome, chain: $0.chainState,
                bridge: $0.source != $0.destination, refundPending: $0.progress == "refunding")
        }
        let final = rows.last { $0.stage == "swap" && $0.routeLeg == legCount - 1 && $0.verifiedOutcome == "complete" }
        var status = OathSwapReceiptStatus.route(state: record.state, reason: record.reason, latest: latest,
            bridge: details?.sourceAsset?.network != details?.destinationAsset?.network, finalPaid: legCount > 0 && final != nil)
        if !status.isTerminal, status != .refunding,
           record.reason == "provider" || rows.last?.progress == "unavailable" { status = .unavailable }
        let payout: NativeSwapPayout?
        if final != nil { payout = final?.payout }
        else if [.partial, .refunded].contains(status) { payout = rows.last?.payout }
        else if [.paused, .failed].contains(status) { payout = OathSwapReceiptPresentation.availablePayout(in: rows) }
        else { payout = nil }
        return .init(id: record.id, walletID: record.walletID, routeID: record.id,
            source: details?.sourceAsset, destination: details?.destinationAsset,
            receipt: .init(status: status, details: details, payout: payout, startedAt: record.createdAt,
                settledAt: final?.settledAt ?? record.settledAt ?? rows.last?.settledAt,
                payWasSent: rows.contains { $0.routeLeg == 0 && $0.stage == "swap" && ($0.chainState == "confirmed" || $0.payout != nil) }),
            orders: rows, createdAt: record.createdAt)
    }
}

/// State changes can announce an outcome; they never request navigation.
struct OathSwapActivityNotices {
    private(set) var known: [String: OathSwapReceiptStatus] = [:]
    private(set) var unread: Set<String> = []
    private var initialized = false

    mutating func accept(_ items: [OathSwapActivityItem]) -> [String] {
        var announcements: [String] = []
        for item in items {
            let old = known[item.id]
            if old != item.status, (old != nil || initialized),
               item.status.isTerminal || item.needsAttention {
                unread.insert(item.id)
                announcements.append(item.id)
            }
            known[item.id] = item.status
        }
        let retained = Set(items.map(\.id))
        known = known.filter { retained.contains($0.key) }
        unread.formIntersection(retained)
        initialized = true
        return announcements
    }

    mutating func submitted(_ item: OathSwapActivityItem) {
        known[item.id] = item.status
        if item.status.isTerminal || item.needsAttention { unread.insert(item.id) }
    }
    mutating func acknowledge(_ id: String) { unread.remove(id) }
}
