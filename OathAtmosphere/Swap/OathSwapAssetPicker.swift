import SwiftUI
import OathDiagnostics

struct OathSwapAssetPicker: View {
    private typealias Key = OathSwapAsset.WalletKey

    let networks: [OathSwapNetwork]
    let side: OathSwapDraft.Side
    let selected: OathSwapAsset?
    let excluded: OathSwapAsset?
    let balances: OathSwapPickerBalances
    let balancesHidden: Bool
    let currency: String
    let exchangeRate: Decimal?
    let catalog: OathLiFiCatalog
    let select: (OathSwapAsset) -> Void

    @Environment(\.oathLocalizer) private var strings
    @AppStorage private var savedNetwork: String
    private let initialNetworkID: UInt64?
    private let availableIDs: Set<UInt64>
    @State private var query = ""
    @State private var retry = 0
    @State private var failed = false
    @State private var loading = true
    private let starter: [Key: OathSwapAsset]
    @State private var walletListings: [UInt64: [Key: OathSwapAsset]] = [:]
    @State private var walletDetails: [Key: OathSwapAsset] = [:]
    @State private var loadedNetwork: UInt64?
    @State private var networkAssets: [OathSwapAsset] = []
    @State private var results: [OathSwapAsset] = []
    @State private var visibleRowCount = 100
    @State private var displayed: Filter?
    @State private var revision = 0
    @State private var search = OathSwapWalletSearch()
    @State private var restoredNetworkPosition = false

    init(networks: [OathSwapNetwork], initial: OathSwapNetwork, side: OathSwapDraft.Side,
         selected: OathSwapAsset?, excluded: OathSwapAsset?, balances: OathSwapPickerBalances, balancesHidden: Bool,
         currency: String, exchangeRate: Decimal?, suggested: [UInt64: [OathSwapAsset]], catalog: OathLiFiCatalog,
         select: @escaping (OathSwapAsset) -> Void) {
        self.networks = networks
        self.side = side
        self.selected = selected
        self.excluded = excluded
        self.balances = balances
        self.balancesHidden = balancesHidden
        self.currency = currency
        self.exchangeRate = exchangeRate
        self.catalog = catalog
        self.select = select
        let availableIDs = Set(networks.map(\.id))
        self.availableIDs = availableIDs
        let hasWalletRows = balances.walletOrder.contains { availableIDs.contains($0.networkID) && $0 != excluded?.walletKey }
        initialNetworkID = hasWalletRows ? nil : initial.id
        _savedNetwork = AppStorage(wrappedValue: "", OathSwapPickerPreference.key(for: side))
        var starter: [Key: OathSwapAsset] = [:]
        for network in networks {
            let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            starter[native.walletKey] = native
            for asset in suggested[network.id] ?? [] { starter[asset.walletKey] = asset }
        }
        self.starter = starter
    }

    private struct Load: Equatable {
        let network: UInt64?
        let searchesCatalog: Bool
        let walletTokens: Set<Key>
        let retry: Int
    }

    private struct Filter: Equatable {
        let network: UInt64?
        let query: String
        let balances: UUID
        let excluded: String?
        let revision: Int
    }

