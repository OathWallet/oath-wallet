import SwiftUI

/// Build a large, structurally stable subtree when SwiftUI evaluates its body.
/// The parent stores only a closure, keeping nested view values and their
/// generic metadata off the parent's construction stack in Debug builds.
struct OathDeferredView: View {
    private let build: () -> AnyView

    init<Content: View>(@ViewBuilder _ content: @escaping () -> Content) {
        build = { AnyView(content()) }
    }

    var body: some View { build() }
}
