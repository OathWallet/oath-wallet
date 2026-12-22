import SwiftUI
import OathDatabase
import OathDiagnostics

/// The production send composer uses actual holdings and address-book data.
/// Bitcoin submits through its authenticated, persisted send service.
struct OathSendFlow: View {
    let session: OathWalletSession
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var model: OathSendModel
    @State private var bitcoin = OathBitcoinSendModel()
    @State private var sui = OathSuiSendModel()
    @State private var xrpl = OathXrplSendModel()
    @State private var stellar = OathStellarSendModel()
    @State private var ton = OathTonSendModel()
    @State private var solana = OathSolanaSendModel()
    @State private var evm = OathEVMSendModel()
    @State private var arc = OathArcSendModel()
    @State private var aptos = OathAptosSendModel()
    @State private var thorchain = OathThorchainSendModel()
    @State private var polkadot = OathPolkadotSendModel()
    @State private var near = OathNearSendModel()
    @State private var tron = OathTronSendModel()
    @State private var reviewSheetHeight: CGFloat?
    @State private var retry = UUID()
    @State private var scannedAssetSearch = OathTokenSearchModel()
    private let scannedRecipient: OathScannedRecipient?

    init(session: OathWalletSession, walletID: String? = nil, holdingID: String? = nil,
         scannedRecipient: OathScannedRecipient? = nil, initialHolding: Holding? = nil,
         recipient: SendRecipient? = nil, startsScannedAmount: Bool = false) {
        self.session = session
        self.scannedRecipient = scannedRecipient
        let model = OathSendModel(walletID: walletID ?? session.displayedProfile?.id.uuidString ?? "",
                                 holdingID: initialHolding == nil ? holdingID : nil, recipient: recipient,
                                 scannedRecipient: scannedRecipient)
        if let initialHolding, let snapshot = session.portfolio {
            if startsScannedAmount, let scannedRecipient {
                model.startScannedSend(initialHolding, from: snapshot, recipient: scannedRecipient)
            } else {
                model.choose(initialHolding, from: snapshot, scannedRecipient: scannedRecipient)
            }
        } else if let snapshot = session.portfolio {
            model.prepareInitialSelection(from: snapshot)
        }
        _model = State(initialValue: model)
    }

    private var allowed: Bool { session.isUnlocked && !session.resetting && session.wallets.contains { $0.id == model.walletID } }
    // A swipe must not tear down signing/submission work or bypass the lock.
    private var isSubmitting: Bool {
        (bitcoin.busy && bitcoin.quote != nil) || (sui.busy && sui.quote != nil) ||
        (xrpl.busy && xrpl.quote != nil) || (stellar.busy && stellar.quote != nil) ||
        (ton.busy && ton.quote != nil) || (solana.busy && solana.quote != nil) ||
        (evm.busy && evm.quote != nil) || (arc.busy && arc.quote != nil) ||
        (aptos.busy && aptos.quote != nil) || (thorchain.busy && thorchain.quote != nil) ||
        (polkadot.busy && polkadot.quote != nil) || (near.busy && near.quote != nil) ||
        (tron.busy && tron.quote != nil)
    }
    private var observationID: String { "\(allowed)-\(model.walletID)-\(session.portfolio?.currency ?? "USD")-\(retry)" }
    private var permittedNetworks: Set<OathImportChain>? {
        let scannedNetworks = scannedRecipient.map { Set($0.networks) }
        guard let recipientNetworks = model.recipientNetworks else { return scannedNetworks }
        return scannedNetworks.map { recipientNetworks.intersection($0) } ?? recipientNetworks
    }
    private var tokenSearchRequest: OathTokenSearchRequest {
        .init(query: model.query, walletID: model.walletID,
              active: allowed && !session.changingWallet && model.path.isEmpty,
              snapshot: model.snapshot,
              permittedNetworks: permittedNetworks, scope: model.searchScope)
    }

