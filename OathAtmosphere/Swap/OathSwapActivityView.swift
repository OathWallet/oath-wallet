import OathDatabase
import OathDiagnostics
import SwiftUI

extension OathSwapReceiptStatus {
    var activityColor: Color {
        switch self {
        case .confirmed, .delivered: .green
        case .failed, .notSubmitted: .red
        case .paused, .partial, .feeRequired, .readyForReview, .quoteChanged, .unavailable, .delayed: .orange
        case .refunding, .refunded: .teal
        case .cancelled: .secondary
        default: OathOnboardingColors.blue
        }
    }
    var activitySymbol: String {
        switch self {
        case .confirmed, .delivered, .approvalConfirmed: "checkmark"
        case .failed, .notSubmitted, .cancelled: "xmark"
        case .paused: "pause.fill"
        case .refunded, .refunding: "arrow.uturn.backward"
        case .partial, .feeRequired, .readyForReview, .quoteChanged, .unavailable: "exclamationmark"
        default: "clock"
        }
    }
}

/// Stable geometry across review, transaction progress and verified receipts.
/// The centre shows activity only while real work is outstanding.
struct OathSwapPairMark<Source: View, Destination: View>: View {
    var status: OathSwapReceiptStatus? = nil
    @ViewBuilder let source: () -> Source
    @ViewBuilder let destination: () -> Destination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = status?.activityColor ?? OathOnboardingColors.blue
        HStack(spacing: 7) {
            source().frame(width: 52, height: 52).clipShape(Circle())
            ZStack {
                Circle().fill(color.opacity(0.12))
                if let status, status.isInFlight && status != .approvalConfirmed && !reduceMotion {
                    ProgressView().controlSize(.small).tint(color)
                } else {
                    Image(systemName: status?.activitySymbol ?? "arrow.forward")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(color)
                }
            }.frame(width: 32, height: 32)
            destination().frame(width: 52, height: 52).clipShape(Circle())
        }.accessibilityHidden(true)
    }
}

struct OathSwapActivityLogo: View {
    let item: OathSwapActivityItem
    var size: CGFloat = 44
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var rotating = false
    private var running: Bool { item.isRunning && !reduceMotion && scene == .active }
    private var destination: NativeSwapReceiptAsset? { item.receipt.hero?.asset ?? item.destination }

    var body: some View {
        ZStack {
            HStack(spacing: 1) {
                token(item.source).frame(width: size / 2, height: size).clipped()
                token(destination).frame(width: size / 2, height: size).clipped()
            }
            .frame(width: size, height: size).clipShape(Circle())
            Circle().stroke(item.status.activityColor.opacity(0.15), lineWidth: 2)
                .frame(width: size + 7, height: size + 7)
            Circle().trim(from: 0, to: item.isRunning ? 0.72 : 1)
                .stroke(item.status.activityColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: size + 7, height: size + 7)
                .rotationEffect(.degrees(rotating ? 360 : 0))
            HStack {
                badge(item.source)
                Spacer(minLength: 0)
                badge(destination)
            }.offset(y: size * 0.42)
            if !item.isRunning {
                Image(systemName: item.status.activitySymbol)
                    .font(.system(size: max(8, size * 0.2), weight: .bold)).foregroundStyle(.white)
                    .frame(width: size * 0.39, height: size * 0.39)
                    .background(item.status.activityColor, in: Circle())
                    .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                    .offset(x: size * 0.42, y: -size * 0.35)
            }
        }
        .frame(width: size + 12, height: size + 14)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
        .onChange(of: running, initial: true) { _, run in
            rotating = false
            if run { withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { rotating = true } }
        }
        .onDisappear { rotating = false }
    }

