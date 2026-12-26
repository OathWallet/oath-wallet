import SwiftUI
import OathAnkr
import OathDatabase
import OathDiagnostics

struct OathChainActivityScreen: View {
    let walletID: String
    var networkID: String? = nil
    var networkName: String? = nil
    var accountID: String? = nil
    var assetID: String? = nil
    let assetScope: OathHomeHistorySnapshot.Asset?
    let session: OathWalletSession
    var query = ""
    var isVisible = true
    var filterSelection: Binding<OathHistoryFilterSelection>? = nil
    @State private var chainQuery = ""
    @State private var localFilters = OathHistoryFilterSelection()
    @State private var showsFilters = false
    @State private var pendingFilters: OathHistoryFilterSelection?
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: OathChainActivityModel
    @State private var selected: ChainHistoryItem?
    @State private var unindexedOrders: [NativeSwapOrder] = []
    @State private var headerHeight: CGFloat = 0

    init(walletID: String, networkID: String? = nil, networkName: String? = nil,
         accountID: String? = nil, assetID: String? = nil, assetScope: OathHomeHistorySnapshot.Asset? = nil,
         initialPage: OathHomeHistorySnapshot? = nil, session: OathWalletSession,
         query: String = "", isVisible: Bool = true,
         filterSelection: Binding<OathHistoryFilterSelection>? = nil) {
        self.walletID = walletID; self.networkID = networkID; self.networkName = networkName
        self.accountID = accountID; self.assetID = assetID; self.assetScope = assetScope; self.session = session
        self.query = query; self.isVisible = isVisible; self.filterSelection = filterSelection
        let seed = isVisible ? initialPage ?? session.historyPage(for: assetScope, walletID: walletID, currency: session.portfolioContext?.currency ?? "USD") : nil
        let canSeed = networkID == assetScope?.networkID && accountID == assetScope?.accountID && assetID == assetScope?.assetID
            && seed?.asset == assetScope && query.isEmpty
            && (filterSelection?.wrappedValue.activeCount ?? 0) == 0
            && seed?.walletID == walletID && seed?.currency == session.portfolioContext?.currency
            && seed?.accountPath == session.selectedHomeAccount?.identity
        _model = State(initialValue: OathChainActivityModel(seed: canSeed ? seed : nil))
    }

    private var filters: Binding<OathHistoryFilterSelection> { filterSelection ?? $localFilters }

    private var currency: String { session.portfolioContext?.currency ?? "USD" }
    private var active: Bool {
        isVisible && scenePhase == .active && session.isUnlocked && session.portfolioContext?.wallet.id == walletID
    }
    private var historyIsIncomplete: Bool {
        let accounts = Set((session.portfolio?.accounts ?? []).filter {
            (networkID == nil || $0.networkID == networkID) && (accountID == nil || $0.id == accountID)
        }.map(\.id))
        return session.portfolio?.accountSync.contains {
            accounts.contains($0.accountID) && $0.stream != "balances" && !$0.complete
        } == true
    }

    private var searchText: String { networkID == nil ? query : chainQuery }
    private var databaseQuery: String {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let statuses: [(OathStringKey, String)] = [(.assetReceived, "incoming"), (.assetSent, "outgoing"),
            (.assetCanceled, "canceled"), (.assetFailed, "failed"), (.assetReplaced, "replaced"),
            (.assetPending, "pending"), (.assetConfirmed, "confirmed")]
        return statuses.first { strings.text($0.0).localizedCaseInsensitiveCompare(text) == .orderedSame }?.1 ?? text
    }

    var body: some View {
        if networkID != nil {
            activityContent.searchable(text: $chainQuery, prompt: Text(strings.text(.searchTransactions)))
        } else {
            activityContent
        }
    }

