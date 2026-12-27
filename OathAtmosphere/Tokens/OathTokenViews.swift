import OathDiagnostics
import OathAnkr
import SwiftUI
import OathTokenImages
import OathDatabase
import OathMarketData

/// Uses the same identity-validated metadata as the asset detail screen. Missing
/// optional provider coverage is normal; outages still use shared diagnostics.
private struct OathTokenArtworkMetadata: TokenArtworkMetadata {
    func sources(for token: TokenArtworkIdentity, cachedOnly: Bool) async -> [String] {
        // XRPL's free token list is empty and NEAR's list omits some tokens.
        // Exact currency + issuer / contract batch metadata can still supply
        // artwork for saved holdings. Amount scale never affects image identity.
        let discoveryFirst = token.networkID == "xrpl" || token.networkID == "near"
        if token.decimals == nil || discoveryFirst {
            let sources = await TokenDiscoveryCatalog.shared.sources(for: token, cachedOnly: cachedOnly)
            if token.decimals == nil || !sources.isEmpty { return sources }
        }
        do {
            let service = try await OathMarketEnvironment.shared.service()
            let sources = await service.sources(for: token, cachedOnly: cachedOnly)
            if !sources.isEmpty { return sources }
        } catch {
            if error as? MarketDataError != .notListed {
                OathDiagnostics.record(error, component: "artwork", operation: "token_metadata",
                    context: ["chain": token.networkID, "stage": cachedOnly ? "cache" : "refresh"])
            }
        }
        // A transfer can have precision without a logo or a market listing.
        // Search's exact-contract directory can still supply its provider image.
        guard !discoveryFirst, !Task.isCancelled else { return [] }
        return await TokenDiscoveryCatalog.shared.sources(for: token, cachedOnly: cachedOnly)
    }
}

extension Holding {
    var artworkIdentity: TokenArtworkIdentity? {
        return .init(networkID: networkID, reference: reference, decimals: isCatalogPreview ? nil : decimals)
    }
}

enum OathArtworkPipeline {
    static let loader = ArtworkLoader(fallbackCatalog:
        ArtworkFallbackCatalog(transport: PublicArtworkCatalogTransport()))
    static let resolver = TokenArtworkResolver(loader: loader, metadata: OathTokenArtworkMetadata())
}

extension EnvironmentValues {
    @Entry var oathTokenArtworkResolver: TokenArtworkResolver = OathArtworkPipeline.resolver
}

