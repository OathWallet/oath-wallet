import OathDatabase
import SwiftUI

/// One stable receipt layout, from the saved signature to the verified payout.
/// Only the pending value is redacted; amounts already known never disappear during refresh.
struct OathSwapReceiptSpotlight: View {
    let receipt: OathSwapReceiptPresentation
    let source, destination, paySymbol: String
    let hidden: Bool
    var message: String? = nil
    var fees: OathSwapReceiptFeeTotal? = nil
    var loadingFees = false
    var openHistory: (() -> Void)? = nil
    var checkStatus: (() -> Void)? = nil
    var receiveFee: (() -> Void)? = nil
    var feeSymbol: String? = nil
    var review: (() -> Void)? = nil
    var fundsURL: URL? = nil
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var exact = false

    private var color: Color { receipt.status.activityColor }
    private var currency: String { receipt.details?.currency ?? "USD" }
    private var format: OathSendAmountFormat { .init(locale: strings.language.locale, currency: currency) }
    private var action: OathSwapReceiptPresentation.Action {
        receipt.action(hasHistory: openHistory != nil, canReceiveFee: receiveFee != nil,
                       canReview: review != nil, canViewFunds: fundsURL != nil)
    }
    private var bridge: Bool {
        if let from = receipt.details?.sourceAsset, let to = receipt.details?.destinationAsset {
            return from.network != to.network
        }
        return !destination.isEmpty && source != destination
    }
    private var title: String {
        return strings.text(receipt.status.headline(bridge: bridge, sourceConfirmed: receipt.payWasSent))
    }