    private var activityContent: some View {
        let search = databaseQuery
        let orders = networkID == nil && assetID == nil && accountID == nil && filters.wrappedValue.activeCount == 0
            ? unindexedOrders.filter { order in
                order.walletID == walletID && (search.isEmpty || [order.pay, order.receive, order.network, order.hash].contains {
                    $0.localizedCaseInsensitiveContains(search)
                })
            } : []
        return GeometryReader { viewport in
            List {
                if networkName != nil || filters.wrappedValue.activeCount > 0 {
                    VStack(alignment: .leading, spacing: 12) {
                        if let networkName {
                            Text(strings.invariant(networkName))
                                .oathFont(.subheadline).foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                        }
                        if filters.wrappedValue.activeCount > 0 { activeFilters }
                    }
                    .padding(.vertical, 12)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
                ForEach(orders) { order in
                    NavigationLink(value: OathHomeRoute.receipt(order)) {
                        VStack(alignment: .leading, spacing: 4) {
                            let kind: OathStringKey = order.stage == "swap" ? (order.source == order.destination ? .historySwap : .historyBridge) : .wcReviewApproval
                            Text(verbatim: strings.text(kind) + " · " + (order.stage == "swap" ? order.pay + " → " + order.receive : order.pay))
                                .oathFont(.body, weight: .semibold)
                            Text(verbatim: OathImportChain(rawValue: order.network)?.name ?? order.network)
                                .oathFont(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    }
                    .listRowBackground(Color.clear)
                }
                OathActivityRows(items: model.items, currency: model.displayCurrency,
                    balancesHidden: session.balancesHidden, identifier: "chain.transaction") { selected = $0 }
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                if model.items.isEmpty && orders.isEmpty && !model.hasCurrentPage && !model.failed {
                    OathActivityPlaceholders(count: 5, showsDate: true)
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                } else if model.items.isEmpty && orders.isEmpty {
                    emptyContent
                        .frame(minHeight: max(0, viewport.size.height - (networkName != nil || filters.wrappedValue.activeCount > 0 ? headerHeight : 0)))
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                } else if model.hasMore || model.failed {
                    pagingContent
                        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
            }
            .id(strings.language.isRightToLeft)
            .listStyle(.plain)
            .listRowSpacing(0)
            .contentMargins(.vertical, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            // Stable activity IDs let the native list insert/remove only the
            // changed rows, including transitions to and from an empty result.
            .animation(reduceMotion ? nil : .default, value: model.items.map(\.id))
            .animation(reduceMotion ? nil : .default, value: filters.wrappedValue.activeCategories)
        }
        .background(Color(uiColor: OathSurfaceColors.groupedCanvas).ignoresSafeArea())
        .toolbar(.hidden, for: .bottomBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                filterButton
                    .badge(filters.wrappedValue.activeCount)
                    .id(filters.wrappedValue.activeCount)
            }
        }
        .oathNativeAppBar(title: strings.text(networkID == nil ? .historyTab : .assetActivity))
        .sheet(isPresented: $showsFilters, onDismiss: {
            // Apply after the sheet is gone so the native list's diff is visible.
            // Cancel or interactive dismissal leaves the committed filter alone.
            if let pendingFilters { filters.wrappedValue = pendingFilters }
            pendingFilters = nil
        }) {
            OathHistoryFilterSheet(walletID: walletID, networkID: networkID, accountID: accountID, assetID: assetID,
                selection: filters.wrappedValue, locale: strings.language.locale) { pendingFilters = $0 }
                .oathLanguage(strings.language)
        }
        .oathHapticFeedback(.error, trigger: model.failed, when: model.failed)
        .oathHapticFeedback(.navigate, trigger: selected?.id, when: active)
        .accessibilityIdentifier("chain.activity")
        .navigationDestination(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let selected {
                let current = model.items.first { $0.id == selected.id } ?? selected
                OathTransactionDetailScreen(item: current, currency: current.receipt?.currency ?? model.displayCurrency, balancesHidden: session.balancesHidden,
                    loadDatabase: session.vault.database)
            }
        }
        .task(id: OathHistoryObservationID(scope: "\(session.selectedHomeAccount?.identity ?? "all"):\(walletID):\(networkID ?? "all"):\(accountID ?? "all"):\(assetID ?? "all"):\(assetScope?.address ?? ""):\(currency):\(active):\(model.limit):\(model.attempt):\(databaseQuery):\(strings.language.locale.identifier)", filter: filters.wrappedValue.resolved())) {
            guard active else { return }
            await OathDiagnostics.$chain.withValue(networkID) {
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    await model.observe(walletID: walletID, networkID: networkID, accountID: accountID, assetID: assetID, currency: currency,
                                        query: databaseQuery, filter: filters.wrappedValue.resolved(), localeIdentifier: strings.language.locale.identifier,
                                        seed: session.historyPage(for: assetScope, walletID: walletID, currency: currency),
                                        accountPath: session.selectedHomeAccount?.identity, assetScope: assetScope, database: session.vault.database, remember: session.rememberHomeHistory)
                }
            }
        }
        .task(id: active && model.hasCurrentPage ? walletID : nil) {
            guard active, model.hasCurrentPage, !session.usesSyntheticPortfolio else { return }
            await OathSwapHistoryEnrichment.shared.observe(walletID: walletID)
        }
        .task(id: active && networkID == nil && assetID == nil && accountID == nil ? walletID : nil) {
            guard active, networkID == nil, assetID == nil, accountID == nil else { return }
            do {
                let db = try await session.vault.database()
                for try await orders in db.observeUnindexedSwapOrders(walletID: walletID) {
                    guard !Task.isCancelled else { return }
                    unindexedOrders = orders
                }
            } catch {
                if !Task.isCancelled { OathDiagnostics.record(error, component: "history", operation: "observe_swap_receipts") }
            }
        }
    }

    @ViewBuilder private var filterButton: some View {
        let count = filters.wrappedValue.activeCount
        let symbol = count == 0 ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
        Group {
            if #unavailable(iOS 26), count > 0 {
                OathButton { showsFilters = true } label: {
                    HStack {
                        Image(systemName: symbol)
                        Text(verbatim: strings.number(count))
                    }
                }
                .accessibilityLabel(strings.text(.historyFilters))
            } else {
                OathButton(strings.text(.historyFilters), systemImage: symbol) { showsFilters = true }
            }
        }
        .accessibilityValue(strings.format(.historyActiveCount, strings.number(count)))
        .accessibilityIdentifier("history.filters")
    }

    @ViewBuilder private var emptyContent: some View {
        if model.failed {
            pagingContent
        } else if filters.wrappedValue.activeCount > 0 {
            OathEmptyState(title: strings.text(.historyNoResults), systemImage: "line.3.horizontal.decrease.circle",
                           description: strings.text(.historyNoResultsDetail)) {
                OathButton(strings.text(.historyResetFilters)) { filters.wrappedValue = .init() }
                    .buttonStyle(.borderless)
            }
        } else if !searchText.isEmpty {
            OathEmptyState(strings.text(.noSearchResults), systemImage: "magnifyingglass",
                           description: strings.format(.noSearchResultsDetail, searchText))
        } else {
            OathEmptyState(strings.text(historyIsIncomplete ? .historyTab : .assetActivityEmpty),
                systemImage: "clock.arrow.circlepath",
                description: strings.text(IndexedEVMChain(rawValue: networkID ?? "")?.usesRPCCatalog == true ? .assetActivityLocalOnly : networkID == nil ? .historyEmptyDetail : .assetActivityEmptyDetail))
        }
    }

    @ViewBuilder private var pagingContent: some View {
        if model.failed {
            OathButton(strings.text(.tryAgain)) { model.loadMoreOrRetry() }
                .buttonStyle(.borderless)
                .oathFont(.body, weight: .medium)
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("chain.activity.more")
        } else if model.hasMore {
            // List creates this footer as the user approaches the loaded end.
            // Loading replaces it until the next page arrives; the model also
            // guards duplicate requests. Failures require an explicit retry.
            OathActivityPlaceholders(count: 1, showsDate: false)
                .accessibilityIdentifier("chain.activity.loadingMore")
                .task(id: active && !model.loading) {
                    guard active, !model.loading, !model.failed, model.hasMore else { return }
                    model.loadMoreOrRetry()
                }
        }
    }

    private var activeFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters.wrappedValue.activeCategories, id: \.self) { category in
                    let title = filters.wrappedValue.title(category, strings: strings)
                    OathButton {
                        filters.wrappedValue.clear(category)
                    } label: {
                        HStack(spacing: 6) { Text(title); Image(systemName: "xmark").imageScale(.small) }
                            .oathFont(.caption, weight: .medium)
                    }
                    .oathGlassButton().buttonBorderShape(.capsule)
                    .oathNeutralControl()
                    .accessibilityLabel(strings.format(.historyRemoveFilter, title))
                }
                OathButton(strings.text(.historyResetFilters)) { filters.wrappedValue = .init() }
                    .buttonStyle(.borderless)
                    .oathFont(.caption, weight: .medium).frame(minHeight: 44)
                    .oathNeutralControl()
            }.padding(.horizontal, 20)
        }
    }
}

