import Foundation

enum OathSwapAuthentication: Equatable {
    case none, passcode, biometric(String)

    init(passcode: Bool, biometrics: Bool, availableSymbol: String?) {
        if !passcode { self = .none }
        else if biometrics, let availableSymbol { self = .biometric(availableSymbol) }
        else { self = .passcode }
    }

    var symbol: String? {
        guard case .biometric(let symbol) = self else { return nil }
        return symbol
    }
}

/// A signed journal, a source-chain acknowledgement and a destination payout are independent evidence.
enum OathSwapReceiptStatus: Equatable, CaseIterable, Sendable {
    case preparing, submitting, submitted, pending, delivery, confirmed, delivered
    case resettingAllowance, preparingApproval, approvalPending, approvalConfirmed, refunding, refunded, partial, failed, paused, waiting, unavailable
    case readyForReview, feeRequired, quoteChanged, cancelled, notSubmitted, delayed

    static func transaction(stage: String, outcome: String, chain: String, bridge: Bool, refundPending: Bool = false) -> Self {
        switch outcome {
        case "failed": return .failed
        case "refunded": return .refunded
        case "partial": return .partial
        case "complete":
            if stage == "resetAllowance" { return .preparingApproval }
            return stage != "swap" ? .approvalConfirmed : bridge ? .delivered : .confirmed
        default: break
        }
        if ["failed", "cancelled", "canceled", "expired", "replaced"].contains(chain) { return .failed }
        if refundPending { return .refunding }
        if stage == "resetAllowance" { return chain == "confirmed" ? .preparingApproval : .resettingAllowance }
        if stage == "approve", chain == "signed" { return .preparingApproval }
        switch chain {
        case "signed": return .submitting
        case "broadcast", "submitted", "accepted": return stage == "swap" ? .submitted : .approvalPending
        case "confirmed": return stage != "swap" ? .approvalConfirmed : bridge ? .delivery : .pending
        default: return .pending
        }
    }

    static func route(state: String?, reason: String?, latest: Self?, bridge: Bool, finalPaid: Bool = false) -> Self {
        // Destination evidence can arrive after the route was paused or its
        // execution owner stopped. No further signature is needed to show it.
        if finalPaid { return bridge ? .delivered : .confirmed }
        switch state {
        case "completed": return finalPaid ? (bridge ? .delivered : .confirmed) : .waiting
        case "failed": return .failed
        case "partial": return latest == .partial ? .partial : .waiting
        case "refunded": return latest == .refunded ? .refunded : .refunding
        case "paused":
            // No signed action exists for this route. A changed quote needs
            // new consent, whereas an existing transaction still needs tracking.
            return reason == "terms" && latest == nil ? .quoteChanged : .paused
        default:
            if let latest, [.failed, .partial, .refunded].contains(latest) { return latest }
            if latest == .refunding { return .refunding }
            if reason == "gas" { return .feeRequired }
            if reason != nil { return .waiting }
            // A completed intermediate leg is not the final receipt.
            if latest == .delivered { return .preparing }
            if latest == .confirmed { return .pending }
            return latest ?? .preparing
        }
    }

    var isInFlight: Bool {
        !isTerminal && ![.paused, .feeRequired, .readyForReview, .quoteChanged, .unavailable].contains(self)
    }

    /// Confirmation on the sending chain alone is never a verified swap or delivery.
    func headline(bridge: Bool, sourceConfirmed: Bool) -> OathStringKey {
        switch self {
        case .submitting: bridge ? .swapBridging : .swapSwapping
        case .submitted: .swapConfirming
        case .pending: sourceConfirmed && !bridge ? .assetConfirmed : .swapConfirming
        case .delivery: .swapBridging
        case .confirmed: .swapSwapped
        default: title
        }
    }

    var showsEstimate: Bool {
        [.preparing, .submitting, .submitted, .pending, .delivery, .resettingAllowance, .preparingApproval, .approvalPending, .approvalConfirmed].contains(self)
    }

    var isTerminal: Bool { [.confirmed, .delivered, .refunded, .partial, .failed, .cancelled, .notSubmitted].contains(self) }
    var stopsClock: Bool { isTerminal || self == .paused || self == .quoteChanged }

    var title: OathStringKey {
        switch self {
        case .preparing: .sendPreparing
        case .submitting: .swapSubmitting
        case .submitted: .sendSubmitted
        case .pending: .wcTransactionPending
        case .delivery: .wcDeliveryStage
        case .confirmed: .wcTransactionConfirmed
        case .delivered: .swapDelivered
        case .resettingAllowance: .historyApprovalRemoval
        case .preparingApproval: .historyTokenApproval
        case .approvalPending: .wcApprovalPending
        case .approvalConfirmed: .wcApprovalConfirmed
        case .refunding: .wcSwapRefundPending
        case .refunded: .wcSwapRefunded
        case .partial: .swapPartiallyCompleted
        case .failed: .wcTransactionFailed
        case .paused: .swapReceiptPaused
        case .waiting: .wcStageWaiting
        case .unavailable: .swapReceiptUnavailable
        case .feeRequired: .wcNeedGas
        case .readyForReview: .swapReadyForReview
        case .quoteChanged: .swapReceiptQuoteChanged
        case .cancelled: .wcTransactionCancelled
        case .notSubmitted: .sendSubmitFailed
        case .delayed: .swapReceiptDelayed
        }
    }
}
