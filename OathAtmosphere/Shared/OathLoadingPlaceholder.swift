import SwiftUI

private struct OathShimmerActiveKey: EnvironmentKey {
    static let defaultValue = true
}
private struct OathShimmerWhileLoadingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Let this flow use placeholders for the shared action labels and remote artwork.
    var oathShimmersWhileLoading: Bool {
        get { self[OathShimmerWhileLoadingKey.self] }
        set { self[OathShimmerWhileLoadingKey.self] = newValue }
    }

    var oathShimmerActive: Bool {
        get { self[OathShimmerActiveKey.self] }
        set { self[OathShimmerActiveKey.self] = newValue }
    }
}

/// Redact the real row, then move a soft opacity highlight through its shapes.
/// No duplicate layout, white overlay, interaction or placeholder announcements.
private struct OathPlaceholderShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var direction
    @Environment(\.oathShimmerActive) private var active

    func body(content: Content) -> some View {
        content.redacted(reason: .placeholder)
            .mask {
                if reduceMotion || !active || scenePhase != .active {
                    Rectangle()
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                        let x = phase * 2.4 - 0.7
                        let center = direction == .rightToLeft ? 1 - x : x
                        LinearGradient(colors: [.black.opacity(0.45), .black, .black.opacity(0.45)],
                                       startPoint: .init(x: center - 0.35, y: 0),
                                       endPoint: .init(x: center + 0.35, y: 0.25))
                    }
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    @ViewBuilder func oathLoadingPlaceholder(_ loading: Bool = true) -> some View {
        if loading { modifier(OathPlaceholderShimmer()) } else { self }
    }
}