private struct OathHistoryObservationID: Hashable {
    let scope: String
    let filter: HistoryFilter
}

/// Both the five-row preview and full history use identical date groups,
/// typography, spacing, separators, amounts and transaction navigation.
struct OathActivityRows: View {
    let items: [ChainHistoryItem]
    let currency: String
    let balancesHidden: Bool
    var identifier = "asset.transaction"
    let onSelect: (ChainHistoryItem) -> Void
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        // No enclosing stack: full history exposes each stable transaction as
        // a native List row. The compact asset preview supplies its own stack.
        ForEach(items.indices.lazy.map { (offset: $0, element: items[$0]) }, id: \.element.id) { index, item in
            let entry = item.entry
            let startsDay = index == 0 || !Calendar.current.isDate(Date(timeIntervalSince1970: entry.timestamp),
                inSameDayAs: Date(timeIntervalSince1970: items[index - 1].entry.timestamp))
            VStack(spacing: 0) {
                if startsDay && entry.timestamp > 0 {
                    OathActivityDayHeader(date: Date(timeIntervalSince1970: entry.timestamp), first: index == 0)
                }
                OathButton { onSelect(item) } label: {
                    if item.outputHolding != nil, item.receivedAtomic != nil {
                        OathHistorySwapRow(item: item, currency: currency,
                            balancesHidden: balancesHidden, showsSeparator: !startsDay)
                    } else {
                    OathRefinedListRow(
                        title: OathAssetHistoryFormatting.title(entry, holding: item.holding, strings: strings),
                        subtitle: entry.timestamp > 0 ? Date(timeIntervalSince1970: entry.timestamp).formatted(.dateTime.hour().minute().locale(strings.language.locale)) : strings.text(.assetPending),
                        value: OathAssetHistoryFormatting.fiat(entry, holding: item.holding, currency: currency, locale: strings.language.locale) ?? strings.text(.assetPriceUnavailable),
                        detail: strings.invariant(OathAssetHistoryFormatting.amount(entry, holding: item.holding)),
                        showsSeparator: !startsDay,
                        concealsAmounts: balancesHidden
                    ) { size in
                        OathActivityAssetIcon(item: item, size: size)
                    }
                    }
                }
                .accessibilityHint(strings.invariant(item.holding.name + ", " +
                    (OathImportChain(rawValue: entry.networkID)?.name ?? entry.networkID)) + ", " +
                    strings.text(OathAssetHistoryFormatting.status(item.routeOutcome ?? entry.state)))
                .buttonStyle(OathSettingsRowButtonStyle())
                .accessibilityIdentifier("\(identifier).\(entry.id)")
            }
            .frame(maxWidth: 700).frame(maxWidth: .infinity)
        }
    }
}