    @ViewBuilder private func token(_ asset: NativeSwapReceiptAsset?) -> some View {
        if let asset {
            if asset.reference == "native", let chain = OathImportChain(rawValue: asset.network) {
                OathNetworkLogo(asset: chain.logoAsset, size: size)
            } else {
                OathTokenLogo(source: nil, symbol: asset.symbol, size: size,
                    identity: .init(networkID: asset.network, reference: asset.reference, decimals: asset.decimals))
            }
        } else {
            Image(systemName: "arrow.left.arrow.right").frame(width: size, height: size)
                .background(Color(uiColor: .secondarySystemBackground))
        }
    }
    @ViewBuilder private func badge(_ asset: NativeSwapReceiptAsset?) -> some View {
        if let asset, let chain = OathImportChain(rawValue: asset.network) {
            OathNetworkLogo(asset: chain.logoAsset, size: size * 0.32)
                .clipShape(Circle()).padding(1.5).background(Color(uiColor: .systemBackground), in: Circle())
        }
    }
}

struct OathSwapActivityButton: View {
    let model: OathSwapActivityModel
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        let count = model.items.filter(\.isRunning).count
        Button { model.openList() } label: {
            Image(systemName: "clock.arrow.circlepath")
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count, format: .number)
                            .font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 17)
                            .background(OathOnboardingColors.blue, in: Capsule())
                            .fixedSize().offset(x: 7, y: -6)
                    }
                }
        }
        .accessibilityLabel(strings.text(.swapActivityTitle))
        .accessibilityValue(count > 0 ? strings.text(.swapActivityProgress) + " " + count.formatted() : "")
        .accessibilityIdentifier("swap.activity.open")
    }
}

struct OathSwapActivityLine: View {
    let item: OathSwapActivityItem
    let hidden: Bool
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var title: String {
        let format = OathSendAmountFormat(locale: strings.language.locale, currency: item.receipt.details?.currency ?? "USD")
        let pay = hidden ? "••••" : format.number(OathSwapActivityItem.amount(item.receipt.details?.amount, decimals: item.receipt.details?.decimals ?? 0))
        let hero = item.receipt.hero
        let receive = hidden ? "••••" : format.number(OathSwapActivityItem.amount(hero?.atomic,
            decimals: hero?.asset.decimals ?? item.destination?.decimals ?? 0, estimated: hero?.estimated == true))
        let source = item.source?.symbol ?? item.orders.first?.pay ?? ""
        let target = hero?.asset.symbol ?? item.destination?.symbol ?? item.orders.first?.receive ?? ""
        return strings.text(item.isBridge ? .historyBridge : .historySwap) + " " + strings.invariant(pay + " " + source + " → " + receive + " " + target)
    }

    var body: some View {
        HStack(spacing: 10) {
            OathSwapActivityLogo(item: item, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .oathFont(.footnote, weight: .semibold)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: title)
                OathSwapActivityTiming(item: item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Only this small text view ticks; the tab/navigation tree and database do not.
private struct OathSwapActivityTiming: View {
    let item: OathSwapActivityItem
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scene
    var body: some View {
        TimelineView(.periodic(from: .now, by: scene == .active && !item.status.stopsClock ? 1 : 3600)) { context in
            let status = item.displayStatus(now: context.date)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(strings.text(status.headline(bridge: item.isBridge, sourceConfirmed: item.receipt.payWasSent))).foregroundStyle(status.activityColor)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let elapsed = item.elapsed(now: context.date) {
                    Text(verbatim: strings.invariant(elapsed)).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel(strings.text(.swapReceiptElapsed) + " " + elapsed)
                }
            }.oathFont(.caption)
        }
    }
}

struct OathSwapActivityGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26)) }
        else { content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26)) }
    }
}

/// Replaces the button's default release action with mutually exclusive gestures.
/// A recognized drag dismisses in any direction, even if it ends inside the banner.
private struct OathSwapActivityBannerStyle: PrimitiveButtonStyle {
    let dismiss: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10)
                    .exclusively(before: TapGesture())
                    .onEnded { gesture in
                        switch gesture {
                        case .first: dismiss()
                        case .second: configuration.trigger()
                        }
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { configuration.trigger() }
            .accessibilityAction(.escape, dismiss)
    }
}

