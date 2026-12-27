import Foundation
import OathAnkr
import OathDatabase

struct OathSwapReceiptPaidFee: Equatable, Sendable {
    let id: String
    let asset: NativeSwapReceiptAsset
    let amount: String
    let fiat: Decimal?
}

/// Sum exact, unformatted atomic amounts. Different fee assets remain separate
/// components of one total; a missing valuation never becomes a partial fiat total.
struct OathSwapReceiptFeeTotal: Equatable, Sendable {
    struct Component: Equatable, Sendable {
        let asset: NativeSwapReceiptAsset
        var amount: String
    }
    private struct AssetKey: Hashable {
        let network, reference: String
        let decimals: Int
        init(_ asset: NativeSwapReceiptAsset) {
            network = asset.network; reference = asset.reference; decimals = asset.decimals
        }
    }
    let components: [Component]
    let fiat: Decimal?

    init?(_ fees: [OathSwapReceiptPaidFee]) {
        guard !fees.isEmpty else { return nil }
        var seen: [String: OathSwapReceiptPaidFee] = [:]
        var indices: [AssetKey: Int] = [:]
        var components: [Component] = []
        var fiat: Decimal? = 0
        for fee in fees {
            guard OathSendAmount.units(fee.amount, decimals: fee.asset.decimals) != nil else { return nil }
            if let previous = seen[fee.id] {
                guard previous == fee else { return nil }
                continue
            }
            seen[fee.id] = fee
            let key = AssetKey(fee.asset)
            if let index = indices[key] {
                let sum = StellarIdentity.sum(components[index].amount, fee.amount)
                guard OathSendAmount.units(sum, decimals: fee.asset.decimals) != nil else { return nil }
                components[index].amount = sum
            } else {
                indices[key] = components.count
                components.append(.init(asset: fee.asset, amount: fee.amount))
            }
            if var subtotal = fiat {
                if var value = fee.fiat ?? (fee.amount.allSatisfy { $0 == "0" } ? 0 : nil), !value.isNaN, value >= 0 {
                    var sum = Decimal()
                    fiat = NSDecimalAdd(&sum, &subtotal, &value, .plain) == .noError && !sum.isNaN ? sum : nil
                } else { fiat = nil }
            }
        }
        self.components = components
        self.fiat = fiat
    }

    /// Valuation is optional review metadata, never evidence of a paid fee.
    /// If any nonzero component has no price, retain the complete native total.
    static func maximum(_ fees: [NativeSwapReceiptFee]?, valuing: Bool = false) -> Self? {
        guard let fees else { return nil }
        return .init(fees.enumerated().map { index, fee in
            .init(id: String(index), asset: fee.asset, amount: fee.amount,
                  fiat: valuing ? OathSwapReceiptPresentation.fiat(fee.amount, asset: fee.asset) : nil)
        })
    }
}

/// Pure receipt policy shared by the first sheet, history, and multi-transaction routes.
/// Quote values are never promoted to executed values, even when the source is confirmed.
struct OathSwapReceiptPresentation: Equatable, Sendable {
    enum Action: Equatable { case close, history, checkStatus, receiveFee, review, viewFunds }
    enum Timing: Equatable {
        case estimated(TimeInterval), elapsed(TimeInterval), completed(TimeInterval), delayed, unavailable, none
    }
    struct Amount: Equatable {
        let asset: NativeSwapReceiptAsset
        let atomic: String?
        let fiat: Decimal?
        let estimated: Bool

        var exact: String? { atomic.flatMap { OathSendAmount.units($0, decimals: asset.decimals) } }
        var compact: String? {
            guard let exact else { return nil }
            let parts = exact.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[1].count > 8 else { return exact }
            let fraction = String(parts[1].prefix(8)).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            if parts[0] == "0", fraction.isEmpty, atomic?.contains(where: { $0 != "0" }) == true { return "<0.00000001" }
            return "≈" + parts[0] + (fraction.isEmpty ? "" : "." + fraction)
        }
    }

    let status: OathSwapReceiptStatus
    let details: NativeSwapReceiptDetails?
    let payout: NativeSwapPayout?
    let startedAt, settledAt: TimeInterval?
    let payWasSent: Bool
    var payoutUnitPrice: Decimal? = nil