struct OathActivityPlaceholders: View {
    let count: Int
    let showsDate: Bool
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        VStack(spacing: 0) {
            if showsDate { OathActivityDayHeader(date: .now, first: true) }
            ForEach(0..<count, id: \.self) { index in
                OathRefinedListRow(title: strings.text(index.isMultiple(of: 2) ? .assetReceived : .assetSent),
                    subtitle: Date.now.formatted(.dateTime.hour().minute().locale(strings.language.locale)),
                    value: "$123.45", detail: "0.012345 ETH", showsSeparator: index > 0 || !showsDate) { size in
                        RoundedRectangle(cornerRadius: size * 0.24)
                            .fill(.quaternary).frame(width: size, height: size)
                            .overlay(alignment: .bottomTrailing) {
                                Circle().fill(.tertiary).frame(width: size * 0.46, height: size * 0.46)
                            }
                    }
            }
        }
        .frame(maxWidth: 700).frame(maxWidth: .infinity)
        .oathLoadingPlaceholder()
    }
}

private struct OathActivityDayHeader: View {
    let date: Date
    let first: Bool
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        Text(date.formatted(.dateTime.day().month(.abbreviated).year().locale(strings.language.locale)))
            .oathFont(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, first ? 0 : 20).padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Asset identity remains visible; the overlaid symbol communicates the event.
private struct OathActivityAssetIcon: View {
    let item: ChainHistoryItem
    let size: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection
    private var pending: Bool { item.routeOutcome == "pending" || item.entry.state == "pending" || item.entry.state == "reorged" }
    private var color: Color {
        switch item.entry.state {
        case "failed", "canceled": .red
        case "replaced": .secondary
        case "pending", "reorged": .orange
        default: item.entry.displayDirection == "incoming" ? .green : .primary
        }
    }
    var body: some View {
        Group {
            if item.holding.reference == "native", let chain = OathImportChain(rawValue: item.entry.networkID) {
                OathNetworkLogo(asset: chain.logoAsset, size: size)
            } else {
                OathAssetLogo(holding: item.holding, information: nil, size: size)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: pending ? "clock" : item.bridgeProtocol != nil ? "arrow.left.arrow.right" : OathAssetHistoryFormatting.icon(item.entry))
                .font(.system(size: size * 0.24, weight: .bold))
                .foregroundStyle(color)
                .frame(width: size * 0.46, height: size * 0.46)
                .background(Color(uiColor: OathSurfaceColors.groupedCanvas), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .offset(x: size * (layoutDirection == .rightToLeft ? -0.05 : 0.05), y: size * 0.05)
        }
        .accessibilityHidden(true)
    }
}


/// Compact history uses the received asset and its own price/currency conversion.
/// The source amount remains available in the full transaction receipt.
private struct OathHistorySwapRow: View {
    let item: ChainHistoryItem
    let currency: String
    let balancesHidden: Bool
    let showsSeparator: Bool
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        if let output = item.outputHolding, let received = item.receivedAtomic {
            OathRefinedListRow(
                title: strings.text(item.bridgeProtocol == nil ? .historySwap : .historyBridge),
                subtitle: item.entry.timestamp > 0 ? Date(timeIntervalSince1970: item.entry.timestamp).formatted(
                    .dateTime.hour().minute().locale(strings.language.locale)) : strings.text(.assetPending),
                value: OathAssetHistoryFormatting.fiat(atomic: received, decimals: output.decimals,
                    price: output.price, state: item.entry.state, direction: "incoming",
                    currency: currency, locale: strings.language.locale) ?? strings.text(.assetPriceUnavailable),
                detail: strings.invariant(OathAssetHistoryFormatting.amount(atomic: received,
                    decimals: output.decimals, symbol: output.symbol, state: item.entry.state, direction: "incoming")),
                showsSeparator: showsSeparator,
                concealsAmounts: balancesHidden,
                customTitle: AnyView(OathHistorySwapTitle(item: item, output: output))
            ) { size in
                OathAssetLogo(holding: output, information: nil, size: size)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: item.bridgeProtocol == nil ? "arrow.triangle.2.circlepath" : "arrow.left.arrow.right")
                            .font(.system(size: size * 0.24, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: size * 0.46, height: size * 0.46)
                            .background(Color(uiColor: OathSurfaceColors.groupedCanvas), in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                            .offset(x: size * (layoutDirection == .rightToLeft ? -0.05 : 0.05), y: size * 0.05)
                    }
            }
        }
    }
}

private struct OathHistorySwapTitle: View {
    let item: ChainHistoryItem
    let output: Holding
    @Environment(\.oathLocalizer) private var strings
    @ScaledMetric(relativeTo: .callout) private var badgeSize = 14.0