/// All token surfaces share both image bytes and resolved token identity.
struct OathTokenLogo: View {
    let source: String?
    let symbol: String
    var size: CGFloat = 38
    var fallbackSource: String? = nil
    var identity: TokenArtworkIdentity? = nil
    /// The wallet drawer can show many inactive wallets. Reuse artwork and
    /// observe updates without starting provider requests for those wallets.
    var cachedOnly = false
    var onResolved: ((ArtworkImage) -> Void)? = nil
    private static let loader = OathArtworkPipeline.loader
    @Environment(\.oathShimmersWhileLoading) private var shimmersWhileLoading
    @Environment(\.oathTokenArtworkResolver) private var resolver
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var artwork: ArtworkImage?
    @State private var loadedRequest: Request?
    private struct Request: Hashable {
        let sources: [String]
        let identity: TokenArtworkIdentity?
        let maxPixelSize: Int?
    }
    private var request: Request {
        .init(sources: [source, fallbackSource].compactMap { $0 }, identity: identity,
              // Export consumers retain the original. Display-only rows decode
              // at Retina resolution, bucketed to avoid tiny resize reloads.
              maxPixelSize: onResolved == nil ? Int(ceil(max(1, size * displayScale) / 32)) * 32 : nil)
    }
    private struct LoadID: Hashable { let request: Request; let active: Bool }
    private var currentArtwork: ArtworkImage? { loadedRequest == request ? artwork : nil }
    var body: some View {
        OathTokenLogoArtwork(artwork: currentArtwork, symbol: symbol, size: size, identity: identity,
            loading: !cachedOnly && shimmersWhileLoading && loadedRequest != request && (identity != nil || !request.sources.isEmpty))
        .task(id: LoadID(request: request, active: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            let requested = request
            if let token = requested.identity {
                if let cached = await resolver.cached(for: token, sources: requested.sources, maxPixelSize: requested.maxPixelSize), !Task.isCancelled {
                    accept(cached, for: requested)
                }
                guard !cachedOnly else { return }
                let image = await resolver.image(for: token, sources: requested.sources, maxPixelSize: requested.maxPixelSize)
                guard !Task.isCancelled else { return }
                if image != nil || currentArtwork == nil { accept(image, for: requested) }
                if image == nil {
                    do { try await Task.sleep(for: .seconds(35)) } catch { return }
                    let retried = await resolver.image(for: token, sources: requested.sources, maxPixelSize: requested.maxPixelSize)
                    guard !Task.isCancelled else { return }
                    if retried != nil || currentArtwork == nil { accept(retried, for: requested) }
                }
            } else {
                guard !requested.sources.isEmpty else { return }
                if let cached = await Self.loader.cached(for: requested.sources, maxPixelSize: requested.maxPixelSize), !Task.isCancelled {
                    accept(cached, for: requested)
                }
                guard !cachedOnly else { return }
                let image = await Self.loader.image(for: requested.sources, maxPixelSize: requested.maxPixelSize)
                guard !Task.isCancelled else { return }
                if image != nil || currentArtwork == nil { accept(image, for: requested) }
                if image == nil {
                    do { try await Task.sleep(for: .seconds(35)) } catch { return }
                    let retried = await Self.loader.image(for: requested.sources, maxPixelSize: requested.maxPixelSize)
                    guard !Task.isCancelled else { return }
                    if retried != nil || currentArtwork == nil { accept(retried, for: requested) }
                }
            }
        }
        .task(id: LoadID(request: request, active: scenePhase == .active)) {
            guard scenePhase == .active, let token = request.identity else { return }
            let requested = request, observerID = UUID()
            let resolver = self.resolver
            // Observe independently of network/retry work: a result from another
            // screen must update this row immediately, even during its cooldown.
            // Registration also replays the cached image if resolution won the race.
            let updates = await resolver.updates(for: token, observerID: observerID, maxPixelSize: requested.maxPixelSize)
            defer { Task { await resolver.stopUpdates(for: token, observerID: observerID) } }
            for await image in updates {
                guard !Task.isCancelled else { return }
                accept(image, for: requested)
            }
        }
    }

    private func accept(_ image: ArtworkImage?, for requested: Request) {
        guard !Task.isCancelled, requested == request else { return }
        if loadedRequest == requested {
            if let image, artwork?.isSameDelivery(as: image) == true { return }
            if image == nil, artwork == nil { return }
        }
        loadedRequest = requested
        artwork = image
        // Receipts receive the same unmodified artwork displayed on screen.
        if let image { onResolved?(image) }
    }
}

/// The same synchronous artwork presentation is used on screen and in exports;
/// ImageRenderer cannot run the asynchronous resolver tasks above. The decoded
/// image carries its sampled background color, so receipts match visible rows.
struct OathTokenLogoArtwork: View {
    let artwork: ArtworkImage?
    let symbol: String
    var size: CGFloat = 38
    var identity: TokenArtworkIdentity? = nil
    var loading = false
    var body: some View {
        Group {
            if let artwork { TokenArtworkView(artwork, size: size) }
            else if let identity, let bundled = OathReceiveExampleCatalog.bundled.providerArtwork(
                networkID: identity.networkID, reference: identity.reference) {
                Image(decorative: bundled).renderingMode(.original).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * TokenArtworkStyle.cornerRadiusFraction, style: .continuous))
            }
            else if loading {
                RoundedRectangle(cornerRadius: size * TokenArtworkStyle.cornerRadiusFraction)
                    .fill(Color(uiColor: .secondarySystemFill)).oathLoadingPlaceholder()
            } else {
                Text(String(symbol.prefix(2)).uppercased())
                    .font(.system(size: size * 0.3, weight: .medium))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: size * TokenArtworkStyle.cornerRadiusFraction,
                                                style: .continuous), style: FillStyle(antialiased: true))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Discovery rows navigate immediately; the wallet session tracks selections
/// silently even after this search view leaves the hierarchy.
struct OathTokenSearchResults: View {
    let model: OathTokenSearchModel
    let session: OathWalletSession
    let walletID: String?
    let active: Bool
    let hasSavedMatches: Bool
    var balancesHidden = false
    var permittedNetworks: Set<OathImportChain>? = nil
    let onSelected: (Holding, WalletSnapshot) -> Void
    let retry: () -> Void
    @State private var didSelect = false
    @Environment(\.oathLocalizer) private var strings

    private var results: [OathTokenDefinition] {
        model.results.filter { permittedNetworks?.contains($0.network.chain) != false }
    }
    private var failedNetworks: [OathTokenNetwork] {
        model.failedNetworks.filter { permittedNetworks?.contains($0.chain) != false }
    }

