import OathDiagnostics
import OathAnkr
import OathBitcoin
import OathDatabase
import SwiftUI

extension OathLiFiCatalog {
    static let shared = app(session: URLSession(configuration: .ephemeral), storesCatalog: true)

    static func app(session: URLSession, storesCatalog: Bool = false) -> OathLiFiCatalog {
        let origin = OathSwapService.localBackend ?? OathSwapService.api
        let cache = URL.cachesDirectory.appendingPathComponent("OathLiFi/v1", isDirectory: true)
            .appendingPathComponent("\(origin.host ?? "local")-\(origin.port ?? 443)", isDirectory: true)
        let evm: [UInt64: OathImportChain] = Dictionary(uniqueKeysWithValues: OathTokenNetwork.all.compactMap { entry in
            guard entry.chain.isEVM, let id = entry.chainID else { return nil }
            return (id, entry.chain)
        })
        return OathLiFiCatalog(session: session, origin: origin, evm: evm, directory: storesCatalog ? cache : nil,
           starterURL: storesCatalog ? Bundle.main.url(forResource: "LiFiSwapDefaults", withExtension: "json") : nil,
           additionalNetworks: OathUniswapDeployments.networks(evm: evm) + OathThorchainSwap.catalogNetworks,
           additionalTokens: { OathUniswapDeployments.tokens(chain: $0) + OathThorchainSwap.tokens(chain: $0) },
           thorchainClient: OathSwapService.localBackend == nil ? .init() : nil,
           uniswapQuote: { intent, pinned in try await OathUniswapClient.shared.quote(intent, pinned: pinned) },
           canonical: { address, chain in
            // Unsupported token forms are expected when matching an external catalog to the wallet.
            try? TokenDiscoveryNetworks.canonical(address, network: chain.id)
        })
    }
}

private struct SwapCatalogKey: EnvironmentKey { static let defaultValue = OathLiFiCatalog.shared }
extension EnvironmentValues {
    var oathSwapCatalog: OathLiFiCatalog {
        get { self[SwapCatalogKey.self] }
        set { self[SwapCatalogKey.self] = newValue }
    }
}

/// Read the saved display data while Home is available, independently of which tab is selected.
/// This view owns no navigation and never starts quote, approval or signing work.
struct OathSwapScreenWarmup: View {
    let session: OathWalletSession
    let active: Bool
    var scope: OathSwapWalletScope = .unrestricted
    @Environment(\.oathSwapCatalog) private var catalog

    private struct CatalogRequest: Equatable {
        let identity: OathSwapScreenState.Identity
        let networks: Set<String>
    }
    private var snapshot: OathWalletSession.PortfolioContext? {
        guard active, session.isUnlocked, !session.changingWallet, !session.resetting,
              let snapshot = session.portfolioContext, snapshot.wallet.supportsActiveUse,
              snapshot.wallet.id == session.displayedProfile?.id.uuidString else { return nil }
        return snapshot
    }
    private var catalogRequest: CatalogRequest? {
        guard let snapshot else { return nil }
        return .init(identity: .init(wallet: snapshot.wallet.id, selection: snapshot.selectedAccount),
                     networks: Set(snapshot.accounts.map(\.networkID)))
    }
    private var inventoryRequest: OathSwapInventoryRequest? {
        guard let snapshot, let options = session.swapScreen.options, !options.networks.isEmpty,
              session.swapScreen.draft.source != nil else { return nil }
        return .init(scope: .init(wallet: snapshot.wallet.id, accounts: snapshot.accounts, selection: snapshot.selectedAccount),
            currency: snapshot.currency, networks: options.networks.filter { scope.includes($0.chain) }, source: session.swapScreen.draft.source?.walletKey)
    }

    var body: some View {
        Color.clear
            .task(id: catalogRequest, priority: .utility) { [catalogRequest] in
                guard let request = catalogRequest else { return }
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    await session.swapScreen.prepareCatalog(for: request.identity, walletNetworks: request.networks,
                        catalog: catalog, saved: OathSwapPair.saved(for: request.identity.wallet), scope: scope)
                }
            }
            .task(id: inventoryRequest, priority: .utility) { [inventoryRequest] in
                guard let request = inventoryRequest else { return }
                let vault = session.vault
                await session.swapScreen.prepareInventory(request, read: {
                    let database = try await vault.database()
                    return try await database.swapHoldings(walletID: request.scope.wallet, currency: request.currency)
                }, bitcoinAddresses: {
                    let database = try await vault.database()
                    return try await database.bitcoinSwapSourceAddresses(walletID: request.scope.wallet)
                }, validate: { OathScanAddress.decode($0, chain: $1) != nil },
                   isCurrent: { self.inventoryRequest == request })
            }
    }
}