/// Hosts transient activity banners and user-opened details above the TabView.
struct OathSwapActivityHost: ViewModifier {
    let session: OathWalletSession
    let swapSelected: Bool
    let available: Bool
    let openHistory: (NativeSwapOrder?) -> Void
    let openSwap: (() -> Void)?
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState private var bannerFocused: Bool
    @State private var activitySheet: OathSwapActivityModel.Sheet?
    @State private var historyAfterDismiss: NativeSwapOrder?
    @State private var wantsHistory = false
    @State private var reviewAfterDismiss: (id: String, fresh: OathSwapReview?)?
    private var model: OathSwapActivityModel { session.swapActivity }
    private var walletID: String? { session.isUnlocked && !session.changingWallet && !session.resetting ? session.displayedProfile?.id.uuidString : nil }
    private var observing: String? { scene == .active ? walletID : nil }
    private var canShow: Bool { available && scene == .active && walletID != nil && walletID == model.walletID && !model.reviewVisible }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if canShow, let banner = model.banner, let item = model.bannerItem {
                    Button {
                        if model.isLocal(item.id), item.status == .readyForReview || item.status == .quoteChanged,
                           model.banner?.id == banner.id, model.recovery(for: item.id) != nil, let openSwap {
                            model.dismissBanner(banner.id)
                            model.requestReview(item.id)
                            openSwap()
                        } else { model.openBanner(banner.id) }
                    } label: {
                        OathSwapActivityLine(item: item, hidden: session.balancesHidden)
                            .padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
                    }
                    .buttonStyle(OathSwapActivityBannerStyle { model.dismissBanner(banner.id) })
                    .modifier(OathSwapActivityGlass())
                    .padding(.horizontal, 16).padding(.top, 8).frame(maxWidth: 560)
                    .accessibilityFocused($bannerFocused)
                    .accessibilityIdentifier("swap.activity.banner")
                    .id(banner.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.banner?.id)
            .task(id: observing) {
                guard let observing else { return }
                await model.observe(walletID: observing, session: session)
            }
            .onChange(of: walletID, initial: true) { _, id in model.setWallet(id) }
            .onChange(of: swapSelected, initial: true) { _, _ in
                activitySheet = nil
                model.resetEditorPresentation()
            }
            // Present only a new tap while this host is mounted. Binding the
            // session's previous selection directly could re-present it on entry.
            .onChange(of: model.sheet?.id) { _, _ in activitySheet = model.sheet }
            .onChange(of: canShow, initial: true) { _, allowed in model.setAvailable(allowed) }
            .task(id: model.banner?.id) {
                guard let id = model.banner?.id else { return }
                do {
                    try await Task.sleep(for: .seconds(3))
                    while voiceOver && bannerFocused { try await Task.sleep(for: .milliseconds(300)) }
                    guard !Task.isCancelled else { return }
                    model.dismissBanner(id)
                } catch is CancellationError { return } // Banner replacement/backgrounding cancels the timer.
                catch { OathDiagnostics.record(error, component: "swap", operation: "activity_banner_timer") }
            }
            .sheet(item: $activitySheet, onDismiss: {
                if wantsHistory { openHistory(historyAfterDismiss) }
                wantsHistory = false; historyAfterDismiss = nil
                if let request = reviewAfterDismiss, let openSwap,
                   model.requestReview(request.id, fresh: request.fresh) { openSwap() }
                reviewAfterDismiss = nil
                model.sheetClosed()
            }) { selection in
                OathSwapActivitySheet(session: session, selectedID: selection.transferID, openHistory: { order in
                    historyAfterDismiss = order; wantsHistory = true; model.sheet = nil
                }, review: openSwap == nil ? nil : { id, fresh in
                    reviewAfterDismiss = (id, fresh)
                    model.sheet = nil
                })
                    .oathLanguage(strings.language)
            }
    }

}