    // Wallet is a persistent selection too. Searching never rewrites the user's filter.
    private var networkID: UInt64? {
        OathSwapPickerPreference.networkID(saved: savedNetwork, available: networks.map(\.id), fallback: initialNetworkID)
    }
    private var network: OathSwapNetwork? { networks.first { $0.id == networkID } }
    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchesCatalog: Bool { networkID == nil && !searchText.isEmpty }
    private var format: OathAssetAmountFormat {
        OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: currency)
    }
    private var request: Load {
        let keys = networkID == nil ? balances.walletOrder.filter { availableIDs.contains($0.networkID) && $0.reference != "native" && $0 != excluded?.walletKey } : []
        return Load(network: networkID, searchesCatalog: searchesCatalog,
                    walletTokens: Set(keys), retry: retry)
    }
    private var filter: Filter {
        .init(network: networkID, query: searchText, balances: balances.revision, excluded: excluded?.id, revision: revision)
    }

    var body: some View {
        pickerWithTopBar
        .background(Color(uiColor: OathSurfaceColors.groupedCanvas))
        .navigationTitle(strings.text(side == .pay ? .pay : .receive))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(strings.text(.searchTitle)))
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .onChange(of: searchText) { _, _ in visibleRowCount = 100 }
        .onChange(of: networkID) { _, _ in visibleRowCount = 100 }
        .task(id: request) { [request] in
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(network?.chain.id ?? "wallet") { await load(request) }
            }
        }
        .task(id: filter) { [filter] in
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(network?.chain.id ?? "wallet") { await searchAssets(filter) }
            }
        }
    }

    @ViewBuilder private var pickerWithTopBar: some View {
        if #available(iOS 26, *) {
            pickerContent.safeAreaBar(edge: .top, spacing: 0) { networkList }
        } else {
            pickerContent.safeAreaInset(edge: .top, spacing: 0) { networkList.background(.bar) }
        }
    }

    private var pickerContent: some View {
        VStack(spacing: 0) {
            // No catalog scans or address decoding run in a List/navigation update.
            // Clearing search immediately removes unheld results while the worker catches up.
            let sameScope = displayed?.network == networkID &&
                (networkID != nil || displayed?.query.isEmpty == searchText.isEmpty)
            assetList(sameScope ? results : [], waiting: loading || displayed != filter)
            if failed { OathSwapLoadError(title: .swapCatalogUnavailable) { retry += 1 } }
        }
    }

    private func searchAssets(_ filter: Filter) async {
        do {
            let rows: [OathSwapAsset]
            if let network = filter.network {
                let listing = loadedNetwork == network ? networkAssets : []
                rows = try await search.networkAssets(balances: balances, network: network, listing: listing,
                    details: walletDetails, excluding: filter.excluded, query: filter.query, catalog: catalog)
            } else if !filter.query.isEmpty {
                rows = try await search.catalogAssets(balances: balances, networks: networks, starter: starter,
                    listings: walletListings, details: walletDetails, excluding: filter.excluded, query: filter.query, catalog: catalog)
            } else {
                rows = try await search.assets(balances: balances, starter: starter, listings: walletListings,
                    details: walletDetails, excluding: filter.excluded, query: filter.query, networks: availableIDs)
            }
            guard !Task.isCancelled, self.filter == filter else { return }
            results = rows
            displayed = filter
        } catch is CancellationError { } // Navigation and newer queries supersede this work.
        catch {
            guard !Task.isCancelled else { return }
            OathDiagnostics.record(error, component: "swap", operation: "search_wallet_assets")
        }
    }

    @ViewBuilder private var networkList: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8) { networkScroller }
        } else {
            networkScroller
        }
    }

    private var networkScroller: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    networkButton(nil)
                    ForEach(networks) { networkButton($0) }
                }
                .padding(.vertical, 6)
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear {
                guard !restoredNetworkPosition else { return }
                restoredNetworkPosition = true
                // Reveal the saved filter only on entry, moving the minimum
                // distance needed. Tapping a network never changes the offset.
                proxy.scrollTo(networkID.map(String.init) ?? OathSwapPickerPreference.wallet)
            }
        }
        // The native safe-area bar extends the navigation/search scroll edge;
        // don't add a separate frosted background or place this inside the asset list.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strings.text(.tokenNetwork))
        .accessibilityIdentifier("swap.networkFilter")
    }

    private func networkButton(_ item: OathSwapNetwork?) -> some View {
        let active = networkID == item?.id
        let id = item.map { String($0.id) } ?? OathSwapPickerPreference.wallet
        let button = OathButton(feedback: .selection) { savedNetwork = id } label: {
            HStack(spacing: 6) {
                if let item {
                    OathNetworkLogo(asset: item.chain.logoAsset, size: 20).accessibilityHidden(true)
                } else {
                    Image(systemName: "wallet.pass").accessibilityHidden(true)
                }
                Text(verbatim: item?.chain.name ?? strings.text(.walletTab))
                    .font(.subheadline.weight(.semibold)).fixedSize()
            }
            .frame(minHeight: 32)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        return networkButtonStyle(button, selected: active)
        .frame(minHeight: 44)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("swap.networkFilter." + id)
        .id(id)
    }

    @ViewBuilder private func networkButtonStyle<Content: View>(_ button: Content, selected: Bool) -> some View {
        if #available(iOS 26, *) {
            if selected {
                button.buttonStyle(.glassProminent)
                    .tint(OathOnboardingColors.blue).foregroundStyle(.white)
            } else {
                button.buttonStyle(.glass).foregroundStyle(.primary)
            }
        } else {
            button.buttonStyle(.bordered)
                .tint(selected ? OathOnboardingColors.blue : .secondary)
                .foregroundStyle(selected ? OathOnboardingColors.blue : .primary)
        }
    }

    @ViewBuilder private func assetList(_ assets: [OathSwapAsset], waiting: Bool) -> some View {
        if let first = assets.first {
            let visible = assets.prefix(visibleRowCount)
            let lastID = visible.last?.id
            List {
                // Broad, cross-chain queries can match thousands of tokens. Give
                // List a small window of identities and extend it as the user scrolls.
                ForEach(visible) { asset in
                    row(asset, showsSeparator: asset.id != first.id)
                        .frame(maxWidth: 700).frame(maxWidth: .infinity)
                        .task(id: asset.id == lastID ? assets.count : 0) {
                            guard asset.id == lastID, visibleRowCount < assets.count else { return }
                            visibleRowCount += 100
                        }
                }
                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            .listStyle(.plain).listRowSpacing(0)
            .environment(\.defaultMinListRowHeight, 0)
            .contentMargins(.all, 0, for: .scrollContent)
            .scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
        } else {
            if !waiting && !failed { Text(verbatim: strings.text(.noSearchResults)).foregroundStyle(.secondary).padding() }
            Spacer()
        }
    }

    private func row(_ listed: OathSwapAsset, showsSeparator: Bool) -> some View {
        let asset = listed.walletDiscovered == true ? walletDetails[listed.walletKey] ?? listed : listed
        let holding = balances.holdings[asset.walletKey]
        let details: OathHomeAssetRow.Asset
        if let holding {
            details = .init(OathHomeAssetPresentation(holding: holding, format: format))
        } else {
            // Match Home's display fallback without creating a wallet holding.
            let zeroBalance = format.nativeSummary(nil, ticker: asset.symbol)
            details = .init(name: asset.token.name, symbol: asset.symbol, isNative: asset.isNative,
                logo: asset.token.displayLogo, identity: .init(networkID: asset.network.chain.id,
                reference: asset.walletReference, decimals: asset.token.decimals),
                nativeSummary: zeroBalance, nativeFull: zeroBalance, fiat: format.money(.zero),
                unitPrice: asset.unitPrice(currency: currency, exchangeRate: exchangeRate).map { format.money($0) })
        }
        let isSelected = asset.id == selected?.id
        let flagged = asset.token.verificationStatus == "flagged"
        let lookup = listed.walletDiscovered == true && (searchesCatalog ||
            loadedNetwork == listed.network.id || walletListings[listed.network.id] != nil)
        return OathButton(feedback: .selection) { select(holding != nil && !asset.isNative ? asset.fromWallet() : asset) } label: {
            OathHomeAssetRow(chain: asset.network.chain, asset: details, balancesHidden: balancesHidden,
                showsSeparator: showsSeparator, isSelected: isSelected, isFlagged: flagged,
                contractHint: !asset.isNative && (holding == nil || flagged || listed.walletDiscovered == true) ? asset.shortAddress : nil)
                .equatable()
        }
        .buttonStyle(OathSettingsRowButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(Text(verbatim: asset.isNative ? "" : asset.token.address))
        .accessibilityIdentifier("swap.asset." + asset.id)
        .task(id: lookup ? listed.walletKey : nil) {
            guard lookup, let detail = await catalog.walletTokenDetail(for: listed), !Task.isCancelled else { return }
            if walletDetails[listed.walletKey] != detail {
                walletDetails[listed.walletKey] = detail
                revision += 1
            }
        }
    }

    private func isCurrent(_ request: Load) -> Bool {
        !Task.isCancelled && self.request == request
    }

    private func load(_ request: Load) async {
        guard isCurrent(request) else { return }
        failed = false
        loading = true
        if let network {
            let cached = await catalog.tokenSnapshot(on: network)
            guard isCurrent(request) else { return }
            publishNetwork(cached.assets, on: network)
            if !cached.fresh {
                do {
                    let fresh = try await catalog.tokens(on: network)
                    guard isCurrent(request) else { return }
                    publishNetwork(fresh, on: network)
                } catch {
                    // diagnostics: lifi-catalog-presentation
                    // The catalog reports transport failures. Navigation cancels this consumer.
                    guard !Task.isCancelled, self.request == request else { return }
                    failed = true
                }
            }
        } else if request.searchesCatalog {
            await search.loadCatalogs(networks: networks, catalog: catalog) { hadFailure in
                await MainActor.run {
                    guard isCurrent(request) else { return }
                    failed = failed || hadFailure
                    revision += 1
                }
            }
        } else {
            await loadWallet(request)
        }
        if isCurrent(request) { loading = false }
    }

    private func publishNetwork(_ assets: [OathSwapAsset], on network: OathSwapNetwork) {
        loadedNetwork = network.id
        networkAssets = assets
        revision += 1
    }

    private enum WalletUpdate: Sendable {
        case loaded(UInt64, [OathSwapAsset])
        case failed
        case cancelled
    }

    private func loadWallet(_ request: Load) async {
        let byNetwork = Dictionary(grouping: request.walletTokens, by: \.networkID)
        var stale: [(OathSwapNetwork, Set<Key>)] = []
        for network in networks {
            guard let keys = byNetwork[network.id] else { continue }
            let wanted = Set(keys)
            let cached = await catalog.walletTokenSnapshot(on: network, keys: wanted)
            guard isCurrent(request) else { return }
            walletListings[network.id] = Dictionary(uniqueKeysWithValues: cached.assets.map { ($0.walletKey, $0) })
            revision += 1
            if !cached.fresh { stale.append((network, wanted)) }
        }

        // Show every cached row first, then refresh a few chain catalogs at a time.
        await withTaskGroup(of: WalletUpdate.self) { group in
            var pending = stale.makeIterator()
            func enqueue(_ item: (OathSwapNetwork, Set<Key>)) {
                let (network, keys) = item
                group.addTask { [catalog] in
                    do { return .loaded(network.id, try await catalog.walletTokens(on: network, keys: keys)) }
                    catch {
                        // diagnostics: lifi-catalog-presentation
                        // Other networks and cached wallet rows remain usable after a provider error.
                        guard !Task.isCancelled else { return .cancelled }
                        return .failed
                    }
                }
            }
            for _ in 0..<3 {
                if let item = pending.next() { enqueue(item) }
            }
            while let update = await group.next() {
                guard isCurrent(request) else { group.cancelAll(); return }
                if let item = pending.next() { enqueue(item) }
                switch update {
                case let .loaded(id, rows):
                    walletListings[id] = Dictionary(uniqueKeysWithValues: rows.map { ($0.walletKey, $0) })
                    revision += 1
                case .failed: failed = true
                case .cancelled: break
                }
            }
        }
    }
}