    var body: some View {
        HStack(spacing: 4) {
            Text(strings.text(item.bridgeProtocol == nil ? .historySwap : .historyBridge))
            badge(item.holding.networkID)
            Text(strings.invariant(item.holding.symbol))
            Image(systemName: "arrow.forward").imageScale(.small).accessibilityHidden(true)
            badge(output.networkID)
            Text(strings.invariant(output.symbol))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func badge(_ networkID: String) -> some View {
        if let chain = OathImportChain(rawValue: networkID) {
            OathNetworkLogo(asset: chain.logoAsset, size: badgeSize)
                .fixedSize().accessibilityLabel(chain.name)
        }
    }
}

/// Expanded executed-swap summary for the transaction receipt.
struct OathHistorySwapSummary: View {
    let item: ChainHistoryItem
    let balancesHidden: Bool
    var isReceipt = false
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        if let output = item.outputHolding, let received = item.receivedAtomic {
            VStack(alignment: isReceipt ? .center : .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Text(strings.text(item.bridgeProtocol == nil ? .historySwap : .historyBridge))
                    badge(item.holding.networkID)
                    Text(strings.invariant(item.holding.symbol))
                    Image(systemName: "arrow.forward").font(.caption)
                    badge(output.networkID)
                    Text(strings.invariant(output.symbol))
                }
                .oathFont(.body, weight: .medium)
                .lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 12) {
                    leg(item.holding, atomic: item.entry.amountAtomic, direction: "outgoing")
                    Image(systemName: "arrow.forward").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    leg(output, atomic: received, direction: "incoming")
                }
                if !isReceipt {
                    Text(Date(timeIntervalSince1970: item.entry.timestamp).formatted(
                        .dateTime.hour().minute().locale(strings.language.locale)))
                        .oathFont(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: isReceipt ? .center : .leading)
            .foregroundStyle(.primary)
        }
    }
    @ViewBuilder private func badge(_ networkID: String) -> some View {
        if let chain = OathImportChain(rawValue: networkID) {
            OathNetworkLogo(asset: chain.logoAsset, size: 16).accessibilityLabel(chain.name)
        }
    }
    private func leg(_ holding: Holding, atomic: String, direction: String) -> some View {
        VStack(spacing: 8) {
            OathAssetLogo(holding: holding, information: nil, size: isReceipt ? 56 : 32)
            Text(strings.invariant(OathAssetHistoryFormatting.amount(atomic: atomic,
                decimals: holding.decimals, symbol: holding.symbol, state: item.entry.state, direction: direction)))
                .oathFont(.subheadline, weight: .medium)
                .multilineTextAlignment(.center)
                .oathBalanceConcealed(balancesHidden)
        }.frame(maxWidth: .infinity)
    }
}