    var body: some View {
        // Observe the published display currency, not every balance/history
        // snapshot. Discovery rows have no wallet balance to redraw.
        let currency = session.homePortfolio.currency
        // A selected-chain directory can contain thousands of entries. Filter
        // once per render, not again for every lazy row's separator/accessibility.
        let results = results
        let firstID = results.first?.id
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(results) { token in
                OathButton(feedback: nil) { select(token) } label: {
                    OathTokenSearchRow(token: token, currency: currency,
                        balancesHidden: balancesHidden, showsSeparator: hasSavedMatches || token.id != firstID)
                        .equatable()
                }
                .buttonStyle(OathSettingsRowButtonStyle())
                .accessibilityIdentifier("token.result.\(token.id)")
            }
            if model.isSearching || (!model.isCatalogQuery && active) {
                ProgressView().frame(maxWidth: .infinity).padding(20)
                    .accessibilityIdentifier("token.searching")
            } else if model.unavailableForWallet {
                message(.tokenNetworkUnavailable, icon: "network.slash")
            } else if model.invalidAddress {
                message(.tokenInvalidAddress, icon: "exclamationmark.magnifyingglass")
            } else if results.isEmpty && !hasSavedMatches && failedNetworks.isEmpty {
                message(.tokenNotFound, icon: "magnifyingglass")
            }
            if !failedNetworks.isEmpty && !model.isSearching {
                OathEmptyState(title: strings.text(.tokenSearchIncomplete), systemImage: "exclamationmark.magnifyingglass",
                    description: strings.invariant(failedNetworks.map { $0.chain.name }.joined(separator: ", "))) {
                    OathActionButton(title: strings.text(.tryAgain), appearance: .secondary, action: retry)
                        .accessibilityIdentifier("token.retry")
                }.padding(20)
            }
        }
        .onAppear { didSelect = false }
        .onChange(of: walletID) { _, _ in didSelect = false }
        .onChange(of: active) { _, active in if active { didSelect = false } }
        .onChange(of: permittedNetworks) { _, _ in didSelect = false }
    }

    private func select(_ token: OathTokenDefinition) {
        guard permittedNetworks?.contains(token.network.chain) != false,
              !didSelect, active, session.isUnlocked, !session.changingWallet, !session.resetting,
              let walletID, session.displayedProfile?.id.uuidString == walletID,
              let snapshot = session.portfolio, snapshot.wallet.id == walletID else { return }
        session.tokenSelection.select(token, walletID: walletID, snapshot: snapshot, add: { token, walletID in
            try await session.addToken(token, walletID: walletID)
        }, onSelected: { holding, snapshot in
            didSelect = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            onSelected(holding, snapshot)
        })
    }

    private func message(_ key: OathStringKey, icon: String) -> some View {
        OathEmptyState(strings.text(key), systemImage: icon).padding(20)
    }
}

/// Keep row formatting/layout stable when the containing picker receives a
/// newer wallet snapshot. Actions stay in the parent and use current state.
private struct OathTokenSearchRow: View, Equatable {
    let token: OathTokenDefinition
    let currency: String
    let balancesHidden: Bool
    let showsSeparator: Bool
    @Environment(\.oathLocalizer) private var strings

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.token == rhs.token && lhs.currency == rhs.currency &&
        lhs.balancesHidden == rhs.balancesHidden && lhs.showsSeparator == rhs.showsSeparator
    }

    var body: some View {
        let format = OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: currency)
        let fiat = String(format.fiat(.unavailable).characters)
        let native = format.nativeSummary(nil, ticker: token.symbol)
        // No zero balance or guessed decimals are persisted for catalog rows.
        OathRefinedListRow(title: strings.invariant(token.symbol),
            subtitle: strings.invariant(token.name), value: fiat, primaryFontWeight: .medium,
            detail: strings.invariant(native), showsSeparator: showsSeparator,
            concealsAmounts: balancesHidden, titleBadgeAsset: token.network.chain.logoAsset,
            assetNetworkName: strings.invariant(token.network.chain.name),
            showsAssetNetworkBadge: !token.isNativeRepresentation) { size in
                OathBadgedAssetLogo(networkID: token.network.id, isNative: token.isNativeRepresentation,
                    source: token.logoURL?.absoluteString, symbol: token.symbol,
                    identity: token.artworkIdentity, size: size, showsChainBadge: false)
            }
            .accessibilityLabel([token.symbol, token.name, token.network.chain.name,
                balancesHidden ? strings.text(.balanceHidden) : fiat,
                balancesHidden ? "" : native].joined(separator: ", "))
    }
}

struct OathTokenPickerSearch: View {
    let request: OathTokenSearchRequest
    let session: OathWalletSession
    let hasSavedMatches: Bool
    let onSelected: (Holding, WalletSnapshot) -> Void
    @State private var model = OathTokenSearchModel()
    @State private var attempt = 0
    @Environment(\.oathLocalizer) private var strings

    private var searchRequest: OathTokenSearchRequest {
        var value = request
        value.attempt = attempt
        return value
    }