    var body: some View {
        VStack(spacing: 0) {
            hero.padding(.top, 12).padding(.bottom, 20)
            if let message, message != title {
                Text(verbatim: message).oathFont(.footnote, weight: .medium)
                    .foregroundStyle(receipt.status == .notSubmitted || receipt.status == .failed ? Color.red : Color.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.bottom, 16)
            }
            VStack(spacing: 0) {
                if let details = receipt.details {
                    let asset = details.sourceAsset ?? .init(network: "", reference: "", symbol: paySymbol, decimals: details.decimals)
                    let pay = OathSwapReceiptPresentation.Amount(asset: asset, atomic: details.amount, fiat: details.fiat, estimated: false)
                    OathSwapReceiptRow(title: receipt.payLabel, value: amount(pay), secondary: details.fiat.map { fiat($0) })
                        .accessibilityIdentifier("swap.receipt.payment")
                }
                if !source.isEmpty && (bridge || receipt.hero?.atomic == nil) {
                    let networks = source == destination || destination.isEmpty ? source : strings.invariant(source + " → " + destination)
                    OathSwapReceiptRow(title: .wcNetworks, value: networks)
                }
                if receipt.status.isInFlight {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        timing(receipt.timing(now: context.date))
                    }
                } else if receipt.status.isTerminal {
                    timing(receipt.timing(now: .now))
                }
                feeRow
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Color(uiColor: OathSurfaceColors.networkBadge), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            VStack(spacing: 16) {
                OathBottomAction(title: actionTitle, identifier: "swap.receipt.primary", action: performAction)
                    .frame(maxWidth: OathActionMetrics.maximumWidth).frame(maxWidth: .infinity)
                if let openHistory, action != .history {
                    Button(strings.text(.swapViewHistory), action: openHistory)
                        .buttonStyle(.borderless)
                        .oathFont(.subheadline, weight: .medium).frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("swap.viewHistory")
                } else if action == .history {
                    Button(strings.text(.done)) { dismiss() }
                        .buttonStyle(.borderless)
                        .oathFont(.subheadline, weight: .medium).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.top, 24).padding(.bottom, 8)
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        .environment(\.oathShimmersWhileLoading, true)
        .accessibilityIdentifier("swap.receipt.spotlight")
    }

    private var hero: some View {
        VStack(spacing: 10) {
            OathSwapPairMark(status: receipt.status) {
                emblem(receipt.details?.sourceAsset)
            } destination: {
                emblem(receipt.hero?.asset ?? receipt.details?.destinationAsset)
            }.padding(.bottom, 5)
            Text(verbatim: title).oathFont(.title2, weight: .semibold)
                .foregroundStyle(receipt.status == .failed || receipt.status == .notSubmitted ? color : Color.primary)
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("swap.receipt.status")
            if receipt.hero?.atomic != nil {
                payoutSummary
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private func emblem(_ asset: NativeSwapReceiptAsset?) -> some View {
        if let asset { assetLogo(asset) }
        else { Image(systemName: "arrow.left.arrow.right").font(.title3).foregroundStyle(color) }
    }

    private var payoutSummary: some View {
        VStack(spacing: 6) {
            Text(strings.text(receipt.heroLabel)).oathFont(.subheadline, weight: .medium).foregroundStyle(.secondary)
                .padding(.top, 6)
            Button { exact.toggle() } label: {
                VStack(spacing: 6) {
                    if let payout = receipt.hero {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(verbatim: number(payout)).oathFont(.largeTitle, weight: .semibold).fixedSize()
                                Text(verbatim: payout.asset.symbol).oathFont(.title3, weight: .medium).foregroundStyle(.secondary).fixedSize()
                            }
                            Text(verbatim: amount(payout)).oathFont(.title2, weight: .semibold)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .monospacedDigit()
                        if let value = payout.fiat {
                            Text(verbatim: fiat(value)).oathFont(.subheadline, weight: .medium).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(verbatim: "—").oathFont(.largeTitle, weight: .semibold)
                    }
                }.foregroundStyle(.primary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain).disabled(hidden || receipt.hero?.exact == nil)
            .accessibilityLabel(Text(verbatim: heroAccessibility))
            .accessibilityIdentifier("swap.receipt.payout")
            if let asset = receipt.hero?.asset {
                HStack(spacing: 5) {
                    if let chain = OathImportChain(rawValue: asset.network) {
                        OathNetworkLogo(asset: chain.logoAsset, size: 16).accessibilityHidden(true)
                        Text(verbatim: chain.name)
                    } else { Text(verbatim: asset.network) }
                }
                .oathFont(.footnote, weight: .medium).foregroundStyle(.secondary)
                .accessibilityIdentifier("swap.receipt.payoutNetwork")
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private func assetLogo(_ asset: NativeSwapReceiptAsset) -> some View {
        if asset.reference == "native", let chain = OathImportChain(rawValue: asset.network) {
            OathNetworkLogo(asset: chain.logoAsset, size: 52)
        } else {
            OathTokenLogo(source: nil, symbol: asset.symbol, size: 52,
                identity: .init(networkID: asset.network, reference: asset.reference, decimals: asset.decimals))
        }
    }

    @ViewBuilder private func timing(_ value: OathSwapReceiptPresentation.Timing) -> some View {
        switch value {
        case .estimated(let seconds):
            OathSwapReceiptRow(title: receipt.startedAt == nil ? .wcSwapEstimatedTime : .swapReceiptRemaining, value: duration(seconds))
        case .elapsed(let seconds): OathSwapReceiptRow(title: .swapReceiptElapsed, value: duration(seconds))
        case .completed(let seconds): OathSwapReceiptRow(title: .swapReceiptObservedAfter, value: duration(seconds))
        case .delayed: OathSwapReceiptRow(title: .wcSwapEstimatedTime, value: strings.text(.swapReceiptDelayed))
        case .unavailable, .none: EmptyView()
        }
    }

    @ViewBuilder private var feeRow: some View {
        if receipt.status.isInFlight, let maximum = OathSwapReceiptFeeTotal.maximum(receipt.details?.maximumFees) {
            totalFeeRow(maximum, title: .wcMaximumFee, paid: false)
        } else if let fees {
            totalFeeRow(fees, title: .transactionNetworkFee, paid: true)
        }
    }

    private func totalFeeRow(_ total: OathSwapReceiptFeeTotal, title: OathStringKey, paid: Bool) -> some View {
        let native = total.components.map {
            amount(.init(asset: $0.asset, atomic: $0.amount, fiat: nil, estimated: false))
        }.joined(separator: " + ")
        let networks = total.components.map { OathImportChain(rawValue: $0.asset.network)?.name ?? $0.asset.network }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " · ")
        let usesFiatTotal = paid && total.components.count > 1 && total.fiat != nil
        let context = [bridge || networks != source ? networks : nil, paid ? total.fiat.map { fiat($0, precise: true) } : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return OathSwapReceiptRow(title: title,
            value: usesFiatTotal ? fiat(total.fiat, precise: true) : native,
            secondary: usesFiatTotal ? native : (context.isEmpty ? nil : context))
            .accessibilityIdentifier("swap.receipt.networkFee")
    }

    private func number(_ amount: OathSwapReceiptPresentation.Amount, full: Bool = false) -> String {
        if hidden { return "••••" }
        guard let value = full || exact ? amount.exact : amount.compact else { return "—" }
        let prefix = value.hasPrefix("≈") ? "≈" : value.hasPrefix("<") ? "<" : ""
        return prefix + format.number(prefix.isEmpty ? value : String(value.dropFirst()))
    }
    private func amount(_ amount: OathSwapReceiptPresentation.Amount) -> String { number(amount) + " " + amount.asset.symbol }
    private func fiat(_ value: Decimal?, precise: Bool = false) -> String {
        if hidden { return "••••" }
        if precise, let value { return OathSwapReview.formattedFee(value, currencyCode: currency, locale: strings.language.locale) }
        return value.map { OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: currency).money($0) }
            ?? strings.text(.assetPriceUnavailable)
    }
    private var heroAccessibility: String {
        guard let hero = receipt.hero else { return strings.text(receipt.heroLabel) }
        return strings.text(receipt.heroLabel) + " " + number(hero, full: true) + " " + hero.asset.symbol + ", " + fiat(hero.fiat)
    }
    private func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = strings.language.locale
        formatter.calendar = calendar
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(0, seconds).rounded(.up)) ?? "—"
    }
    private var actionTitle: String {
        switch action {
        case .close: strings.text(receipt.status.isInFlight ? .close : .done)
        case .history: strings.text(.swapViewHistory)
        case .checkStatus: strings.text(.swapCheckStatus)
        case .receiveFee: feeSymbol.map { strings.format(.receiveAssetTitle, $0) } ?? strings.text(.receive)
        case .review: strings.text(bridge ? .swapReviewBridge : .wcReviewSwap)
        case .viewFunds: strings.text(.swapReceiptViewFunds)
        }
    }
    private func performAction() {
        switch action {
        case .close: dismiss()
        case .history: openHistory?()
        case .checkStatus: checkStatus?()
        case .receiveFee: receiveFee?()
        case .review: review?()
        case .viewFunds: if let fundsURL { openURL(fundsURL) }
        }
    }
}