    var hero: Amount? {
        if let payout {
            let saved = [details?.sourceAsset, details?.destinationAsset].compactMap { $0 }.first {
                $0.network == payout.network && $0.reference == payout.reference && $0.decimals == payout.decimals
            }
            // Keep the reviewed valuation basis on reopen; a different returned token
            // may only use its own known price, never the expected token's price.
            let asset = NativeSwapReceiptAsset(network: payout.network, reference: payout.reference,
                symbol: payout.symbol, decimals: payout.decimals, unitPrice: saved?.unitPrice ?? payoutUnitPrice)
            return .init(asset: asset, atomic: payout.amount,
                         fiat: Self.fiat(payout.amount, asset: asset), estimated: false)
        }
        let refund = status == .refunding || status == .refunded
        // A refund can return a different asset or amount. Wait for the actual credit.
        guard !refund, let asset = details?.destinationAsset else { return nil }
        let amount = [.confirmed, .delivered, .partial, .failed, .notSubmitted, .cancelled, .paused].contains(status) ? nil : details?.expectedReceive
        return .init(asset: asset, atomic: amount, fiat: amount.flatMap { Self.fiat($0, asset: asset) }, estimated: true)
    }

    var heroLabel: OathStringKey {
        if status == .refunding || status == .refunded { return .swapReceiptRefundAmount }
        return payout != nil ? .assetReceived : .wcEstimatedReceive
    }

    var payLabel: OathStringKey {
        if payWasSent { return .assetSent }
        return [.submitting, .submitted, .pending].contains(status) ? .sendSending : .pay
    }

    func timing(now: Date) -> Timing {
        let start = startedAt.flatMap { $0.isFinite && $0 > 0 && $0 <= now.timeIntervalSince1970 ? $0 : nil }
        let end = settledAt.flatMap { $0.isFinite && $0 > 0 && $0 <= now.timeIntervalSince1970 ? $0 : nil }
        if status.stopsClock {
            guard let start, let end, end >= start else { return .none }
            return [.confirmed, .delivered, .refunded].contains(status) ? .completed(end - start) : .elapsed(end - start)
        }
        // A changed device clock must not restart a previously running estimate.
        if startedAt != nil, start == nil { return .unavailable }
        if [.unavailable, .refunding, .feeRequired, .readyForReview, .quoteChanged, .waiting].contains(status) { return .unavailable }
        if let duration = details?.estimatedSeconds, duration.isFinite, duration > 0, duration < Double(Int32.max) {
            guard let start else { return .estimated(duration) }
            let remaining = duration - (now.timeIntervalSince1970 - start)
            return remaining > 0 ? .estimated(remaining) : .delayed
        }
        return start.map { .elapsed(now.timeIntervalSince1970 - $0) } ?? .unavailable
    }

    func action(hasHistory: Bool, canReceiveFee: Bool, canReview: Bool, canViewFunds: Bool) -> Action {
        switch status {
        case .unavailable, .delayed: return .checkStatus
        case .feeRequired:
            if canReceiveFee { return .receiveFee }
            // An unsigned attempt has no network status to poll.
            return canReview ? .review : .checkStatus
        case .readyForReview, .quoteChanged, .cancelled, .notSubmitted: return canReview ? .review : .close
        case .paused, .failed:
            if canReview { return .review }
            if canViewFunds { return .viewFunds }
            return hasHistory ? .history : .close
        case .partial: return canViewFunds ? .viewFunds : (hasHistory ? .history : .close)
        case .confirmed, .delivered, .refunded: return .close
        default: return hasHistory ? .history : .close
        }
    }

    static func fiat(_ atomic: String, asset: NativeSwapReceiptAsset, price: Decimal? = nil) -> Decimal? {
        guard let units = OathSendAmount.units(atomic, decimals: asset.decimals),
              let value = Decimal(string: units, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        if value == 0 { return 0 }
        guard let price = price ?? asset.unitPrice, price > 0 else { return nil }
        return FiatConversion.multiply(value, price)
    }

    /// Show an intermediate credit only while a later swap has not committed a signature spending it.
    static func availablePayout(in orders: [NativeSwapOrder]) -> NativeSwapPayout? {
        guard let credit = orders.last(where: { $0.stage == "swap" && $0.payout != nil }), let index = credit.routeLeg else { return nil }
        guard !orders.contains(where: { $0.stage == "swap" && ($0.routeLeg ?? -1) > index && $0.verifiedOutcome != "failed" }) else { return nil }
        return credit.payout
    }
}