struct OathSwapScreen: View {
    let active: Bool
    let balancesHidden: Bool
    let session: OathWalletSession
    var scope: OathSwapWalletScope = .unrestricted
    var agreementStore = OathSwapAgreementStore.shared
    @State var balanceReads = OathSwapBalanceReads()
    @State private var deferredRecovery: OathSwapNotice?
    private typealias InventoryRequest = OathSwapInventoryRequest
    private var screen: OathSwapScreenState { session.swapScreen }
    private var inventoryBuilder: OathSwapWalletInventoryBuilder { screen.inventoryBuilder }
    private var inventory: (request: InventoryRequest, value: OathSwapWalletInventory)? {
        get { screen.inventory }
        nonmutating set { screen.inventory = newValue }
    }
    private var inventoryRequest: InventoryRequest? {
        guard let wallet = currentWalletID, !session.changingWallet, !session.resetting,
              let snapshot = session.portfolioContext, snapshot.wallet.id == wallet, snapshot.wallet.supportsActiveUse else { return nil }
        return .init(scope: .init(wallet: wallet, accounts: snapshot.accounts, selection: session.selectedHomeAccount),
                     currency: currency, networks: networks, source: draft.source?.walletKey)
    }
    private var walletInventory: OathSwapWalletInventory? {
        // A pair change needs new receive-picker preferences, but the already
        // prepared account/balance directory is still valid for this wallet.
        guard let inventory, let request = inventoryRequest, inventory.request.hasSameWallet(as: request) else { return nil }
        return inventory.value
    }
    @Environment(\.oathSwapCatalog) private var catalog
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.dynamicTypeSize) private var typeSize
    private var options: OathSwapOptions? {
        get { screen.options }
        nonmutating set { screen.options = newValue }
    }
    private var networks: [OathSwapNetwork] {
        let available = options?.networks ?? []
        return scope == .unrestricted ? available : available.filter { scope.includes($0.chain) }
    }
    private var draft: OathSwapDraft {
        get { screen.draft }
        nonmutating set { screen.draft = newValue }
    }
    @State private var path: [OathSwapDraft.Side] = []
    @State private var review: OathSwapReview?
    @State private var agreementStage = OathSwapAgreementStage.loading
    @State private var confirming = false
    @State private var loadAttempt = 0
    @State private var catalogFailed = false
    @State private var format = OathSendAmountFormat(locale: .current, currency: "USD")
    @Environment(\.scenePhase) private var scenePhase
    @State private var quote = OathSwapQuoteModel()
    @State private var quoteAttempt = 0
    @State private var refreshQuoteID: OathSwapReview.ID?
    @State private var requestedReview: OathSwapReview.ID?
    @State private var recoveredSelection: OathReviewedSwap?
    @State private var maximumDebit: String?
    @State private var usesMaximum = false
    @State private var maximumRequest: OathSwapCheckout?
    @State private var maximumCandidate: OathSwapFunding.Maximum?
    @State private var maximumError: OathSwapNotice?
    @State private var maximumReprices = 0
    @State private var feeDeposit: OathWalletAddress?
    @State private var fundingAttempt = 0
    @State private var fundingResult: FundingResult?
    @State private var verifiedPayBalance: (key: OathSwapBalanceReads.Key, amount: String)?
    private typealias FundingKey = OathSwapFundingIdentity
    private struct FundingResult {
        let key: FundingKey
        let attempt: Int
        let issue: OathSwapNotice?
        let generation: UUID
        let preparation: OathSwapPreparation?
        let routePreparation: OathSwapRoutePreparation?
    }
    private struct FundingTask: Equatable { let key: FundingKey; let attempt: Int; let generation: UUID }
    private var currentWalletID: String? { session.isUnlocked ? session.displayedProfile?.id.uuidString : nil }
    private var walletNetworks: Set<String> {
        if let snapshot = session.portfolioContext, snapshot.wallet.id == currentWalletID {
            return Set(snapshot.accounts.map(\.networkID))
        }
        return Set(session.displayedProfile?.addresses.map(\.chain.id) ?? [])
    }

    private struct CatalogRequest: Equatable { let wallet: String?; let scope: OathSwapWalletScope }
    private struct PairRequest: Equatable { let wallet: String?; let pay: String; let receive: String?; let retry: Int }
    @State private var metadataRequest: PairRequest?
    @State private var pendingMetadata: Set<UInt64> = []
    private var pairRequest: PairRequest? {
        guard active, let pay = draft.source else { return nil }
        return .init(wallet: currentWalletID, pay: pay.id, receive: draft.destination?.id, retry: loadAttempt)
    }

    private var waitingForCatalog: Bool { networks.isEmpty && !catalogFailed }

    private func waitingForMetadata(on network: OathSwapNetwork?) -> Bool {
        guard let network, network.chain.supportsTokens, let request = pairRequest, !catalogFailed else { return false }
        return metadataRequest != request || pendingMetadata.contains(network.id)
    }

    private func waitingForAsset(_ side: OathSwapDraft.Side) -> Bool {
        if side == .pay { return draft.source == nil && waitingForCatalog }
        return draft.destination == nil && (waitingForCatalog ||
            (draft.automaticReceive && waitingForMetadata(on: draft.source?.network)))
    }

    private struct QuoteTask: Equatable { let wallet: String; let id: OathSwapReview.ID; let attempt: Int }
    private var accountReview: OathSwapReview? {
        guard var review = draft.review(locale: locale),
              scope.permits(from: review.source.network.chain, to: review.destination.network.chain) else { return nil }
        // Keep an indicative payout for amounts the account cannot fund. Some
        // providers otherwise silently lower the input to the spendable balance.
        if let balance = payBalance(for: review.source, holding: availableHolding),
           EVMSendAmount.less(balance, review.atomic) { return review }
        if let quoteSender, let recipient {
            review.accounts = .init(sender: quoteSender, recipient: recipient.address)
        }
        return review
    }
    private var quoteDraft: OathSwapReview? {
        guard active, scenePhase == .active, path.isEmpty, !catalogFailed else { return nil }
        return accountReview
    }
    private var quoteTask: QuoteTask? {
        guard !confirming, let currentWalletID else { return nil }
        return quoteDraft.map { QuoteTask(wallet: currentWalletID, id: $0.id, attempt: quoteAttempt) }
    }

    // Repricing an indicative quote changes its generation and cancels the funding task.
    // Let the current attempt finish even when the provider needs more than one refresh interval.
    private var refreshGeneration: UUID? {
        guard quoteTask != nil, let item = quoteDraft, !checkingFunding, !quote.isComparing else { return nil }
        switch quote.phase(for: item) {
        case .available, .multipleSteps: return quote.generation
        default: return nil
        }
    }

    private var locale: Locale { strings.language.locale }
    private var currency: String { session.portfolioContext?.currency ?? locale.currency?.identifier ?? "USD" }
    private var surface: Color { Color(uiColor: OathSurfaceColors.networkBadge) }
    private var background: Color { Color(uiColor: OathSurfaceColors.groupedCanvas) }
    @Environment(\.verticalSizeClass) private var heightClass

    private var availableHolding: Holding? {
        guard let asset = draft.source else { return nil }
        return walletInventory?.pay.holdings[asset.walletKey]
    }

    private func receivingHolding(preferredSenderID: String?) -> Holding? {
        guard !balancesHidden, let asset = draft.destination, let inventory = walletInventory,
              let account = inventory.recipient(for: asset, senderID: preferredSenderID) else { return nil }
        return inventory.byAccount[asset.walletKey]?[account.id]
    }

    private func pickerNetworks(for side: OathSwapDraft.Side) -> [OathSwapNetwork] {
        if side == .receive, let source = draft.source {
            return networks.filter { scope.permits(from: source.network.chain, to: $0.chain) }
        }
        return networks.filter { scope.canPay(on: $0.chain) }
    }

    private func pickerBalances(for side: OathSwapDraft.Side) -> OathSwapPickerBalances {
        guard let inventory = walletInventory else { return .empty }
        if side == .pay { return inventory.pay }
        guard inventory.receiveSenderID == sender?.id else { return .empty }
        return inventory.receive
    }

    private func observeInventory(_ request: InventoryRequest) async {
        await OathDiagnostics.$operationID.withValue(UUID()) {
            do {
                let database = try await session.vault.database()
                for try await rows in database.observeSwapHoldings(walletID: request.scope.wallet, currency: request.currency) {
                    let addresses = try await database.bitcoinSwapSourceAddresses(walletID: request.scope.wallet)
                    let prepared = try await inventoryBuilder.prepare(request.scope, networks: request.networks, holdings: rows,
                        source: request.source, bitcoinAddresses: addresses, validate: { OathScanAddress.decode($0, chain: $1) != nil })
                    try Task.checkCancellation()
                    guard inventoryRequest == request else { return }
                    inventory = (request, prepared)
                }
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, inventoryRequest == request else { return }
                OathDiagnostics.record(error, component: "swap", operation: "observe_wallet_inventory")
            }
        }
    }

    private func availableAmount(_ row: Holding, for asset: OathSwapAsset) -> String? {
        guard let amount = row.amountAtomic else { return nil }
        return try? OathSwapBudget.scale(amount, from: row.decimals, to: asset.token.decimals)
    }

    private var sender: AccountRecord? {
        draft.source.flatMap { walletInventory?.sender(for: $0) }
    }

    private var quoteSender: String? {
        draft.source.flatMap { walletInventory?.quoteSender(for: $0) }
    }

    private var recipient: AccountRecord? {
        draft.destination.flatMap { walletInventory?.recipient(for: $0, senderID: sender?.id) }
    }

    private var fundingKey: FundingKey? {
        guard let item = quoteDraft, let sender, let recipient, let quoteSender else { return nil }
        let pay = availableHolding
        let native = walletInventory?.native[sender.id]
        return FundingKey(id: item.id, wallet: sender.walletID, sender: sender.id, recipient: recipient.id, quoteSender: quoteSender,
            pay: pay.flatMap { availableAmount($0, for: item.source) }, native: native?.amountAtomic)
    }

    private var fundingTask: FundingTask? {
        // Over-balance estimates have no accounts and can never start a funding check.
        // Waiting for one would also stop the next scheduled quote refresh.
        guard !confirming, maximumRequest == nil, !usesMaximum || maximumCandidate != nil,
              let key = fundingKey, key.id.accounts != nil,
              quote.availableID == key.id else { return nil }
        return .init(key: key, attempt: fundingAttempt, generation: quote.generation)
    }

    private var balanceKey: OathSwapBalanceReads.Key? {
        guard active, let asset = draft.source, let sender, let quoteSender else { return nil }
        let pay = availableHolding
        let native = walletInventory?.native[sender.id]
        return .init(wallet: sender.walletID, account: sender.id, owner: quoteSender, asset: asset.walletKey,
                     scope: session.selectedHomeAccount, pay: pay?.amountAtomic, native: native?.amountAtomic,
                     payDate: pay?.balanceObservedAt, nativeDate: native?.balanceObservedAt, attempt: fundingAttempt)
    }

    private var prefetchBalanceKey: OathSwapBalanceReads.Key? {
        guard !confirming, scenePhase == .active, path.isEmpty else { return nil }
        return balanceKey
    }

    private var checkingFunding: Bool {
        guard let task = fundingTask else { return false }
        return fundingResult?.key != task.key || fundingResult?.attempt != task.attempt || fundingResult?.generation != task.generation
    }

    private var waitingForPortfolio: Bool {
        guard let wallet = currentWalletID else { return false }
        return session.portfolioContext?.wallet.id != wallet && session.notice == nil
    }

    private var waitingForPayBalance: Bool {
        if waitingForPortfolio || checkingFunding { return true }
        // The account balance and indicative route can still be arriving independently.
        guard let item = quoteDraft, fundingKey != nil, case .loading = quote.phase(for: item) else { return false }
        return true
    }

    private func payBalance(for source: OathSwapAsset, holding: Holding?) -> String? {
        let cached = holding.flatMap { availableAmount($0, for: source) }
        // A balance belongs to this wallet, account and asset even while Max replaces the quote.
        if let checked = verifiedPayBalance, checked.key.wallet == currentWalletID,
           checked.key.asset == source.walletKey, checked.key.account == (holding?.accountID ?? sender?.id),
           checked.key.owner == quoteSender, checked.key.scope == session.selectedHomeAccount,
           checked.key.pay == holding?.amountAtomic {
            return checked.amount
        }
        return cached
    }

    private var payNotice: OathSwapNotice? {
        guard let source = draft.source else { return nil }
        if walletInventory != nil, sender == nil { return .account(network: source.network.chain.name) }
        guard maximumRequest == nil else { return nil }
        let balance = payBalance(for: source, holding: availableHolding)
        let error = draft.paymentError(available: balance, locale: locale)
        if let result = fundingResult, result.key == fundingKey, result.generation == quote.generation && result.attempt == fundingAttempt {
            // An offline read cannot make an amount above the last known balance affordable.
            if result.issue == .message(.sendBalanceUnknown), error == .insufficient { return .insufficient }
            if case .route = result.issue { return nil }
            return result.issue
        }
        // A fresh assessment owns the current quote. An older failed Max must
        // not mask its successful check or its more precise recovery action.
        if let maximumError {
            // Max may have probed a smaller input. The current amount's quote
            // owns route feedback, including a newer or more precise minimum.
            if case .route = maximumError, case .route? = receiveNotice { return nil }
            return maximumError
        }
        switch error {
        case .insufficient: return .insufficient
        case .balanceUnknown: return waitingForPayBalance ? nil : .message(.sendBalanceUnknown)
        case .precision: return .message(.sendTooPrecise)
        case .invalid: return .message(.sendAmountInvalid)
        case .zero, nil: return nil
        }
    }

    private var receiveNotice: OathSwapNotice? {
        guard let destination = draft.destination else { return nil }
        if walletInventory != nil, recipient == nil { return .account(network: destination.network.chain.name) }
        guard let item = quoteDraft else { return nil }
        if let result = fundingResult, result.key == fundingKey, result.generation == quote.generation && result.attempt == fundingAttempt,
           case .route = result.issue { return result.issue }
        switch quote.phase(for: item) {
        case .unavailable: return .route(.noRoute)
        case .multipleSteps(let route): return route.canPrepare ? nil : .route(.multipleSteps)
        case .failed(let issue): return .route(issue)
        default: return nil
        }
    }

    private var canReview: Bool {
        guard let item = quoteDraft, quote.canOpenReview(for: item) else { return false }
        return payNotice?.blocksQuoteReview != true && receiveNotice?.blocksQuoteReview != true
    }

    private func canAuthorize(_ item: OathSwapReview) -> Bool {
        guard maximumRequest == nil, item.accounts != nil, let key = fundingKey, key.id == item.id, let result = fundingResult, result.key == key else { return false }
        return quote.allowsAuthorization(of: item, funded: result.generation == quote.generation && result.attempt == fundingAttempt && payNotice == nil && receiveNotice == nil)
    }

    private func checkout(_ item: OathSwapReview) -> OathSwapCheckout? {
        guard let sender, let recipient, item.id == accountReview?.id else { return nil }
        return OathSwapCheckout(review: item, minimum: "0", sender: sender, recipient: recipient,
                                session: session, quoteSender: quoteSender)
    }

    private func maximumRead(_ request: OathSwapCheckout, balanceKey: OathSwapBalanceReads.Key) -> Task<OathSwapFunding.Maximum, Error> {
        let limit = maximumReprices > 0 ? request.atomic : nil
        return session.swapPreparation.maximum(for: request.id) { [catalog, session, balanceReads] in
            try await OathSwapFunding.maximum(request, catalog: catalog, vault: session.vault, session: session, upTo: limit) {
                try await balanceReads.budget(balanceKey, order: request, vault: session.vault)
            }
        }
    }

    private func preparation(for item: OathSwapReview, refresh: Bool = false) -> OathSwapWork? {
        guard let key = fundingKey, let order = checkout(item), let balanceKey, let received = quote.updated,
              let route = quote.displayRoute(for: item), quote.canOpenReview(for: item) else { return nil }
        // Never convert the provisional full balance into an executable order.
        guard !usesMaximum || (maximumRequest == nil && maximumCandidate?.order.atomic == item.atomic) else { return nil }
        let workKey = OathSwapWork.Key(funding: key, attempt: fundingAttempt, generation: quote.generation, maximum: maximumCandidate?.order.id)
        let retryFailure = refresh && fundingResult?.key == key && fundingResult?.attempt == fundingAttempt
            && fundingResult?.generation == workKey.generation && fundingResult?.issue != nil
        return session.swapPreparation.work(key: workKey, order: order, refresh: retryFailure) {
            [catalog, session, networks, maximumCandidate, balanceReads] in
            try Task.checkCancellation()
            return try await OathSwapFunding.selection(order: order, route: route, received: received,
                networks: networks, session: session, catalog: catalog, cached: maximumCandidate) {
                try await balanceReads.budget(balanceKey, order: order, vault: session.vault)
            }
        }
    }

    private func assessFunding(_ task: FundingTask) async {
        guard let item = quoteDraft, let balanceKey, let work = preparation(for: item) else { return }
        let outcome = await work.result.result
        let funds = await balanceReads.cached(balanceKey)
        guard !Task.isCancelled, task == fundingTask, work.order.isCurrent(in: session) else { return }
        if let funds, balanceKey == self.balanceKey { verifiedPayBalance = (balanceKey, funds.asset) }
        var issue: OathSwapNotice?
        var direct: OathSwapPreparation?
        var route: OathSwapRoutePreparation?
        switch outcome {
        case .success(.direct(let prepared)): direct = prepared
        case .success(.route(let prepared)): route = prepared
        case .failure(let error):
            if error is CancellationError { return }
            issue = OathSwapNotice.fundingNotice(error, source: item.source)
            if usesMaximum, !confirming, maximumReprices < 2,
               issue == .feeReserve || (item.source.isNative && (issue == .funding(.networkFee) ||
                issue == .funding(.minimumBalance) || issue == .funding(.additionalCosts))) {
                maximumReprices += 1
                fundingAttempt += 1
                fundingResult = nil
                maximumCandidate = nil
                maximumError = nil
                maximumRequest = work.order
                return
            }
            if issue == nil {
                OathDiagnostics.record(error, component: "swap", operation: "check_draft_funding",
                                       context: ["chain": work.order.sourceNetwork])
                issue = .preparation(error, source: item.source)
            }
        }
        if issue == nil { maximumError = nil }
        fundingResult = .init(key: task.key, attempt: task.attempt, issue: issue, generation: task.generation,
                              preparation: direct, routePreparation: route)
    }

    private func refreshFunding() {
        if usesMaximum { selectMaximum() }
        else { fundingAttempt += 1 }
        retryQuote()
    }

    private func recoveryTitle(_ notice: OathSwapNotice) -> String? {
        if let deposit = notice.nativeDeposit(source: draft.source?.network) { return strings.format(.receiveAssetTitle, deposit.symbol) }
        return notice.recoveryKey.map(strings.text)
    }

    private func recover(_ notice: OathSwapNotice, side: OathSwapDraft.Side) {
        if notice == .feeReserve {
            selectMaximum()
        } else if let deposit = notice.nativeDeposit(source: draft.source?.network) {
            guard let snapshot = session.portfolio, let chain = OathImportChain.enabledCases.first(where: { $0.name == deposit.network }) else { return }
            let accounts = OathSwapCheckout.accounts(on: chain, in: session)
            let account = accounts.first(where: { $0.id == sender?.id }) ?? accounts.first(where: { $0.id == recipient?.id }) ?? accounts.first
            if let account { feeDeposit = OathReceiveAsset.feeAddress(for: account, address: account.address, in: snapshot) }
        } else if notice.recoveryKey == .sendChooseAsset {
            path = [side]
        } else if notice.recoveryKey == .sendEditAmount || notice.marksAmountInvalid {
            clearMaximum()
            draft.resetAmount()
        } else {
            refreshFunding()
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            editor
            .environment(\.oathShimmerActive, active && path.isEmpty && review == nil && feeDeposit == nil)
            .background(background.ignoresSafeArea())
            .navigationTitle(strings.text(draft.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    OathSwapActivityButton(model: session.swapActivity)
                }
            }
            .toolbarBackground(background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationDestination(for: OathSwapDraft.Side.self) { side in
                let available = pickerNetworks(for: side)
                let selected = side == .pay ? draft.source : draft.destination
                if let network = available.first(where: { $0.id == selected?.network.id }) ?? available.first {
                    OathSwapAssetPicker(networks: available, initial: network, side: side,
                                        selected: selected,
                                        excluded: side == .receive ? draft.source : nil,
                                        balances: pickerBalances(for: side), balancesHidden: balancesHidden,
                                        currency: currency, exchangeRate: session.displayExchangeRate,
                                        suggested: options?.suggested ?? [:], catalog: catalog) { asset in
                        let updateMaximum = usesMaximum && side == .receive
                        clearMaximum()
                        draft.select(asset, for: side)
                        let canKeepDestination = draft.destination.map { scope.permits(from: asset.network.chain, to: $0.network.chain) } ?? false
                        if side == .pay, draft.automaticReceive || !canKeepDestination {
                            draft.destination = options?.destination(for: asset, walletNetworks: walletNetworks, scope: scope)
                            draft.automaticReceive = true
                        }
                        rememberPair()
                        path.removeAll()
                        if updateMaximum { selectMaximum() }
                    }
                    .id(available.map(\.id))
                }
            }
            .toolbar(.visible, for: .tabBar)
        }
        .environment(\.oathShimmersWhileLoading, false)
        .oathNativeLocalization()
        .modifier(OathSwapAgreementAccess(stage: $agreementStage, store: agreementStore,
                                         active: active && session.isUnlocked, network: draft.source?.network.chain.id))
        .onChange(of: locale.identifier + "/" + currency, initial: true) { _, _ in
            format = OathSendAmountFormat(locale: locale, currency: currency)
        }
        .onChange(of: currency) { _, _ in draft.useTokenUnits() }
        .onChange(of: currentWalletID) { _, _ in
            review = nil
            confirming = false
            deferredRecovery = nil
            feeDeposit = nil
            fundingResult = nil
            verifiedPayBalance = nil
            path = []
            quote.reset()
            clearMaximum()
        }
        .onChange(of: session.selectedHomeAccount) { _, _ in
            if !confirming { review = nil }
            if usesMaximum { draft.resetAmount(); clearMaximum() }
        }
        .onChange(of: balancesHidden) { _, hidden in
            if hidden, usesMaximum { draft.resetAmount(); clearMaximum() }
        }
        .task(id: active && scenePhase == .active ? maximumRequest?.id : nil) {
            if active, scenePhase == .active, let request = maximumRequest { await resolveMaximum(request) }
        }
        .task(id: active ? inventoryRequest : nil) { [inventoryRequest] in
            if active, let request = inventoryRequest { await observeInventory(request) }
        }
        .task(id: active && scenePhase == .active ? CatalogRequest(wallet: currentWalletID, scope: scope) : nil) {
            guard active, scenePhase == .active, let wallet = currentWalletID else { return }
            while !Task.isCancelled {
                await loadNetworks(wallet: wallet)
                guard catalogFailed, wallet == currentWalletID else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                loadAttempt += 1
            }
        }
        .task(id: pairRequest) {
            if let request = pairRequest { await refreshPair(request) }
        }
        .task(id: active && draft.source?.walletDiscovered == true ? draft.source?.walletKey : nil) {
            await refreshWalletDetail(.pay)
        }
        .task(id: active && draft.destination?.walletDiscovered == true ? draft.destination?.walletKey : nil) {
            await refreshWalletDetail(.receive)
        }
        .task(id: quoteTask) {
            guard !Task.isCancelled, let task = quoteTask, let item = quoteDraft else { return }
            let forced = refreshQuoteID == item.id
            if forced { refreshQuoteID = nil }
            await quote.loadForEditor(item, networks: networks, catalog: catalog,
                                      immediate: review != nil || forced || usesMaximum, forceRefresh: forced)
            // A newly available price cannot fund a previously rejected Max.
            // Recheck the same draft and keep the displayed amount as its cap.
            guard !Task.isCancelled, quoteTask == task, quote.canOpenReview(for: item),
                  usesMaximum, maximumRequest == nil, maximumCandidate == nil,
                  maximumError == .route(.priceImpactTooHigh), let order = checkout(item) else { return }
            maximumError = nil
            maximumReprices = 1
            fundingAttempt += 1
            maximumRequest = order
        }
        .task(id: refreshGeneration) {
            guard let current = refreshGeneration else { return }
            while !Task.isCancelled, refreshGeneration == current {
                let delay = quote.remaining
                if delay <= .zero {
                    quoteAttempt += 1
                    return
                }
                // Receiving executable terms can extend the lifetime of this same generation.
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
        .task(id: prefetchBalanceKey) {
            guard let key = prefetchBalanceKey, let source = draft.source, let sender else { return }
            // This sender-only probe never asks for a quote or prepares a transaction.
            // Its balance is useful even before the receive asset has been selected.
            let item = OathSwapReview(source: source, destination: source, atomic: "0")
            guard let order = OathSwapCheckout(review: item, minimum: "0", sender: sender, recipient: sender, session: session,
                quoteSender: key.owner) else { return }
            await OathDiagnostics.$operationID.withValue(order.id) {
                await OathDiagnostics.withChain(order.sourceNetwork) {
                    let funds = await OathDiagnostics.attempt("prefetch_swap_balance") {
                        try await balanceReads.budget(key, order: order, vault: session.vault)
                    }
                    if let funds, key == prefetchBalanceKey { verifiedPayBalance = (key, funds.asset) }
                }
            }
        }
        .task(id: fundingTask) {
            guard let task = fundingTask else { return }
            await assessFunding(task)
            if !Task.isCancelled, task == fundingTask, let prepared = fundingResult?.preparation {
                quote.receivedExecutable(for: task.key.id, generation: task.generation, at: prepared.received)
            }
        }
        .onChange(of: editorNotices.pay ?? editorNotices.receive) { previous, notice in
            guard active, let notice else { return }
            if notice.marksAmountInvalid, previous?.marksAmountInvalid != true { OathHaptics.shared.play(.error) }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: notice.text(in: strings))
            }
        }
        .sheet(item: $feeDeposit, onDismiss: refreshFunding) { address in
            OathReceiveSheet(address: address, session: session, usesExactAddress: true).oathLanguage(strings.language)
        }
        .sheet(item: $review, onDismiss: {
            confirming = false
            recoveredSelection = nil
            session.swapActivity.reviewClosed()
            if let options { apply(options, saved: nil) }
            if let notice = deferredRecovery {
                deferredRecovery = nil
                let side: OathSwapDraft.Side = notice == receiveNotice || notice.isRouteSelection ? .receive : .pay
                recover(notice, side: side)
            }
        }) { presented in
            let item = usesMaximum ? presented.adjustingMaximum(to: accountReview) : presented
            let ready = canAuthorize(item)
            let direct: OathSwapPreparation? = if case .direct(let d) = recoveredSelection { d } else { ready ? fundingResult?.preparation : nil }
            let routed = recoveredSelection?.routeDraft ?? (ready ? fundingResult?.routePreparation : nil)
            let limits = checkout(item).flatMap { order in
                quote.displayRoute(for: item).flatMap { route in
                    OathSwapConsent(order: order, route: route, networks: networks, maximumDebit: maximumDebit,
                                    expiry: ContinuousClock.now.advanced(by: quote.remaining))
                }
            }
            // A multi-leg or allowance-bearing quote needs the exact executable
            // terms before the single authorization. Funding is already running.
            let consent = limits.flatMap { $0.canAuthorizePreview ? $0 : nil }
            let issue = [payNotice, receiveNotice].compactMap { $0 }.first {
                usesMaximum || consent == nil || $0.blocksQuoteReview
            }
            let preparedAmount = direct?.checkout.atomic ?? routed?.order.atomic
            let canContinue = item.allowsCheckout(usesMaximum: usesMaximum, preparedAmount: preparedAmount)
            OathSwapSheet(agreementStage: $agreementStage, review: item, quote: quote, format: format, retry: refreshFunding, session: session,
                          currency: currency, payPrice: price(for: item.source, holding: availableHolding),
                          receivePrice: price(for: item.destination, holding: receivingHolding(preferredSenderID: sender?.id)),
                          preparation: direct, routePreparation: routed,
                          checkoutChanged: { confirming = $0 }, canContinue: quote.canOpenReview(for: item) && issue == nil && canContinue,
                          consent: consent, makeWork: { usesMaximum ? nil : preparation(for: item, refresh: true) },
                          blockingNotice: issue,
                          recover: { notice in deferredRecovery = notice; review = nil },
                          didHandoff: {
                              fundingAttempt += 1
                              clearMaximum()
                              draft.resetAmount()
                              quote.reset()
                              refreshQuoteID = nil
                              fundingResult = nil
                              verifiedPayBalance = nil
                          })
                .oathLanguage(strings.language)
                .onAppear {
                    if let wallet = currentWalletID { session.swapActivity.reviewOpened(walletID: wallet) }
                }
        }
        .onChange(of: active && !session.swapActivity.reviewVisible && session.swapActivity.retry != nil, initial: true) { _, requestedRetry in
            guard requestedRetry, let retry = session.swapActivity.takeRetry() else { return }
            let saved = session.swapActivity.takePreparedReview(retry.activityID)
            let requested = saved?.review ?? retry.review
            guard scope.permits(from: requested.source.network.chain, to: requested.destination.network.chain) else { return }
            draft.source = requested.source
            draft.destination = requested.destination
            draft.useTokenUnits()
            draft.automaticReceive = false
            draft.input = OathSendAmount.units(requested.atomic, decimals: requested.source.token.decimals) ?? ""
            path = []
            clearMaximum()
            if let saved, saved.sessionGeneration == session.sendSessionGeneration, saved.foregroundVisit == session.foregroundVisit,
               saved.selection.order.isCurrent(in: session), requested.id == accountReview?.id {
                let elapsed = Date.now.timeIntervalSince(saved.selection.first.created)
                let route = saved.selection.routeDraft?.route ?? saved.selection.first.quote.previewRoute()
                if (0..<30).contains(elapsed), quote.accept(route, for: requested, received: .now.advanced(by: .seconds(-elapsed))) {
                    recoveredSelection = saved.selection
                    review = requested
                    return
                }
            }
            // A fresh review must wait for this attempt, even if the editor
            // already had a quote for the same pair and quantity.
            quote.reset()
            recoveredSelection = nil
            requestedReview = requested.id
            retryQuote()
        }
        .onChange(of: requestedReview != nil && requestedReview == accountReview?.id && canReview) { _, ready in
            guard ready, let item = accountReview, review == nil else { return }
            self.requestedReview = nil
            review = item
        }
        .onChange(of: accountReview?.id) { _, next in
            if requestedReview != next { requestedReview = nil }
        }
        .onChange(of: quoteDraft?.id) { _, next in
            session.swapPreparation.discardSpeculation(keeping: next, maximum: next == nil ? nil : maximumRequest?.id)
        }
    }

    private func rememberPair() {
        if let wallet = currentWalletID { OathSwapPair(draft)?.save(for: wallet) }
    }

    private func retryQuote() {
        refreshQuoteID = quoteDraft?.id
        quoteAttempt += 1
    }

    private func clearMaximum() {
        usesMaximum = false
        maximumDebit = nil
        maximumRequest = nil
        maximumCandidate = nil
        maximumError = nil
        maximumReprices = 0
    }

    private func selectMaximum() {
        guard maximumRequest == nil else { return } // Repeated taps share the current calculation.
        guard let source = draft.source, let sender, let balance = payBalance(for: source, holding: availableHolding) else { return }
        clearMaximum()
        usesMaximum = true
        fundingAttempt += 1
        fundingResult = nil
        maximumDebit = balance
        // Max responds synchronously. The background calculation may lower this ceiling
        // for reserved funds or gas, but can never overwrite a later user edit.
        draft.resetAmount()
        draft.input = OathSendAmount.units(balance, decimals: source.token.decimals) ?? ""
        guard let destination = draft.destination else { path = [.receive]; return }
        guard let recipient,
              let request = OathSwapCheckout(review: .init(source: source, destination: destination, atomic: balance),
                  minimum: "0", sender: sender, recipient: recipient, session: session, quoteSender: quoteSender) else {
            maximumError = .message(.walletUnavailable)
            return
        }
        maximumRequest = request
    }

    private func resolveMaximum(_ request: OathSwapCheckout) async {
        // A suspended view resumes the same Max request. Editing the draft or
        // switching wallets explicitly clears it and invalidates its result.
        defer { if !Task.isCancelled, maximumRequest?.id == request.id { maximumRequest = nil } }
        await OathDiagnostics.withChain(request.sourceNetwork) {
            await OathDiagnostics.$operationID.withValue(request.id) {
                do {
                    guard let balanceKey else { throw OathSwapFailure.changed }
                    let candidate = try await maximumRead(request, balanceKey: balanceKey).value
                    let amount = candidate.order.atomic
                    try Task.checkCancellation()
                    guard maximumRequest?.id == request.id, request.isCurrent(in: session) else { return }
                    maximumCandidate = candidate
                    maximumError = nil
                    draft.resetAmount()
                    draft.input = OathSendAmount.units(amount, decimals: request.source.token.decimals) ?? ""
                    if let route = candidate.route, let item = accountReview {
                        quote.seed(route, for: item, received: candidate.received)
                    }
                } catch {
                    guard !Task.isCancelled, maximumRequest?.id == request.id, request.isCurrent(in: session) else { return }
                    if let funding = OathSwapNotice.fundingNotice(error, source: request.source) {
                        maximumError = funding
                    } else {
                        OathDiagnostics.record(error, component: "swap", operation: "maximum", context: ["chain": request.sourceNetwork])
                        let issue = OathSwapNotice.preparation(error, source: request.source)
                        guard issue.refreshesAutomatically else { maximumError = issue; return }
                        // A preview refresh alone cannot recover a failed Max task.
                        // Retry with a new request identity and the old amount as a cap.
                        guard maximumReprices < 2 else { maximumError = issue.afterMaximumRetries; return }
                        let delay: Duration = issue == .route(.rateLimited) ? .seconds(30) : .seconds(3)
                        do { try await Task.sleep(for: delay) } catch { return }
                        guard !Task.isCancelled, maximumRequest?.id == request.id, request.isCurrent(in: session) else { return }
                        guard let item = accountReview, let next = checkout(item), next.matchesTerms(of: request) else {
                            maximumError = .message(.sendBalanceUnknown)
                            return
                        }
                        maximumReprices += 1
                        fundingAttempt += 1
                        maximumRequest = next
                    }
                }
            }
        }
    }

    private func refreshWalletDetail(_ side: OathSwapDraft.Side) async {
        guard active, let original = side == .pay ? draft.source : draft.destination, original.walletDiscovered == true else { return }
        let wallet = currentWalletID
        guard let detail = await catalog.walletTokenDetail(for: original, checkListing: true),
              !Task.isCancelled, wallet == currentWalletID, review == nil else { return }
        let current = side == .pay ? draft.source : draft.destination
        guard current?.walletKey == original.walletKey, current != detail else { return }
        if side == .pay { draft.source = detail } else { draft.destination = detail }
        rememberPair()
    }

    private func apply(_ choices: OathSwapOptions, saved: OathSwapPair?) {
        if review != nil {
            // A background catalog refresh must not dismiss a signed receipt or replace the reviewed pair.
            options = choices
            return
        }
        let oldSource = draft.source, oldDestination = draft.destination
        choices.apply(to: &draft, saved: saved, walletNetworks: walletNetworks, scope: scope)
        options = choices
        if oldSource != nil, oldSource?.id != draft.source?.id || oldDestination?.id != draft.destination?.id ||
            oldSource?.token.decimals != draft.source?.token.decimals || oldDestination?.token.decimals != draft.destination?.token.decimals {
            clearMaximum()
            quote.reset()
            review = nil
            rememberPair()
        }
    }

    private func loadNetworks(wallet: String?) async {
        catalogFailed = false
        let saved = wallet.flatMap { OathSwapPair.saved(for: $0) }
        let cached = await catalog.cachedNetworks()
        if !cached.isEmpty {
            let choices = await catalog.options(for: cached)
            guard !Task.isCancelled, wallet == currentWalletID else { return }
            apply(choices, saved: saved)
        }
        do {
            let latest = try await catalog.networks()
            if !latest.isEmpty, latest == cached { return }
            let choices = await catalog.options(for: latest)
            guard !Task.isCancelled, wallet == currentWalletID else { return }
            catalogFailed = latest.isEmpty
            apply(choices, saved: saved)
        } catch {
            // diagnostics: lifi-catalog-presentation
            // A background refresh can fail offline while the last catalog remains usable.
            guard !Task.isCancelled, wallet == currentWalletID else { return }
            catalogFailed = networks.isEmpty
        }
    }

    private func refreshPair(_ request: PairRequest) async {
        let selected = [draft.source, draft.destination].compactMap { $0 }
        let networks = selected.map(\.network).filter { $0.chain.supportsTokens }
        metadataRequest = request
        pendingMetadata = Set(networks.map(\.id))
        var stale: [OathSwapNetwork] = []
        var seen = Set<UInt64>()
        for network in networks where seen.insert(network.id).inserted {
            let snapshot = await catalog.tokenSnapshot(on: network)
            guard !Task.isCancelled, request == pairRequest else { return }
            if !snapshot.fresh { stale.append(network) }
        }
        // Rehydrate prices, logos and selected contracts from disk before waiting for a stale catalog to refresh.
        await applyCachedPair(request)
        guard !Task.isCancelled, request == pairRequest else { return }
        pendingMetadata = Set(stale.map(\.id))
        await withTaskGroup(of: UInt64?.self) { group in
            for network in stale {
                group.addTask { [catalog] in
                    do { _ = try await catalog.tokens(on: network) }
                    catch {
                        // diagnostics: lifi-catalog-presentation
                        guard !Task.isCancelled else { return nil }
                        // The catalog reports provider failures. Retain the last listing for this chain.
                    }
                    return network.id
                }
            }
            for await id in group {
                guard let id, !Task.isCancelled, request == pairRequest else { group.cancelAll(); return }
                await applyCachedPair(request)
                guard !Task.isCancelled, request == pairRequest else { group.cancelAll(); return }
                pendingMetadata.remove(id)
            }
        }
    }

    private func applyCachedPair(_ request: PairRequest) async {
        guard let current = options?.networks else { return }
        let choices = await catalog.options(for: current)
        guard !Task.isCancelled, request == pairRequest, current == options?.networks else { return }
        apply(choices, saved: nil)
    }

    private var editor: some View {
        let sender = availableHolding
        let recipient = receivingHolding(preferredSenderID: sender?.accountID)
        let payPrice = price(for: draft.source, holding: sender)
        let values = quoteValues(payPrice: payPrice, receivePrice: price(for: draft.destination, holding: recipient))
        return ViewThatFits(in: .vertical) {
            OathDeferredView { editorLayout(compact: false, sender: sender, recipient: recipient, payPrice: payPrice, values: values) }
            OathDeferredView { editorLayout(compact: true, sender: sender, recipient: recipient, payPrice: payPrice, values: values) }
        }
        .onChange(of: payPrice == nil) { _, unavailable in
            if unavailable { draft.useTokenUnits() }
        }
    }

    private func editorLayout(compact: Bool, sender: Holding?, recipient: Holding?, payPrice: Decimal?, values: OathSwapQuoteValues?) -> some View {
        let catalogReady = !networks.isEmpty
        let form = VStack(spacing: 0) {
            assetRow(.pay, asset: draft.source, holding: sender, payPrice: payPrice, values: values, compact: compact)
            // The control straddles the seam. Neither card owns its tap area.
            Color.clear.frame(height: 8).overlay { reverseButton }.zIndex(1)
            assetRow(.receive, asset: draft.destination, holding: recipient, payPrice: payPrice, values: values, compact: compact)
            if let values, let rate = values.rateText(locale: locale), let source = draft.source, let destination = draft.destination {
                let equation = strings.invariant("\(format.number("1")) \(source.symbol) = \(rate) \(destination.symbol)")
                let local = values.fiatPerInput.map { currencyFormat.money($0) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { rateLabels(equation, local: local) }
                    VStack(spacing: 3) { rateLabels(equation, local: local) }
                }
                .oathFont(.footnote, weight: .medium)
                .multilineTextAlignment(.center)
                .padding(.top, compact ? 10 : 16)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("swap.exchangeRate")
            } else if !compact && !typeSize.isAccessibilitySize && editorNotices.pay == nil && editorNotices.receive == nil {
                // Keep the keypad under the same fingers when a price arrives.
                Color.clear.frame(height: 32).accessibilityHidden(true)
            }
            formFeedback
        }
        .padding(.horizontal, 14).padding(.vertical, compact ? 6 : 12)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)

        let controls = VStack(spacing: 0) {
            OathAmountKeypad(format: format, amount: draft.fiatInput ?? draft.input,
                            allowsFraction: draft.fiatInput != nil || (draft.source?.token.decimals ?? 0) > 0,
                            identifierPrefix: "swap", compact: compact) { key in
                if draft.enter(key, price: payPrice, locale: locale) { clearMaximum() }
            }
            .disabled(!catalogReady || draft.source == nil)
            .padding(.horizontal, 8).padding(.vertical, compact ? 2 : 6)
            if let transfer = currentTransfer {
                transferButton(transfer, compact: compact)
            } else {
                reviewButton(compact: compact).disabled(!catalogReady)
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)

        return VStack(spacing: 0) {
            if compact && (heightClass == .compact || typeSize.isAccessibilitySize) {
                ScrollView {
                    VStack(spacing: 0) { form; controls }
                }
                .accessibilityIdentifier("swap.form")
            } else {
                if compact {
                    ScrollView { form }
                        .scrollBounceBehavior(.basedOnSize)
                        .accessibilityIdentifier("swap.form")
                } else {
                    form.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                controls.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Keep visual feedback and VoiceOver in sync without changing authorization checks.
    private var editorNotices: (pay: OathSwapNotice?, receive: OathSwapNotice?) {
        let pay = payNotice
        if pay?.marksAmountInvalid == true { return (pay, nil) }
        let hasQuote = accountReview.map { quote.canOpenReview(for: $0) } ?? false
        func visible(_ notice: OathSwapNotice?) -> OathSwapNotice? {
            guard let notice, !notice.refreshesAutomatically, usesMaximum || !hasQuote || notice.blocksQuoteReview else { return nil }
            return notice
        }
        return (visible(pay), visible(receiveNotice))
    }

    @ViewBuilder private var formFeedback: some View {
        let (pay, receive) = editorNotices
        let payFlagged = draft.source?.token.verificationStatus == "flagged"
        let receiveFlagged = draft.destination?.token.verificationStatus == "flagged"
        if pay != nil || receive != nil || payFlagged || receiveFlagged {
            VStack(alignment: .leading, spacing: 12) {
                if let pay {
                    OathSwapInlineFeedback(notice: pay, actionTitle: recoveryTitle(pay), recover: { recover(pay, side: .pay) })
                        .accessibilityIdentifier("swap.payError")
                }
                // Max and the live quote can report the same route rejection.
                // Keep one recovery action without hiding distinct funding errors.
                if let receive, receive != pay {
                    OathSwapInlineFeedback(notice: receive, actionTitle: recoveryTitle(receive), recover: { recover(receive, side: .receive) })
                        .accessibilityIdentifier("swap.receiveError")
                }
                if payFlagged, let asset = draft.source {
                    flaggedAssetWarning(asset).accessibilityIdentifier("swap.payWarning")
                }
                if receiveFlagged, let asset = draft.destination {
                    flaggedAssetWarning(asset).accessibilityIdentifier("swap.receiveWarning")
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("swap.feedback")
        }
    }

    private func flaggedAssetWarning(_ asset: OathSwapAsset) -> some View {
        Label {
            Text(verbatim: strings.text(.assetVerificationFlagged) + " · " +
                 strings.format(.sendAssetOnNetwork, asset.symbol, asset.network.chain.name))
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.footnote).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // Independent orders stay in Activity. Only the identical unsigned
    // preparation can replace the action for a nonempty draft.
    private var currentTransfer: OathSwapActivityItem? {
        let model = session.swapActivity
        guard let wallet = currentWalletID, wallet == model.walletID else { return nil }
        if !(draft.fiatInput ?? draft.input).isEmpty {
            // Keep the duplicate-checkout guard for the exact unsigned draft,
            // including when the user leaves the tab during preparation.
            guard let id = accountReview?.id else { return nil }
            return model.preparation { $0.id == id }
        }
        guard let item = model.editorTransfer, item.needsAttention, let source = draft.source, let destination = draft.destination,
              item.source?.network == source.network.chain.id, item.source?.reference == source.walletReference,
              item.destination?.network == destination.network.chain.id, item.destination?.reference == destination.walletReference else { return nil }
        return item
    }

    private func transferButton(_ item: OathSwapActivityItem, compact: Bool) -> some View {
        Button {
            let model = session.swapActivity
            guard active, let current = currentTransfer, current.id == item.id else { return }
            if model.isLocal(current.id), current.status == .readyForReview || current.status == .quoteChanged {
                model.requestReview(current.id)
            } else {
                model.openDetails(current.id)
            }
        } label: {
            HStack(spacing: 8) {
                OathSwapActivityLine(item: item, hidden: balancesHidden)
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.vertical, compact ? 4 : 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .accessibilityIdentifier("swap.activity.current")
    }

    private func reviewButton(compact: Bool) -> some View {
        return OathBottomAction(title: strings.text(draft.reviewTitle), identifier: "swap.primary",
                         isEnabled: canReview, isWorking: false) {
            guard canReview, let item = accountReview else { return }
            review = item
        }
        .padding(.horizontal, 16).padding(.vertical, compact ? 4 : 8)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .background(background, ignoresSafeAreaEdges: [])
    }

    private var canReverse: Bool {
        guard let source = draft.source, let destination = draft.destination else { return false }
        return scope.permits(from: destination.network.chain, to: source.network.chain)
    }

    private var reverseButton: some View {
        OathButton(feedback: .selection) {
            clearMaximum()
            draft.reverse()
            rememberPair()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(OathOnboardingColors.blue)
        }
        .oathGlassIconButton()
        .background(background, in: Circle())
        .padding(4).background(background, in: Circle())
        .disabled(!canReverse)
        .accessibilityLabel(strings.text(.swapReverseAssets)).accessibilityIdentifier("swap.reverse")
    }

    @ViewBuilder private func rateLabels(_ equation: String, local: String?) -> some View {
        Text(verbatim: equation)
        if let local { Text(verbatim: local).foregroundStyle(.secondary) }
    }

    private func assetRow(_ side: OathSwapDraft.Side, asset: OathSwapAsset?, holding: Holding?, payPrice: Decimal?,
                          values: OathSwapQuoteValues?, compact: Bool) -> some View {
        let paying = side == .pay
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        let heading = Text(strings.text(paying ? .pay : .receive))
            .oathFont(.subheadline, weight: .medium).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
        let balance = balanceLabel(paying: paying, asset: asset, holding: holding)
            .oathFont(.footnote, weight: .medium)
        return VStack(alignment: .leading, spacing: compact ? 2 : 6) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        heading
                        Spacer(minLength: 10)
                        balance
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    balance
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 30 : 40, alignment: .leading)
            layout {
                assetSelector(side, asset: asset)
                if paying {
                    payAmount(asset: asset, price: payPrice, quotedFiat: values?.payFiat, compact: compact)
                } else {
                    receiveAmount(values)
                }
            }
        }
        .padding(.horizontal, compact ? 14 : 18)
        .padding(.top, paying ? (compact ? 2 : 6) : 16)
        .padding(.bottom, paying ? 18 : (compact ? 12 : 18))
        .background(surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    @ViewBuilder private func balanceLabel(paying: Bool, asset: OathSwapAsset?, holding: Holding?) -> some View {
        if !balancesHidden {
            let units = asset.flatMap { asset in
                let atomic = paying ? payBalance(for: asset, holding: holding) : holding.flatMap { availableAmount($0, for: asset) }
                return atomic.flatMap { OathSendAmount.units($0, decimals: asset.token.decimals) }
            }
            let loading = units == nil && (waitingForAsset(paying ? .pay : .receive) || (paying ? waitingForPayBalance : waitingForPortfolio))
            let value = units.map { format.number(OathAssetAmountFormat.boundedUnits($0)) } ?? "—"
            let title = strings.text(paying ? .sendMax : .wcTokenBalance)
            let label = HStack(spacing: 5) {
                OathSwapNumberText(text: value, value: units.flatMap(Double.init))
                if paying {
                    Text(verbatim: title).oathFont(.footnote, weight: .semibold)
                        .foregroundStyle(OathOnboardingColors.blue)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(OathOnboardingColors.blue.opacity(0.09), in: Capsule())
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            let spoken = units.map { format.number($0) + " " + (asset?.symbol ?? "") }
                ?? strings.text(loading ? .exploreLoading : .sendBalanceUnknown)
            if paying {
                OathButton(feedback: .selection, action: selectMaximum) {
                    label.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(units == nil || units == "0")
                .accessibilityLabel(title).accessibilityValue(spoken)
                .accessibilityIdentifier("swap.max")
            } else if units != nil {
                label.foregroundStyle(.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title).accessibilityValue(spoken)
                    .accessibilityIdentifier("swap.receiveBalance")
            }
        }
    }

    private func assetSelector(_ side: OathSwapDraft.Side, asset: OathSwapAsset?) -> some View {
        let loading = waitingForAsset(side)
        return OathButton(feedback: .navigate) {
            path.append(side)
        } label: {
            HStack(spacing: 9) {
                if let asset {
                    OathSwapAssetLogo(asset: asset, size: 40)
                        .frame(width: 40, height: 40).clipShape(Circle())
                        .overlay(alignment: .bottomTrailing) {
                            OathNetworkLogo(asset: asset.network.chain.logoAsset, size: 16)
                                .frame(width: 16, height: 16).clipShape(Circle()).padding(1.5).background(surface, in: Circle())
                                .offset(x: 3, y: 2)
                        }
                } else if loading {
                    Circle().fill(Color.secondary.opacity(0.32))
                        .frame(width: 40, height: 40)
                } else {
                    Image(systemName: "plus").font(.body.weight(.semibold))
                        .frame(width: 40, height: 40).background(background, in: Circle())
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(verbatim: asset?.symbol ?? strings.text(loading ? .exploreLoading : .sendChooseAsset))
                            .oathFont(.title3, weight: .semibold, size: asset == nil ? 16 : 20)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        if !loading { Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                    }
                    if let asset {
                        Text(verbatim: asset.network.chain.name)
                            .oathFont(.footnote).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    }
                }
            }
            .frame(minHeight: 50, alignment: .leading).contentShape(Rectangle())
            .layoutPriority(1)
        }
        .buttonStyle(.plain)
        .disabled(networks.isEmpty)
        .accessibilityLabel(strings.text(side == .pay ? .pay : .receive))
        .accessibilityValue(asset.map { strings.format(.sendAssetOnNetwork, $0.symbol, $0.network.chain.name) }
                            ?? strings.text(loading ? .exploreLoading : .sendChooseAsset))
        .accessibilityIdentifier(side == .pay ? "swap.payAsset" : "swap.receiveAsset")
    }

    private var amountAlignment: HorizontalAlignment { typeSize.isAccessibilitySize ? .leading : .trailing }
    private var amountEdge: Alignment { typeSize.isAccessibilitySize ? .leading : .trailing }

    private func payAmount(asset: OathSwapAsset?, price: Decimal?, quotedFiat: Decimal?, compact: Bool) -> some View {
        let token = draft.input.isEmpty ? "0" : draft.input
        let displayed = draft.fiatInput.map {
            format.amount($0, fiat: true, symbol: "", decimals: 2,
                          belowFiatMinimum: $0 == "0" && !token.allSatisfy { $0 == "0" || $0 == "." })
        } ?? format.number(token)
        let converted = money(for: token, price: price, quotedFiat: quotedFiat)
        let equivalent = draft.fiatInput == nil ? converted.text
            : format.number(OathAssetAmountFormat.boundedUnits(token)) + " " + (asset?.symbol ?? "")
        let equivalentValue = draft.fiatInput == nil ? converted.value : Double(token)
        let canSwitch = asset.map { OathSendUnitPreference.allowsFiat(price: price, decimals: $0.token.decimals) } ?? false
        let conversion = HStack(spacing: 4) {
            OathSwapNumberText(text: equivalent, value: equivalentValue)
                .lineLimit(1).minimumScaleFactor(0.7)
            if canSwitch {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
        .oathFont(.footnote, weight: .medium)
        .frame(minHeight: 44, alignment: .top).contentShape(Rectangle())
        .padding(.bottom, -18)
        return VStack(alignment: amountAlignment, spacing: 4) {
            OathSwapNumberText(text: displayed, value: Double(draft.fiatInput ?? token))
                .oathFont(.title, weight: .semibold, size: 32).monospacedDigit()
                .lineLimit(2).minimumScaleFactor(0.48).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .foregroundStyle(payNotice?.marksAmountInvalid == true ? Color.red : (draft.input.isEmpty && draft.fiatInput == nil ? Color.secondary : Color.primary))
                .frame(maxWidth: .infinity, minHeight: compact ? 32 : 40,
                       alignment: Alignment(horizontal: amountAlignment, vertical: .bottom))
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(strings.text(.sendAmount))
                .accessibilityValue(displayed)
                .accessibilityIdentifier("swap.amount")
            if canSwitch {
                OathButton(feedback: .selection) {
                    clearMaximum()
                    draft.switchUnits(price: price, currency: currency, locale: locale)
                } label: { conversion }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(strings.text(.sendSwitchUnit))
                .accessibilityValue(equivalent)
                .accessibilityIdentifier("swap.switchUnit")
            } else {
                conversion.foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: amountEdge)
    }

    private func quoteValues(payPrice: Decimal?, receivePrice: Decimal?) -> OathSwapQuoteValues? {
        guard let item = accountReview, let route = quote.displayRoute(for: item) else { return nil }
        let prepared: String? = fundingResult.flatMap { result in
            guard result.key == fundingKey, result.generation == quote.generation, result.attempt == fundingAttempt else { return nil }
            return result.routePreparation?.terms.legs.last?.expected ?? result.preparation?.plan.quote.estimate.toAmount
        }
        return .init(route: route, receiveAtomic: prepared, payPrice: payPrice, receivePrice: receivePrice,
                     currency: currency, exchangeRate: session.displayExchangeRate)
    }

    private var currencyFormat: OathAssetAmountFormat { .init(locale: locale, selectedCurrencyCode: currency) }

    private func receiveAmount(_ values: OathSwapQuoteValues?) -> some View {
        let isZero = draft.input.isEmpty || draft.input.allSatisfy { $0 == "0" || $0 == "." }
        let units = values?.receiveUnits ?? (isZero ? "0" : nil)
        let value = units.map { format.number(OathAssetAmountFormat.boundedUnits($0)) }
        let fiat = values?.estimatedFiat(locale: locale) { currencyFormat.money($0) }
        let pendingAsset = waitingForAsset(.receive)
        let missing = pendingAsset ? OathStringKey.exploreLoading : quoteDraft.flatMap { quote.phase(for: $0).missingAmountTitle }
        let status = units == nil ? missing.map(strings.text) : nil
        let secondary = fiat ?? (isZero ? currencyFormat.money(0) : "—")
        let tokenAmount = status ?? [units.map(format.number) ?? "—", draft.destination?.symbol].compactMap { $0 }.joined(separator: " ")
        return VStack(alignment: amountAlignment, spacing: 4) {
            if let status {
                Text(verbatim: status)
                    .oathFont(.body, weight: .medium).foregroundStyle(.secondary)
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            } else {
                OathSwapNumberText(text: value ?? "—", value: units.flatMap(Double.init))
                    .oathFont(.title, weight: .semibold, size: 32).monospacedDigit().lineLimit(2).minimumScaleFactor(0.48).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .foregroundStyle(units == nil || units == "0" ? Color.secondary : Color.primary)
                Text(verbatim: secondary)
                    .oathFont(.footnote, weight: .medium).foregroundStyle(.secondary)
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: amountEdge)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(strings.text(.wcEstimatedReceive))
        .accessibilityValue(strings.list([tokenAmount, fiat].compactMap { $0 }))
        .accessibilityIdentifier("swap.estimatedAmount")
    }

    private func price(for asset: OathSwapAsset?, holding: Holding?) -> Decimal? {
        let posix = Locale(identifier: "en_US_POSIX")
        if let text = holding?.price, let price = Decimal(string: text, locale: posix), price > 0 { return price }
        return asset?.unitPrice(currency: currency, exchangeRate: session.displayExchangeRate)
    }

    private func money(for units: String, price: Decimal?, quotedFiat: Decimal?) -> (text: String, value: Double?) {
        guard let value = Decimal(string: units, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return ("—", nil) }
        if value == 0 { return (format.amount("0", fiat: true, symbol: "", decimals: 2), 0) }
        guard let fiat = quotedFiat ?? price.flatMap({ FiatConversion.multiply(value, $0) }) else { return ("—", nil) }
        return (currencyFormat.money(fiat), NSDecimalNumber(decimal: fiat).doubleValue)
    }
}

/// Animate only the numeric label, keeping the keypad and navigation immediate.
/// The Double selects a direction; the original exact/localized text is displayed.
private struct OathSwapNumberText: View {
    let text: String
    let value: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var counting: ContentTransition {
        guard !reduceMotion else { return .identity }
        if let value, value.isFinite { return .numericText(value: value) }
        return .numericText()
    }

    var body: some View {
        Text(verbatim: text)
            .contentTransition(counting)
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: text)
    }
}

struct OathSwapAssetLogo: View {
    let asset: OathSwapAsset
    let size: CGFloat
    var body: some View {
        Group {
            if asset.isNative {
                OathNetworkLogo(asset: asset.network.chain.logoAsset, size: size)
            } else {
                OathTokenLogo(source: asset.token.displayLogo, symbol: asset.symbol, size: size,
                identity: .init(networkID: asset.network.chain.id, reference: asset.walletReference, decimals: asset.token.decimals))
            }
        }
        .accessibilityHidden(true)
    }
}

enum OathSwapNotice: Equatable {
    case message(OathStringKey)
    case account(network: String)
    case route(OathSwapRouteIssue)
    case funding(SolanaSwapFundingShortfall.Reason)
    case networkFee(symbol: String, network: String)
    case feeReserve
    case insufficient

    static func fundingNotice(_ error: any Error, source: OathSwapAsset) -> Self? {
        if let missing = error as? OathRouteFeeShortage { return .networkFee(symbol: missing.network.nativeToken.symbol, network: missing.network.chain.name) }
        if case OathSwapFundingError.bitcoinFeeReserve = error { return .feeReserve }
        if case OathSwapFundingError.measuredCapacity = error { return .feeReserve }
        if error as? OathSwapFundingError == .amountNeedsFeeReserve || (error is EVMSwapFeeShortfall && source.isNative) { return .feeReserve }
        if let funding = error as? SolanaSwapFundingShortfall { return .funding(funding.reason) }
        if error is SendFeeFundingError || error is EVMSwapFeeShortfall || error as? SuiSendError == .insufficientGas {
            return .networkFee(symbol: source.network.nativeToken.symbol, network: source.network.chain.name)
        }
        if error is OathSwapFundingError || error as? BitcoinConnectError == .insufficientFunds || error as? EVMSendError == .insufficientFunds || error as? TronSendError == .insufficientFunds ||
            error as? StellarSendError == .insufficientFunds || error as? SuiSendError == .insufficientFunds { return .insufficient }
        return nil
    }

    static func preparation(_ error: any Error, source: OathSwapAsset) -> Self {
        if let issue = fundingNotice(error, source: source) { return issue }
        if error as? OathSwapRouteIssue == .stellarSenderUnfunded, source.network.chain == .stellar { return .message(.stellarReserveRequired) }
        if error is OathSwapRouteIssue || error is URLError { return .route(.transport(error)) }
        switch error as? OathSwapFailure {
        case .unsupported: return .route(.unsupportedNetwork)
        case .noRoute: return .route(.noRoute)
        case .expired, .changed: return .message(.wcQuoteUpdated)
        default: break
        }
        if error as? SolanaSendError == .simulationFailed { return .message(.solanaSimulationFailed) }
        return .message(OathSendFailure.reason(error, fallback: .sendFeeEstimateFailed).key)
    }

    var refreshesAutomatically: Bool {
        switch self {
        case .route(let issue): issue.retriesAutomatically
        case .message(.wcQuoteUpdated): true
        default: false
        }
    }

    // Once the Max task stops, show the actual reason with a manual retry.
    // A transient notice would stay hidden while waiting for a refresh that won't run.
    var afterMaximumRetries: Self {
        switch self {
        case .message(.wcQuoteUpdated): .message(.swapReceiptQuoteChanged)
        case .route(.priceChanged): .message(.swapMinimumUnavailable)
        case .route(.rateLimited): .message(.swapRateLimited)
        case .route(.timedOut): .message(.wcConnectionRelayTimeoutTitle)
        case .route(.offline): .message(.wcConnectionOfflineTitle)
        case .route(.unavailable): .message(.swapCatalogUnavailable)
        default: self
        }
    }

    /// A temporary preparation failure can be retried independently of the preview.
    /// The signing action still requires successful funding and executable checks.
    var blocksQuoteReview: Bool {
        switch self {
        case .route(.unavailable), .route(.timedOut), .route(.offline), .route(.rateLimited),
             .message(.sendBalanceUnknown), .message(.sendFeeEstimateFailed): false
        default: true
        }
    }

    var marksAmountInvalid: Bool {
        switch self {
        case .insufficient, .feeReserve, .funding(.amount), .message(.sendTooPrecise), .message(.sendAmountInvalid): true
        default: false
        }
    }

    func nativeDeposit(source: OathSwapNetwork?) -> (symbol: String, network: String)? {
        switch self {
        case .networkFee(let symbol, let name): return (symbol, name)
        case .funding(.networkFee): return source.map { ($0.nativeToken.symbol, $0.chain.name) }
        case .message(.stellarReserveRequired), .route(.stellarSenderUnfunded): return ("XLM", OathImportChain.stellar.name)
        default: return nil
        }
    }

    var isRouteSelection: Bool {
        switch self {
        case .route(.noRoute), .route(.unsupportedNetwork), .route(.unsupportedProviderNetwork), .route(.unsupportedBridge), .route(.multipleSteps), .route(.seiAccountUnlinked), .route(.liquidity), .route(.unsupportedRecipient): true
        default: false
        }
    }

    var recoveryKey: OathStringKey? {
        switch self {
        case .feeReserve: .sendMax
        case .account, .route(.noRoute), .route(.unsupportedNetwork), .route(.unsupportedProviderNetwork), .route(.unsupportedBridge), .route(.multipleSteps), .route(.seiAccountUnlinked), .route(.liquidity), .route(.unsupportedRecipient): .sendChooseAsset
        case .route(.priceImpactTooHigh), .route(.tooHigh), .route(.tooLow), .route(.minimumAmountUSD),
             .funding(.additionalCosts), .funding(.minimumBalance): .sendEditAmount
        case .message(.sendBalanceUnknown): .tryAgain
        case .networkFee, .funding(.networkFee), .message(.stellarReserveRequired), .route(.stellarSenderUnfunded): .receive
        case .route(.simulationFailed): .sendEditAmount
        case .route, .message(.wcQuoteUpdated): nil
        case .message(.sendTooPrecise), .message(.sendAmountInvalid), .insufficient, .funding(.amount): nil
        case .message: .tryAgain
        }
    }
    var needsAmountEdit: Bool {
        switch self {
        case .funding, .networkFee, .feeReserve, .insufficient: true
        case .message, .route, .account: false
        }
    }

    func text(in strings: OathLocalizer) -> String {
        switch self {
        case .message(let key): strings.text(key)
        case .account(let network): strings.format(.swapAccountUnavailable, network)
        case .route(let issue):
            switch issue {
            case .noRoute: strings.text(.swapNoRoute)
            case .unsupportedNetwork: strings.text(.wcConnectionUnsupportedNetworksTitle)
            case .unsupportedProviderNetwork(let network, let provider): strings.format(.swapProviderNetworkUnsupported, network, provider)
            case .unsupportedBridge(let provider): strings.format(.swapProviderBridgeUnsupported, provider)
            case .multipleSteps: strings.text(.swapDestinationSignature)
            case .seiAccountUnlinked: strings.text(.swapSeiAccountUnlinked)
            case .stellarSenderUnfunded: strings.text(.stellarReserveRequired)
            case .liquidity: strings.text(.swapLowLiquidity)
            case .priceImpactTooHigh: strings.text(.swapPriceImpactTooHigh)
            case .tooLow: strings.text(.swapAmountTooSmall)
            case .minimumAmountUSD(let minimum):
                if let value = Decimal(string: minimum, locale: Locale(identifier: "en_US_POSIX")) {
                    strings.format(.swapRouteMinimum, OathSwapReview.formattedFee(value, currencyCode: "USD", locale: strings.language.locale, rounding: .up))
                } else {
                    strings.text(.swapAmountTooSmall)
                }
            case .tooHigh: strings.text(.swapAmountTooLarge)
            case .unsupportedRecipient: strings.text(.swapRecipientUnsupported)
            case .priceChanged: strings.text(.swapMinimumUnavailable)
            case .simulationFailed: strings.text(.wcSimulationFailed)
            case .timedOut: strings.text(.wcConnectionRelayTimeoutTitle)
            case .rateLimited: strings.text(.swapRateLimited)
            case .offline: strings.text(.wcConnectionOfflineTitle)
            case .unavailable: strings.text(.swapCatalogUnavailable)
            }
        case .networkFee(let symbol, let network): strings.format(.sendNativeFeeShort, symbol, network)
        case .feeReserve: strings.text(.sendFeeNotIncluded)
        case .insufficient: strings.text(.sendInsufficient)
        case .funding(.networkFee): strings.format(.sendNativeFeeShort, "SOL", OathImportChain.solana.name)
        case .funding(.amount): strings.text(.sendInsufficient)
        case .funding(.additionalCosts): strings.text(.solanaInsufficientFunds)
        case .funding(.minimumBalance): strings.text(.accountSolanaStorageShort)
        }
    }
}

struct OathSwapInlineFeedback: View {
    let notice: OathSwapNotice
    let actionTitle: String?
    let recover: () -> Void
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(notice.text(in: strings), systemImage: "exclamationmark.circle")
                .foregroundStyle(Color.red)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                Button(actionTitle, action: recover).buttonStyle(.borderless).frame(minHeight: 44)
            }
        }
        .font(.footnote).accessibilityElement(children: .contain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct OathSwapLoadError: View {
    let notice: OathSwapNotice
    let retry: () -> Void
    @Environment(\.oathLocalizer) private var strings

    init(notice: OathSwapNotice, retry: @escaping () -> Void) {
        self.notice = notice
        self.retry = retry
    }

    init(title: OathStringKey, retry: @escaping () -> Void) {
        self.init(notice: .message(title), retry: retry)
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(verbatim: notice.text(in: strings)).font(.subheadline).foregroundStyle(.secondary)
            Button(strings.text(notice.needsAmountEdit ? .sendEditAmount : .tryAgain), action: retry)
                .buttonStyle(.borderless).frame(minHeight: 44)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical)
    }
}
