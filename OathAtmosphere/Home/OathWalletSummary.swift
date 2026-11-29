import CoreText
import SwiftUI

/// Shared visual contract for Home and asset details. Screens supply data and
/// actions, with optional insets for the compact, title-free Home header.
enum OathWalletSummaryStyle {
    static let horizontalInset: CGFloat = 24
    static let maximumWidth: CGFloat = 700
    static let detailHeight: CGFloat = 44
    // The reference's whole and fractional threes are 140 and 96 pixels tall at 3×.
    static let wholeBalanceFont = balanceFont(size: 63.25)
    static let fractionBalanceFont = balanceFont(size: 43.25)

    private static func balanceFont(size: CGFloat) -> Font {
        // Inter's cv09 selects the flat-topped numeral three.
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: "Inter-Bold",
            kCTFontFeatureSettingsAttribute: [[kCTFontOpenTypeFeatureTag: "cv09", kCTFontOpenTypeFeatureValue: 1]]
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        return Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
    }

    static func balance(_ amount: AttributedString) -> AttributedString {
        var styled = amount
        styled.font = wholeBalanceFont
        for run in amount.runs where run.numberPart == .fraction || run.numberSymbol == .decimalSeparator {
            styled[run.range].font = fractionBalanceFont
        }
        return styled
    }
}

struct OathWalletSummary<Balance: View, Detail: View, Send: View, Receive: View, AdditionalAction: View>: View {
    let topInset: CGFloat
    let bottomInset: CGFloat
    @ViewBuilder let balance: () -> Balance
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let send: () -> Send
    @ViewBuilder let receive: () -> Receive
    @ViewBuilder let additionalAction: () -> AdditionalAction
    @ScaledMetric(relativeTo: .subheadline) private var detailHeight = OathWalletSummaryStyle.detailHeight

    init(topInset: CGFloat = 36, bottomInset: CGFloat = 40,
         @ViewBuilder balance: @escaping () -> Balance, @ViewBuilder detail: @escaping () -> Detail,
         @ViewBuilder send: @escaping () -> Send, @ViewBuilder receive: @escaping () -> Receive,
         @ViewBuilder additionalAction: @escaping () -> AdditionalAction) {
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.balance = balance; self.detail = detail
        self.send = send; self.receive = receive; self.additionalAction = additionalAction
    }

    init(topInset: CGFloat = 36, bottomInset: CGFloat = 40,
         @ViewBuilder balance: @escaping () -> Balance, @ViewBuilder detail: @escaping () -> Detail,
         @ViewBuilder send: @escaping () -> Send, @ViewBuilder receive: @escaping () -> Receive) where AdditionalAction == EmptyView {
        self.init(topInset: topInset, bottomInset: bottomInset, balance: balance, detail: detail,
                  send: send, receive: receive, additionalAction: { EmptyView() })
    }

    var body: some View {
        OathWalletSummaryLayout(topInset: topInset, bottomInset: bottomInset) {
            VStack(spacing: 12) {
                balance()
                // Keep the shared height below the detail, not between balances.
                detail().frame(minHeight: detailHeight, alignment: .top)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OathActionMetrics.spacing) { send(); receive(); additionalAction() }
                VStack(spacing: OathActionMetrics.spacing) { send(); receive(); additionalAction() }
            }
            .oathActionArea(existingInset: OathWalletSummaryStyle.horizontalInset)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, OathWalletSummaryStyle.horizontalInset)
        .frame(maxWidth: OathWalletSummaryStyle.maximumWidth)
        .frame(maxWidth: .infinity)
    }
}

struct OathBalanceText: View {
    let value: String
    let font: Font

    var body: some View {
        Text(verbatim: value)
            .font(font.monospacedDigit())
            .contentTransition(.identity)
            .lineLimit(1, reservesSpace: true)
            .minimumScaleFactor(0.5)
    }
}

struct OathWalletBalance: View {
    let value: AttributedString
    let concealed: Bool
    var valueIdentifier = "home.balanceValue"
    var title: String? = nil

    var body: some View {
        VStack(spacing: 4) {
            if let title {
                Text(verbatim: title)
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(valueIdentifier).title")
            }
            Text(OathWalletSummaryStyle.balance(value))
                .tracking(-1.5)
                .contentTransition(.identity)
                .lineLimit(1, reservesSpace: true)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
                .oathBalanceConcealed(concealed, style: .hero)
                .frame(height: OathBalanceMaskStyle.hero.lineHeight)
                .accessibilityIdentifier(valueIdentifier)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, alignment: .center)
        .contentShape(Rectangle())
        .animation(nil, value: value)
    }
}
