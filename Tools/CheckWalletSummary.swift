import AppKit
import CoreText
import Observation
import SwiftUI

// Exercise the production views with native buttons and no device haptics.
@MainActor func OathButton<Label: View>(action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> Button<Label> {
    Button(action: action, label: label)
}

enum SummaryStringKey { case balanceHidden, send, receive, historySwap }
struct SummaryLocalizer: Sendable {
    var rtl = false
    func text(_ key: SummaryStringKey) -> String {
        switch key {
        case .balanceHidden: "Balance hidden"
        case .send: rtl ? "إرسال" : "Send"
        case .receive: rtl ? "استلام" : "Receive"
        case .historySwap: rtl ? "مبادلة" : "Swap"
        }
    }
}
private struct SummaryLocalizerKey: EnvironmentKey { static let defaultValue = SummaryLocalizer() }
extension EnvironmentValues {
    var oathLocalizer: SummaryLocalizer {
        get { self[SummaryLocalizerKey.self] }
        set { self[SummaryLocalizerKey.self] = newValue }
    }
}

private func currency(_ value: Decimal, code: String = "USD", locale: String = "en_US") -> AttributedString {
    value.formatted(.currency(code: code).locale(Locale(identifier: locale)).precision(.fractionLength(2)).attributed)
}

@main struct CheckWalletSummary {
    @MainActor static func main() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fontURL = root.appendingPathComponent("OathApp/Resources/Inter-Bold.ttf")
        precondition(CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil), "Could not register bundled Inter Bold")
        if CommandLine.arguments.contains("--animations-only") {
            print("Passed \(verifyBalanceUpdates()) balance display checks on the Mac host.")
            return
        }
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            checks += 1
        }
        func sameConcealedPixels(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Bool {
            guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return false }
            // Consecutive ImageRenderer snapshots can differ by one 8-bit color
            // level at the same antialiased asterisk edge. Keep exact pixel
            // positions and alpha; permit only that color quantization error.
            let tolerance = 1.0 / 255.0 + 0.000001
            for y in 0..<a.pixelsHigh {
                for x in 0..<a.pixelsWide {
                    guard let first = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          let second = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          first.alphaComponent == second.alphaComponent,
                          abs(first.redComponent - second.redComponent) <= tolerance,
                          abs(first.greenComponent - second.greenComponent) <= tolerance,
                          abs(first.blueComponent - second.blueComponent) <= tolerance else { return false }
                }
            }
            return true
        }
        for (code, locale, expectedFraction) in [("USD", "en_US", ".36"), ("EUR", "de_DE", ",36"),
                                                  ("EUR", "fr_FR", ",36"), ("JOD", "ar_EG@numbers=arab", "٫٣٦"),
                                                  ("INR", "en_IN", ".36")] {
            let amount = currency(-1234567.36, code: code, locale: locale)
            let styled = OathWalletSummaryStyle.balance(amount)
            check(styled.characters.elementsEqual(amount.characters), "Styling changed the localized amount for \(locale)")
            let small = styled.runs.filter { $0.font == OathWalletSummaryStyle.fractionBalanceFont }
                .map { String(styled[$0.range].characters) }.joined()
            check(small == expectedFraction, "Unexpected small numerals or separator for \(locale): \(small)")
        }

        let reference = ImageRenderer(content: OathWalletBalance(value: currency(293.36), concealed: false).frame(width: 440))
        reference.scale = 3
        let balanceImage = NSBitmapImageRep(cgImage: reference.cgImage!)
        // Consecutive columns of ink isolate the seven glyphs in the reference amount.
        var glyphs: [CGRect] = []
        var glyph = CGRect.null
        for x in 0..<balanceImage.pixelsWide {
            var column = CGRect.null
            for y in 0..<balanceImage.pixelsHigh where (balanceImage.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                column = column.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
            if !column.isNull {
                glyph = glyph.union(column)
            } else if !glyph.isNull {
                glyphs.append(glyph)
                glyph = .null
            }
        }
        check(glyphs.count == 7, "Reference amount must display seven distinct glyphs")
        let whole = glyphs[3], fraction = glyphs[5] // Compare the two threes.
        check(abs(whole.height - 140) <= 2 && abs(fraction.height - 96) <= 2, "Balance numeral sizes differ from reference")
        check(abs(whole.maxY - fraction.maxY) <= 2, "Whole and fractional digits need a common baseline")
        check(abs(glyphs[6].maxX - glyphs[0].minX - 658) <= 5, "Balance numeral spacing differs from reference")

        func bounds(_ bitmap: NSBitmapImageRep, name: String, matching: (NSColor) -> Bool) -> CGRect {
            var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh, maxX = -1, maxY = -1
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matching(color) else { continue }
                    minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
                }
            }
            if maxX < minX || maxY < minY {
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/oath-summary-probe-failed.png"))
                preconditionFailure("Missing rendered \(name); saved /tmp/oath-summary-probe-failed.png")
            }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
        func render(asset: Bool, width: CGFloat, rtl: Bool, size: DynamicTypeSize,
                    value: Decimal, concealed: Bool = false, homeInset: CGFloat = 16) -> NSBitmapImageRep {
            let summary = OathWalletSummary(topInset: asset ? 36 : homeInset) {
                OathWalletBalance(value: currency(value, code: rtl ? "JOD" : "USD", locale: rtl ? "ar_JO" : "en_US"),
                                  concealed: concealed, title: asset ? (rtl ? "إجمالي الرصيد" : "Total Balance") : nil)
            } detail: {
                if asset {
                    Text("4.99 USDT").font(.title3).foregroundStyle(.red)
                } else {
                    Text("-$0.01 (0.01%) Today").font(.subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 8).foregroundStyle(.red)
                }
            }
            let view = summary.frame(width: width).background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                .environment(\.dynamicTypeSize, size)
                .environment(\.scenePhase, .inactive)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return NSBitmapImageRep(cgImage: renderer.cgImage!)
        }

        NSApplication.shared.setActivationPolicy(.prohibited)
        for rtl in [false, true] {
            for scheme: ColorScheme in [.light, .dark] {
                // A text action should paint only its label, even inside a glass-styled group.
                let textAction = Button {} label: {
                    Text(rtl ? "المزيد من الخيارات" : "More Options")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .oathActionStyle(.text)
                .oathGlassButton()
                .frame(width: 272)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                .environment(\.colorScheme, scheme)
                let image = NSBitmapImageRep(cgImage: ImageRenderer(content: textAction).cgImage!)
                let ink = bounds(image, name: "text action") { $0.alphaComponent > 0.05 }
                check(ink.minX > 12 && ink.maxX < 260 && ink.minY > 4 && ink.maxY < 48,
                      "The text action drew a button surface around its label")
                check(NSHostingView(rootView: textAction).fittingSize.height == 52,
                      "The text action added native button insets")
                for appearance: OathActionAppearance in [.primary, .secondary, .destructiveSecondary, .text] {
                    func buttonHeight(disabled: Bool) -> CGFloat {
                        let button = Button {} label: {
                            Text(rtl ? "متابعة" : "Continue").frame(maxWidth: .infinity)
                        }
                        .oathActionStyle(appearance)
                        .disabled(disabled)
                        .frame(width: 272)
                        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                        .environment(\.colorScheme, scheme)
                        return NSHostingView(rootView: button).fittingSize.height
                    }
                    let height = buttonHeight(disabled: false)
                    check(height > 0 && height == buttonHeight(disabled: true), "Disabling \(appearance) resized the button")
                }
                func actionHeight(_ width: CGFloat, asset: Bool, receiveEnabled: Bool = true) -> CGFloat {
                    let view = OathWalletTransferActions(identifierPrefix: asset ? "asset" : "home",
                                                         receiveEnabled: receiveEnabled, onSwap: asset ? {} : nil,
                                                         onSend: {}, onReceive: {})
                        .frame(width: width)
                        .environment(\.oathLocalizer, SummaryLocalizer(rtl: rtl))
                        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                        .environment(\.colorScheme, scheme)
                    return NSHostingView(rootView: view).fittingSize.height
                }
                let homeRow = actionHeight(400, asset: false)
                let assetRow = actionHeight(400, asset: true)
                // On macOS the native circular glass button can be one point taller than a capsule.
                check(homeRow > 0 && abs(homeRow - assetRow) <= 1, "The swap icon changed the row height")
                check(assetRow == actionHeight(400, asset: true, receiveEnabled: false), "Disabling Receive resized the row")
                check(assetRow == actionHeight(272, asset: true), "The compact asset row should fit all three buttons")
                check(actionHeight(96, asset: false) >= 2 * homeRow, "Home buttons must stack when their labels cannot fit")
                check(actionHeight(96, asset: true) >= 3 * homeRow, "All three asset actions must stack when needed")
            }
        }

        for width: CGFloat in [320, 430, 700] {
            for rtl in [false, true] {
                for size: DynamicTypeSize in [.large, .accessibility3] {
                    let value = Decimal(string: "123456789.12")!
                    let home = render(asset: false, width: width, rtl: rtl, size: size, value: value)
                    let asset = render(asset: true, width: width, rtl: rtl, size: size, value: value)
                    let hidden = render(asset: false, width: width, rtl: rtl, size: size,
                                        value: value, concealed: true)
                    let hiddenShort = render(asset: false, width: width, rtl: rtl, size: size,
                                             value: 0, concealed: true)
                    check(hidden.pixelsHigh == home.pixelsHigh, "Hiding the balance changes the Home header height")
                    check(sameConcealedPixels(hidden, hiddenShort),
                          "Hidden header reveals information about amount length or digits")
                    if width == 320 {
                        let smallHolding = render(asset: false, width: width, rtl: rtl, size: size, value: 1)
                        check(home.pixelsHigh == smallHolding.pixelsHigh, "Fitting a wider total shifts the asset list")
                    }
                    // Semantic primary text on macOS is slightly dimmer than literal white.
                    let primary: (NSColor) -> Bool = { $0.redComponent > 0.7 && $0.greenComponent > 0.7 && $0.blueComponent > 0.7 }
                    let balance = bounds(home, name: "Home balance", matching: primary)
                    let assetBalance = bounds(asset, name: "asset balance", matching: primary)
                    let removedTopSpace = CGFloat(asset.pixelsHigh - home.pixelsHigh)
                    check(removedTopSpace > 20, "Home unexpectedly reserves space for the asset title or inline actions")
                    check(balance.offsetBy(dx: 0, dy: removedTopSpace) == assetBalance,
                          "Removing Home's title changes balance size or horizontal alignment")
                    if size == .large && width == 430 && !rtl {
                        let unpadded = render(asset: false, width: width, rtl: rtl, size: size,
                                              value: value, homeInset: 0)
                        check(bounds(unpadded, name: "Unpadded balance", matching: primary).offsetBy(dx: 0, dy: 16) == balance,
                              "Home must add exactly 16 points above the balance")
                    }
                    check(balance.minX >= 24 && balance.maxX <= width - 24, "Long balance escapes shared margins")
                    let red: (NSColor) -> Bool = { $0.redComponent > 0.65 && $0.greenComponent < 0.45 }
                    let detail = bounds(asset, name: "asset quantity", matching: red)
                    check(assetBalance.maxY < detail.minY, "Large text overlaps the asset quantity")
                    check(CGFloat(asset.pixelsHigh) - detail.maxY < 44, "Asset Detail retained an empty action row")
                }
            }
        }
        // Five fixed neutral-gray glyphs for balances; three for the compact
        // change pill. Check actual rendered pixels, not implementation strings.
        for style: OathBalanceMaskStyle in [.amount, .secondary, .detail, .hero, .receipt, .compact] {
            func mask(_ value: String) -> NSBitmapImageRep {
                let renderer = ImageRenderer(content: Text(value).foregroundStyle(.red)
                    .oathBalanceConcealed(true, style: style)
                    .environment(\.scenePhase, .inactive))
                renderer.scale = 3
                return NSBitmapImageRep(cgImage: renderer.cgImage!)
            }
            let short = mask("$0"), long = mask("-$123,456,789.12")
            check(short.representation(using: .png, properties: [:]) == long.representation(using: .png, properties: [:]),
                  "Hidden amount affects the mask")
            var runs = 0, wasOccupied = false, grayPixels = 0
            for x in 0..<short.pixelsWide {
                var occupied = false
                for y in 0..<short.pixelsHigh {
                    // Inspect encoded components directly; converting AppKit's
                    // bitmap color to a second profile changes the gray's gamma.
                    guard let color = short.colorAt(x: x, y: y), color.alphaComponent > 0.95 else { continue }
                    occupied = true
                    if abs(color.redComponent - 0.522) < 0.03,
                       abs(color.greenComponent - color.redComponent) < 0.01,
                       abs(color.blueComponent - color.redComponent) < 0.01 { grayPixels += 1 }
                    else { preconditionFailure("Hidden amount is not the neutral reference gray") }
                }
                if occupied && !wasOccupied { runs += 1 }
                wasOccupied = occupied
            }
            check(runs == (style == .compact ? 3 : 5), "Wrong number of visible mask glyphs")
            check(grayPixels > 30, "Missing or invisible balance mask")
        }
        let preview = VStack(spacing: 20) {
            OathWalletBalance(value: currency(354.12), concealed: true, title: "Total Balance")
                .foregroundStyle(.primary).padding(24).background(.white)
            HStack {
                Text("Bitcoin").foregroundStyle(.black)
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text("$354.12").oathBalanceConcealed(true)
                    Text("0.00556706 BTC").oathBalanceConcealed(true, style: .secondary)
                }
            }.padding(20)
        }.frame(width: 393).padding(.vertical, 20).background(.white)
            .environment(\.colorScheme, .light)
            .environment(\.scenePhase, .inactive)
        let previewRenderer = ImageRenderer(content: preview)
        previewRenderer.scale = 2
        let previewBitmap = NSBitmapImageRep(cgImage: previewRenderer.cgImage!)
        try! previewBitmap.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: "/tmp/oath-balance-mask-preview.png"))
        checks += verifyBalanceUpdates()
        print("Passed \(checks) shared button, wallet header and balance display checks on the Mac host.")
    }

    @MainActor static func verifyBalanceUpdates() -> Int {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let state = BalanceProbeState()
        let host = NSHostingView(rootView: BalanceProbe(state: state))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 430, height: 150),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        func frame() -> Data {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap.representation(using: .png, properties: [:])!
        }
        func frames(_ count: Int) -> Set<Data> { Set((0..<count).map { _ in frame() }) }

        let zero = frame()
        check(frames(10) == [zero], "A fresh wallet must display a steady zero")
        state.value = 405.12
        let funded = frame()
        check(funded != zero && frames(12) == [funded], "A new fiat balance must appear directly")
        state.value = 789.34
        check(frame() != funded, "The updated amount must be visible")
        withAnimation(.linear(duration: 0.45)) { state.value = 405.12 }
        check(frames(12) == [funded], "An animation in the surrounding screen must not animate a balance change")
        state.quantity = "١٢٫٣٤ 1INCH"
        let withQuantity = frame()
        check(withQuantity != funded && frames(12) == [withQuantity], "A new token quantity must appear directly")
        state.value = 0
        state.quantity = "0 1INCH"
        check(frames(12) == [zero], "A refreshed balance must return directly to the initial zero")

        state.hidden = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        let mask = frame()
        check(mask != zero && frames(36) == [mask], "The concealed balance must remain still")
        state.value = 405.12
        state.quantity = "١٢٫٣٤ 1INCH"
        check(frames(6) == [mask], "An update must not expose a concealed balance")
        state.phase = .inactive
        check(frames(6) == [mask], "An inactive scene must retain the privacy mask")
        state.phase = .active
        check(frames(8) == [mask], "Returning to the foreground must retain the privacy mask")
        state.hidden = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        check(frames(8) == [withQuantity], "Revealing the balance must display the latest values")
        state.hidden = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        check(frames(8) == [mask], "Hiding the balance again must restore the same mask")
        return checks
    }
}

@MainActor @Observable private final class BalanceProbeState {
    var value: Decimal = 0
    var quantity = "0 1INCH"
    var hidden = false
    var phase = ScenePhase.active
}

private struct BalanceProbe: View {
    let state: BalanceProbeState
    var body: some View {
        VStack {
            OathWalletBalance(value: currency(state.value), concealed: state.hidden, title: "Total Balance")
            OathBalanceText(value: state.quantity, font: .title3)
                .oathBalanceConcealed(state.hidden, style: .detail)
        }
        .foregroundStyle(.white)
        .frame(width: 430, height: 150).background(.black)
        .contentTransition(.opacity)
        .environment(\.colorScheme, .dark)
        .environment(\.scenePhase, state.phase)
    }
}