    var body: some View {
        Group {
            if request.active {
                OathTokenSearchResults(model: model, session: session, walletID: request.walletID,
                    active: request.active, hasSavedMatches: hasSavedMatches,
                    permittedNetworks: request.networks, onSelected: onSelected,
                    retry: { attempt += 1 })
            } else if !hasSavedMatches {
                OathEmptyState(strings.text(.tokenNetworkUnavailable), systemImage: "network.slash").padding(20)
            }
        }
        .task(id: searchRequest) { await model.search(searchRequest) }
        .onDisappear { model.reset() }
    }
}

struct OathTokenDetailsSheet: View {
    let token: OathTokenDefinition
    let session: OathWalletSession
    let walletID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.oathLocalizer) private var strings
    @State private var adding = false
    @State private var added = false
    @State private var failed = false
    @State private var copied = false
    @State private var work: Task<Void, Never>?

    var body: some View {
        OathContentSizedSheet(contentID: token.id, navigation: .init(
            strings: strings, title: .tokenDetails, backIdentifier: "token.back", onBack: nil,
            onClose: { work?.cancel(); dismiss() }, actionsEnabled: true)) {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    OathTokenLogo(source: token.logoURL?.absoluteString, symbol: token.symbol, size: 68, identity: token.artworkIdentity)
                    Text(strings.invariant(token.name)).oathFont(.title2, weight: .medium)
                        .multilineTextAlignment(.center).accessibilityIdentifier("token.details.name")
                    Text(strings.invariant(token.symbol)).oathFont(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("token.details.symbol")
                }.padding(.top, 16)
                VStack(spacing: 0) {
                    detail(.tokenNetwork, value: token.network.chain.name, id: "network")
                    detail(.tokenStandard, value: token.standardText(strings: strings), id: "standard", invariant: false)
                    if let decimals = token.decimals {
                        detail(.tokenDecimals, value: String(decimals), id: "decimals")
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.text(.tokenContract)).oathFont(.caption).foregroundStyle(.secondary)
                    Text(token.address).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("token.details.address")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                Text(strings.text(.tokenVerifyDetail)).oathFont(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                VStack(spacing: OathActionMetrics.spacing) {
                    OathActionButton(title: strings.text(copied ? .addressCopied : .tokenCopyAddress), appearance: .secondary) {
                        OathClipboard.copy(token.address); copied = true
                    }.accessibilityIdentifier("token.copy")
                    OathActionButton(title: strings.text(added ? .tokenAdded : .addToken),
                                     icon: added ? "checkmark" : "plus",
                                     accent: added ? OathActionButton.successAccent : nil,
                                     isWorking: adding, isInteractionBlocked: adding) {
                        if added { dismiss() } else { add() }
                    }
                    .disabled(!session.isUnlocked || session.displayedProfile?.id.uuidString != walletID ||
                              session.displayedProfile?.addresses.contains(where: { $0.chain == token.network.chain }) != true)
                    .accessibilityHint(added ? strings.text(.close) : "")
                    .accessibilityIdentifier(added ? "token.done" : "token.confirm")
                }.oathActionArea().padding(.bottom, 20)
            }
        }
        .presentationBackground(Color(uiColor: OathSurfaceColors.groupedCanvas))
        .oathHapticFeedback(.success, trigger: added, when: added)
        .oathHapticFeedback(.error, trigger: failed, when: failed)
        .alert(strings.text(.tokenAddFailed), isPresented: $failed) {
            if #available(iOS 26.0, *) {
                OathButton(role: .confirm) {}
                    .accessibilityLabel(strings.text(.done))
                    .accessibilityIdentifier("confirmation.done")
                    .oathConfirmationControl()
            } else {
                OathButton(strings.text(.done)) {}
                    .accessibilityIdentifier("confirmation.done")
                    .oathConfirmationControl()
            }
        }
        .onChange(of: session.isUnlocked) { _, unlocked in if !unlocked { work?.cancel(); dismiss() } }
        .onDisappear { work?.cancel() }
    }

    private func detail(_ title: OathStringKey, value: String, id: String, invariant: Bool = true) -> some View {
        HStack(spacing: 20) {
            Text(strings.text(title)).oathFont(.body).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(invariant ? strings.invariant(value) : value).oathFont(.body).multilineTextAlignment(.trailing)
                .accessibilityIdentifier("token.details.\(id)")
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func add() {
        guard !adding, !added else { return }
        adding = true
        work = Task {
            defer { adding = false }
            await OathDiagnostics.withChain(token.network.id) {
                do {
                    try await session.addToken(token, walletID: walletID, showOnHome: true)
                    try Task.checkCancellation()
                    added = true
                } catch is CancellationError { }
                catch {
                    guard !Task.isCancelled else { return }
                    OathDiagnostics.record(error, component: "explore", operation: "add_token")
                    failed = true
                }
            }
        }
    }
}