    var body: some View {
        NavigationStack(path: $model.path) {
            assetPicker
                .navigationTitle(strings.text(.sendChooseAsset))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) {
                    OathCloseButton(systemImage: "chevron.down") { dismiss() }
                        .accessibilityIdentifier("send.close")
                } }
                .navigationDestination(for: OathSendModel.Step.self) { step in
                    Group {
                        if model.holding != nil {
                            switch step {
                            case .recipient:
                                OathSendRecipientPage(model: model, allowed: allowed)
                                    .navigationTitle(strings.text(.sendRecipient))
                            case .amount:
                                OathSendAmountPage(model: model, session: session) {
                                    guard model.path.last != .review else { return false }
                                    guard model.prepareReview(locale: strings.language.locale) else { return false }
                                    // Start in this tap, before SwiftUI presents review. The
                                    // flow owns the task across the navigation transition.
                                    bitcoin.prepare(model: model, session: session)
                                    sui.prepare(model: model, session: session)
                                    xrpl.prepare(model: model, session: session)
                                    stellar.prepare(model: model, session: session)
                                    tron.prepare(model: model, session: session)
                                    ton.prepare(model: model, session: session)
                                    solana.prepare(model:model,session:session)
                                    evm.prepare(model:model,session:session)
                                    arc.prepare(model:model,session:session)
                                    aptos.prepare(model: model, session: session)
                                    thorchain.prepare(model: model, session: session)
                                    near.prepare(model: model, session: session)
                                    polkadot.prepare(model: model, session: session)
                                    return true
                                }
                                    .navigationTitle(strings.text(.sendAmount))
                            case .review:
                                OathSendReviewPage(model: model, session: session, bitcoin: bitcoin, sui: sui, xrpl: xrpl, stellar: stellar, tron: tron, ton: ton, solana: solana, aptos: aptos, thorchain: thorchain, evm: evm, arc: arc, polkadot: polkadot, near: near, onClose: { dismiss() }, sheetHeight: $reviewSheetHeight)
                            }
                        }
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .oathNativeLocalization()
                    .background(Color(uiColor: OathSurfaceColors.canvas).ignoresSafeArea())
                }
                .oathNativeLocalization()
                .background(Color(uiColor: OathSurfaceColors.canvas).ignoresSafeArea())
        }
        .background(Color(uiColor: OathSurfaceColors.canvas).ignoresSafeArea())
        .oathLanguage(strings.language)
        .environment(\.oathScanSession, session)
        .oathInteractionBlocked(!allowed)
        .modifier(OathSendSheetSizing(height: model.path.last == .review ? reviewSheetHeight : nil))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(!allowed || isSubmitting)
        .task(id: scenePhase == .active ? model.balanceIdentity(session: session) : nil) {
            guard scenePhase == .active, allowed, model.balanceIdentity(session: session) != nil else {
                model.invalidateBalancePreparation()
                return
            }
            await model.startBalancePreparation(session: session)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.invalidateBalancePreparation() }
        }
        .task(id: observationID) {
            guard allowed else { return }
            await model.observe(currency: session.portfolio?.currency ?? "USD")
        }
        .task(id: model.scannedAssetResolution?.id) {
            guard allowed, !session.changingWallet else { return }
            await model.resolveScannedAsset { request, snapshot in
                let recipient = request.recipient
                guard let reference = recipient.token, reference != "native" else { return nil }
                await scannedAssetSearch.search(reference, available: Set(recipient.networks), requiredReference: reference)
                guard !Task.isCancelled, allowed, !session.changingWallet,
                      session.displayedProfile?.id.uuidString == snapshot.wallet.id,
                      model.walletID == snapshot.wallet.id, model.scannedAssetResolution?.id == request.id,
                      let current = model.snapshot, current.wallet.id == snapshot.wallet.id,
                      current.accounts.contains(where: { account in account.id == request.accountID && recipient.networks.contains(where: { $0.id == account.networkID }) }) else { return nil }
                let matches = scannedAssetSearch.results.filter {
                    recipient.matchesAsset(networkID: $0.network.id, reference: $0.isNativeRepresentation ? "native" : $0.reference, symbol: $0.symbol)
                }
                guard matches.count == 1, let token = matches.first else { return nil }
                if recipient.sharedPaymentScope == .asset {
                    // Resolve persisted metadata before opening Amount. Otherwise
                    // a failed background add leaves an unspendable preview with
                    // no retry. Cancellation/lookup failures stay on this picker.
                    let updated = await OathDiagnostics.$chain.withValue(token.network.id) {
                        await OathDiagnostics.$operationID.withValue(UUID()) {
                            await OathDiagnostics.attempt("resolve_shared_payment_asset") {
                                try await session.addToken(token, walletID: current.wallet.id)
                            }
                        }
                    }
                    guard !Task.isCancelled, allowed, !session.changingWallet,
                          session.displayedProfile?.id.uuidString == snapshot.wallet.id,
                          model.scannedAssetResolution?.id == request.id,
                          let updated, updated.wallet.id == snapshot.wallet.id,
                          let holding = updated.holdings.first(where: {
                              $0.accountID == request.accountID && recipient.matchesAsset(networkID: $0.networkID, reference: $0.reference, symbol: $0.symbol)
                          }) else { return nil }
                    return (holding, updated)
                }
                var selected: (Holding, WalletSnapshot)?
                session.tokenSelection.select(token, walletID: current.wallet.id, snapshot: current, accountID: request.accountID, add: { token, walletID in
                    try await session.addToken(token, walletID: walletID)
                }, onSelected: { holding, updated in selected = (holding, updated) })
                return selected
            }
        }
        .onChange(of: model.path) { _, path in
            guard path.last != .review else { return }
            reviewSheetHeight = nil
            bitcoin.cancel(); sui.cancel(); xrpl.cancel(); stellar.cancel(); tron.cancel(); near.cancel(); polkadot.cancel(); solana.cancel(); aptos.cancel(); thorchain.cancel(); arc.cancel(); evm.cancel(); ton.cancel()
        }
        .onChange(of: allowed) { _, allowed in
            // The session may see removal before the database observation delivers it.
            if !allowed && session.isUnlocked && !session.wallets.contains(where: { $0.id == model.walletID }) {
                model.senderUnavailable()
            }
            if !allowed { model.invalidateBalancePreparation(); model.cancelScannedAssetResolution(); scannedAssetSearch.reset(); bitcoin.cancel(); sui.cancel(); xrpl.cancel(); stellar.cancel(); tron.cancel(); near.cancel(); polkadot.cancel(); solana.cancel(); aptos.cancel(); thorchain.cancel(); arc.cancel(); evm.cancel(); ton.cancel() }
        }
        .onChange(of: session.changingWallet) { _, changing in
            if changing { model.invalidateBalancePreparation(); model.cancelScannedAssetResolution(); scannedAssetSearch.reset(); bitcoin.cancel(); sui.cancel(); xrpl.cancel(); stellar.cancel(); tron.cancel(); near.cancel(); polkadot.cancel(); solana.cancel(); aptos.cancel(); thorchain.cancel(); arc.cancel(); evm.cancel(); ton.cancel() }
        }
        .onDisappear { model.invalidateBalancePreparation(); model.cancelScannedAssetResolution(); scannedAssetSearch.reset(); bitcoin.cancel(); sui.cancel(); xrpl.cancel(); stellar.cancel(); tron.cancel(); near.cancel(); polkadot.cancel(); solana.cancel(); aptos.cancel(); thorchain.cancel(); arc.cancel(); evm.cancel(); ton.cancel() }
        .accessibilityIdentifier("send.flow")
    }

    private var assetPicker: some View {
        Group {
            if scannedRecipient?.sharedPaymentScope == .asset {
                assetPickerContent
            } else {
                assetPickerContent
                    .modifier(OathAssetSearchFilter(query: $model.query, scope: $model.searchScope, permittedNetworks: permittedNetworks))
            }
        }.scrollDismissesKeyboard(.interactively)
    }

    private var assetPickerContent: some View {
        // Capture one list for this update. Lazy row creation must not ask the
        // model to filter the full portfolio again as each row scrolls in.
        let available = model.holdings
        let holdings = scannedRecipient?.prioritized(available, network: { $0.networkID }, reference: { $0.reference }, symbol: { $0.symbol }) ?? available
        let firstID = holdings.first?.id
        let searchRequest = tokenSearchRequest
        return OathEmptyStateScrollView(centersContent: (holdings.isEmpty && !searchRequest.showsCatalogResults) || model.failed) {
            VStack(spacing: 0) {
                if model.loading && model.snapshot == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(36)
                } else if model.failed {
                    OathEmptyState(title: strings.text(.sendLoadFailed), systemImage: "exclamationmark.circle", isError: true) {
                        OathActionButton(title: strings.text(.tryAgain), appearance: .secondary) { retry = UUID() }
                    }.padding(20)
                } else if model.needsSharedPaymentAccount {
                    Text(strings.text(.privateKeyAccount)).oathFont(.caption).foregroundStyle(.secondary).padding(.top, 20)
                    ForEach(model.sharedPaymentAccounts, id: \.id) { account in
                        OathButton {
                            model.selectSharedPaymentAccount(account.id)
                        } label: {
                            Text(account.address).font(.body.monospaced())
                                .environment(\.layoutDirection, .leftToRight)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                        }.buttonStyle(OathSettingsRowButtonStyle())
                    }
                } else if model.scannedAssetResolution != nil {
                    ProgressView().frame(maxWidth: .infinity).padding(36)
                } else if scannedRecipient?.sharedPaymentScope == .asset && (holdings.isEmpty || model.scannedAssetUnavailable) {
                    OathEmptyState(title: strings.text(model.sharedPaymentAccounts.isEmpty ? .tokenNetworkUnavailable : .sendLoadFailed),
                                   systemImage: "exclamationmark.circle") {
                        if !model.sharedPaymentAccounts.isEmpty && scannedRecipient?.token != "native" {
                            OathActionButton(title: strings.text(.tryAgain), appearance: .secondary) { model.retrySharedPaymentAsset() }
                        }
                    }.padding(20)
                } else if holdings.isEmpty && !searchRequest.showsCatalogResults {
                    OathEmptyState(strings.text(.sendNoAssets), systemImage: "magnifyingglass")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(holdings) { holding in
                            OathButton(feedback: nil) { model.choose(holding, scannedRecipient: scannedRecipient) } label: {
                                OathAssetSelectionRow(holding: holding, currency: model.currency, showsSeparator: holding.id != firstID).equatable()
                            }.buttonStyle(OathSettingsRowButtonStyle())
                                .accessibilityIdentifier("send.asset.\(holding.id)")
                        }
                    }
                }
                if scannedRecipient?.sharedPaymentScope != .asset && searchRequest.showsCatalogResults && model.snapshot != nil && !model.failed {
                    OathTokenPickerSearch(request: searchRequest, session: session, hasSavedMatches: !holdings.isEmpty) { holding, snapshot in
                        model.choose(holding, from: snapshot, scannedRecipient: scannedRecipient)
                    }
                }
            }.frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .id(model.searchScope)
    }

}

/// Keep the same native detent installed across navigation, passcode and receipt updates.
struct OathSendSheetSizing: ViewModifier {
    let height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background {
            OathNavigationSheetDetentAnchor(contentHeight: height, reduceMotion: reduceMotion, addsNavigationInset: false)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct OathSendLogo: View {
    let holding: Holding
    var size: CGFloat = 48
    var showsChainBadge = true
    var body: some View {
        OathBadgedAssetLogo(networkID: holding.networkID, isNative: holding.reference == "native",
            source: holding.logo, symbol: holding.symbol, identity: holding.artworkIdentity, size: size,
            showsChainBadge: showsChainBadge)
    }
}
