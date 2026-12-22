import SwiftUI

private enum OathHomeTab: Hashable { case wallet, swap }
private struct Profile { let id: UUID; var revision = 0 }
private struct Vault { func database() async throws {} }
private struct OathWalletSession {
    let isUnlocked = true, changingWallet = false, resetting = false, balancesHidden = false
    let vault = Vault()
}
private struct OathAssetRoute: Hashable {}
private struct OathAssetDetailScreen: View {
    let route: OathAssetRoute
    let session: OathWalletSession
    var body: some View { Text("Asset") }
    func oathLanguage(_ language: String) -> some View { self }
}
private struct NativeSwapOrder: Hashable { let walletID: String }
// PRODUCTION_ROUTE
private struct OathHistoryFilterSelection {}
private struct Entry { let networkID = "ethereum"; let wallet: String }
private struct Holding {}
private struct Snapshot { let currency: String }
private struct Item: Identifiable {
    let id = "shared-transaction"
    let entry: Entry
    let holding = Holding()
    var receipt: Snapshot? { nil }
}
private struct Model { let items: [Item]; let displayCurrency = "USD" }
private enum OathImportChain: String { case ethereum; var name: String { "Ethereum" } }
private enum Wallets {
    static let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static func name(_ id: String) -> String { id == first.uuidString ? "Wallet 1" : "Wallet 2" }
}

private struct OathTransactionDetailScreen: View {
    let item: Item
    let currency: String
    let balancesHidden: Bool
    let loadDatabase: @Sendable () async throws -> Void
    var body: some View {
        Text(item.entry.wallet + " receipt").accessibilityIdentifier("receipt")
            .navigationTitle("Transaction details")
    }
}

private struct OathSubmittedTransactionDetail: View {
    let order: NativeSwapOrder
    let session: OathWalletSession
    var body: some View {
        OathTransactionDetailScreen(item: .init(entry: .init(wallet: Wallets.name(order.walletID))), currency: "USD", balancesHidden: session.balancesHidden, loadDatabase: session.vault.database)
    }
}

private struct OathChainActivityScreen: View {
    let walletID: String
    let session: OathWalletSession
    let query: String
    let isVisible: Bool
    let filterSelection: Binding<OathHistoryFilterSelection>
    @State private var selected: Item?
    private var model: Model { .init(items: [.init(entry: .init(wallet: Wallets.name(walletID)))]) }

    var body: some View {
        List {
            Text(Wallets.name(walletID) + " history").accessibilityIdentifier("history.wallet")
            Button("Received USDC") { selected = model.items[0] }
                .accessibilityIdentifier("transaction.row")
        }
        .navigationTitle("History")
        // PRODUCTION_DESTINATION
    }
}

// PRODUCTION_HISTORY_CONTENT

private struct Strings {
    let language = "en"
    enum Key { case searchTransactions }
    func text(_ key: Key) -> String { "Search transactions" }
}

private struct Probe: View {
    @State private var profile: Profile? = .init(id: Wallets.first)
    @State private var selectedTab = OathHomeTab.wallet
    @State private var historyQuery = ""
    @State private var historyFilters = OathHistoryFilterSelection()
    @State private var walletPath: [OathHomeRoute] = []
    private let session = OathWalletSession()
    private let strings = Strings()
    private var historyVisible: Bool { selectedTab == .wallet && walletPath.first == .history }
    private var accountScopeIdentity: String { profile?.id.uuidString ?? "" }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Wallet", systemImage: "wallet.bifold", value: OathHomeTab.wallet) {
                NavigationStack(path: $walletPath) {
                    Text(Wallets.name(profile!.id.uuidString)).accessibilityIdentifier("active.wallet")
                        .navigationTitle("Wallet")
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("History") { openHistory(nil) }.accessibilityIdentifier("home.history")
                            }
                        }
                        .navigationDestination(for: OathHomeRoute.self, destination: walletDestination)
                }
            }
            Tab("Swap", systemImage: "arrow.left.arrow.right", value: OathHomeTab.swap) {
                Button("View receipt") { openHistory(NativeSwapOrder(walletID: profile!.id.uuidString)) }
            }
        }
        // Fixture-only controls exercise account changes while a receipt is open.
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Switch wallet") {
                    profile = .init(id: profile?.id == Wallets.first ? Wallets.second : Wallets.first)
                }.accessibilityIdentifier("switch.wallet")
                Button("Refresh same wallet") { profile?.revision += 1 }
                    .accessibilityIdentifier("refresh.wallet")
            }
        }
        .onChange(of: profile?.id) { _, _ in
            walletPath.removeAll()
            historyQuery = ""
            historyFilters = .init()
        }
    }

    // PRODUCTION_NAVIGATION
}

@main struct WalletHistoryNavigationProbe: App {
    var body: some Scene { WindowGroup { Probe() } }
}
