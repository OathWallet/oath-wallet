import SwiftUI

// Isolated native-search reproduction: no vault, network, telemetry, or real
// wallet data. Uses the app's tab behavior and navigation chrome.
@main struct SearchFixtureApp: App {
    var body: some Scene { WindowGroup { Fixture() } }
}

private struct Fixture: View {
    @State private var tab = OathHomeTab.wallet
    private enum Route: Hashable { case asset(Int), history }
    @State private var assetQuery = ""
    @State private var historyQuery = ""
    @State private var searchPresented = false
    @State private var walletPath: [Route] = []

    var body: some View {
        tabs.modifier(OathHomeTabBehavior(browserSelected: false))
        .onChange(of: tab) { _, value in
            if value != .search { searchPresented = false }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab(value: .wallet) {
                NavigationStack(path: $walletPath) {
                    content(title: "Wallet", query: "")
                        .background(OathSearchTabTransition())
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("History", systemImage: "clock.arrow.circlepath") { walletPath = [.history] }
                                    .accessibilityIdentifier("home.history")
                            }
                        }
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case .history:
                                content(title: "History", query: historyQuery)
                                    .searchable(text: $historyQuery, placement: .navigationBarDrawer(displayMode: .always),
                                                prompt: "Search transactions")
                                    .toolbar(.hidden, for: .tabBar)
                            case .asset(let index):
                                Text("Details \(index)")
                                    .toolbar(.hidden, for: .tabBar)
                                    .oathNativeLocalization()
                            }
                        }
                }
            } label: { Image(systemName: "wallet.bifold") }
            .accessibilityLabel("Wallet")
            Tab(value: .search, role: .search) {
                NavigationStack { content(title: "Assets", query: assetQuery, selectingAsset: true) }
                    .searchable(text: $assetQuery, isPresented: $searchPresented, prompt: "Search assets or contract address")
            } label: { Image(systemName: "magnifyingglass") }
            .accessibilityLabel("Search")
        }
    }

    private func content(title: String, query: String, selectingAsset: Bool = false) -> some View {
        ScrollView {
            LazyVStack {
                ForEach((0..<100).filter { query.isEmpty || "Token \($0)".contains(query) }, id: \.self) { index in
                    if selectingAsset {
                        Button {
                            searchPresented = false
                            assetQuery = ""
                            walletPath = [.asset(index)]
                            tab = .wallet
                        } label: { Text("Token \(index)").frame(maxWidth: .infinity, minHeight: 60) }
                    } else {
                        NavigationLink(value: Route.asset(index)) { Text("Token \(index)").frame(maxWidth: .infinity, minHeight: 60) }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .oathNativeLocalization()
    }
}

// Minimal localization dependencies for the production navigation modifier.
enum OathLanguage {
    case english, arabic
    var isRightToLeft: Bool { self == .arabic }
}
enum OathStringKey { case back }
struct OathLocalizer {
    init(_ language: OathLanguage) {}
    func text(_ key: OathStringKey) -> String { "Back" }
}
private struct LanguageKey: EnvironmentKey { static let defaultValue = OathLanguage.english }
extension EnvironmentValues {
    var oathLanguage: OathLanguage {
        get { self[LanguageKey.self] }
        set { self[LanguageKey.self] = newValue }
    }
}
@MainActor enum OathLayoutDirection {
    static func apply(_ language: OathLanguage, to controller: UIViewController) {
        controller.traitOverrides.layoutDirection = language == .arabic ? .rightToLeft : .leftToRight
        apply(language, to: controller.view)
    }
    static func apply(_ language: OathLanguage, to view: UIView) {
        view.traitOverrides.layoutDirection = language == .arabic ? .rightToLeft : .leftToRight
        view.semanticContentAttribute = language == .arabic ? .forceRightToLeft : .forceLeftToRight
    }
}
@MainActor enum OathKeyboardAccessory {
    static func removeFromSearch(_ field: UISearchTextField) {}
}
