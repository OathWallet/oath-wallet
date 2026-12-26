import CoreText
import SwiftUI

/// Shared balance typography and spacing for Home and Asset Detail.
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

struct OathWalletSummary<Balance: View, Detail: View>: View {
    var topInset: CGFloat = 36
    @ViewBuilder let balance: () -> Balance
    @ViewBuilder let detail: () -> Detail
    @ScaledMetric(relativeTo: .subheadline) private var detailHeight = OathWalletSummaryStyle.detailHeight

    var body: some View {
        VStack(spacing: 12) {
            balance()
            detail().frame(minHeight: detailHeight, alignment: .top)
        }
        .padding(.top, topInset)
        .foregroundStyle(.primary)
        .padding(.horizontal, OathWalletSummaryStyle.horizontalInset)
        .frame(maxWidth: OathWalletSummaryStyle.maximumWidth)
        .frame(maxWidth: .infinity)
    }
}

/// Home and asset details share the transfer buttons. Only an asset can prefill Swap.
struct OathWalletTransferActions: View {
    let identifierPrefix: String
    var receiveEnabled = true
    var onSwap: (() -> Void)? = nil
    let onSend: () -> Void
    let onReceive: () -> Void
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OathActionMetrics.spacing) { buttons }
            VStack(spacing: OathActionMetrics.spacing) { buttons }
        }
        .controlSize(.extraLarge)
        .buttonBorderShape(.capsule)
    }

    @ViewBuilder private var buttons: some View {
        OathButton(action: onSend) {
            Text(strings.text(.send)).fontWeight(.semibold).frame(maxWidth: .infinity)
        }
        .oathGlassButton()
        .accessibilityIdentifier("\(identifierPrefix).send")

        OathButton(action: onReceive) {
            Text(strings.text(.receive)).fontWeight(.semibold).frame(maxWidth: .infinity)
        }
        .oathGlassButton(prominent: true)
        .tint(OathOnboardingColors.blue)
        .disabled(!receiveEnabled)
        .accessibilityIdentifier("\(identifierPrefix).receive")

        if let onSwap {
            OathButton(action: onSwap) {
                Label(strings.text(.historySwap), systemImage: "arrow.left.arrow.right")
                    .labelStyle(.iconOnly)
            }
            .oathGlassButton()
            .buttonBorderShape(.circle)
            .accessibilityIdentifier("\(identifierPrefix).swap")
        }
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
