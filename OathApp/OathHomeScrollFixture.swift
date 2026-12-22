#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import OathDatabase
import OathDiagnostics

/// Isolated to the simulator's synthetic Home. Fixture requests never leave this URLSession.
private final class HomeSwapFixtureTransport: URLProtocol, @unchecked Sendable {
    private static let responses: [String: String] = {
        guard let raw = ProcessInfo.processInfo.environment["OATH_SWAP_CATALOG_FIXTURE"] else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:]
    }()
    static let testsReviewNavigation = ProcessInfo.processInfo.arguments.contains("-oath-test-review-motion")
    static var reviewNetwork: UInt64? {
        guard !responses.isEmpty, let value = ProcessInfo.processInfo.environment["OATH_SWAP_REVIEW_FIXTURE"] else { return nil }
        return UInt64(value)
    }
    static let catalog: OathLiFiCatalog = {
        guard !responses.isEmpty else { return .shared }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HomeSwapFixtureTransport.self]
        let session = URLSession(configuration: config)
        if testsReviewNavigation {
            return OathLiFiCatalog(session: session, evm: [1: .ethereum, 56: .bnb], canonical: { address, _ in address.lowercased() })
        }
        return .app(session: session)
    }()
    static let heldPaths = ProcessInfo.processInfo.arguments.contains("-oath-test-swap-loading")
        ? ["chains", "tokens-1", "routes"] : []
    static let gates = Dictionary(uniqueKeysWithValues: heldPaths.map { ($0, AsyncStream<Void>.makeStream()) })
    // A fixture response can be released from the UI while URLSession cancels it.
    private let lifecycle = NSRecursiveLock()
    private var delivery: Task<Void, Never>?
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var key = url.lastPathComponent
        if key == "tokens", let chain = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "chains" })?.value {
            key += "-" + chain
        }
        // Leave executable preparation in flight. No RPC or signable transaction is needed for navigation.
        if Self.testsReviewNavigation && ["quote", "stepTransaction"].contains(key) { return }
        if let gate = Self.gates[key] {
            let path = key
            lifecycle.withLock {
                guard !stopped else { return }
                delivery = Task { @Sendable [weak self] in
                    for await _ in gate.stream {}
                    if !Task.isCancelled { self?.respond(to: url, path: path) }
                }
            }
        } else {
            respond(to: url, path: key)
        }
    }
    private func respond(to url: URL, path: String) {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard !stopped else { return }
        let reply = Self.responses[path]
        let response = HTTPURLResponse(url: url, statusCode: reply == nil ? 404 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard !stopped else { return }
        client?.urlProtocol(self, didLoad: Data((reply ?? "{}").utf8))
        guard !stopped else { return }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        lifecycle.withLock { stopped = true; delivery?.cancel(); delivery = nil }
    }
}

/// Present the actual quote sheet in isolation. The synthetic watch-only wallet cannot authorize checkout.
private struct HomeSwapReviewFixture: View {
    let session: OathWalletSession
    let destinationChain: UInt64
    @State private var quote = OathSwapQuoteModel()
    @State private var review: OathSwapReview?

    var body: some View {
        Color.clear
            .task {
                do {
                    let catalog = HomeSwapFixtureTransport.catalog
                    let networks = try await catalog.networks()
                    guard let origin = networks.first(where: { $0.id == 1 }),
                          let target = networks.first(where: { $0.id == destinationChain }),
                          let source = try await catalog.tokens(on: origin).first(where: \.isNative),
                          let destination = try await catalog.tokens(on: target).first(where: { $0.isNative == (origin.id != target.id) })
                    else { return }
                    let item = OathSwapReview(source: source, destination: destination, atomic: "100000000000000000")
                    await quote.load(item, networks: networks, catalog: catalog, immediate: true)
                    review = item
                } catch is CancellationError {
                } catch {
                    OathDiagnostics.record(error, component: "swap", operation: "review_fixture")
                }
            }
            .sheet(item: $review) { item in
                OathSwapSheet(agreementStage: .constant(.accepted), review: item, quote: quote, format: .init(locale: .init(identifier: "en_US"), currency: "USD"),
                              retry: {}, session: session, currency: "USD", payPrice: nil, preparation: nil, routePreparation: nil,
                              checkoutChanged: { _ in }, canContinue: false, consent: nil, makeWork: { nil }, didPrepare: {}, blockingNotice: nil,
                              recover: { _ in }, didHandoff: {}).oathLanguage(.english)
                    .overlay(alignment: .topLeading) {
                        if ProcessInfo.processInfo.arguments.contains("-oath-test-review-refresh") {
                            Button("Advance quote") {
                                if case .available = quote.phase(for: item) { quote.reset() }
                                else {
                                    let networks = item.isBridge ? [item.source.network, item.destination.network] : [item.source.network]
                                    Task { await quote.load(item, networks: networks, catalog: HomeSwapFixtureTransport.catalog, immediate: true) }
                                }
                            }
                            .accessibilityIdentifier("fixture.swap.advanceQuote")
                        }
                    }
            }
    }
}

/// Drive the production amount editor and review using local quotes and balances.
private struct HomeSwapEditorFixture: View {
    let session: OathWalletSession
    let destinationChain: UInt64
    @State private var ready = false
    @State private var store = OathSwapAgreementStore(namespace: "org.oathwallet.review-fixture." + UUID().uuidString)
    @State private var balances = OathSwapBalanceReads { _, _ in
        .init(asset: "1000000000000000000", native: "1000000000000000000", usesNativeBalance: true)
    }

    var body: some View {
        Group {
            if ready {
                OathSwapScreen(active: true, balancesHidden: false, session: session, agreementStore: store, balanceReads: balances)
                    .environment(\.oathSwapCatalog, HomeSwapFixtureTransport.catalog)
            } else { ProgressView() }
        }
        .oathLanguage(.english)
        .task {
            guard !ready, let wallet = session.portfolio?.wallet.id else { return }
            do {
                let catalog = HomeSwapFixtureTransport.catalog
                let networks = try await catalog.networks()
                guard let origin = networks.first(where: { $0.id == 1 }),
                      let target = networks.first(where: { $0.id == destinationChain }),
                      let source = try await catalog.tokens(on: origin).first(where: \.isNative),
                      let destination = try await catalog.tokens(on: target).first(where: { $0.isNative == (origin.id != target.id) })
                else { return }
                let screen = session.swapScreen
                screen.setWallet(wallet, selection: session.selectedHomeAccount)
                screen.options = await catalog.options(for: networks)
                screen.draft.source = source
                screen.draft.destination = destination
                screen.draft.automaticReceive = false
                ready = true
            } catch is CancellationError {
            } catch { OathDiagnostics.record(error, component: "swap", operation: "review_fixture") }
        }
    }
}

/// Real Home, local SQL observation, deterministic data, no wallet credentials.
struct OathHomeScrollFixture: View {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-oath-home-scroll-fixture")
    @MainActor private(set) static var homeBodyEvaluations = 0
    @MainActor static func recordHomeBody() {
        if enabled { homeBodyEvaluations += 1 }
    }
    // Send observes the installation's indexed history. Give both the session
    // and the composer the same *isolated test* database for navigation tests.
    private static var testsTransfers: Bool {
        ProcessInfo.processInfo.arguments.contains("-oath-transfer-fixture") &&
        UserDefaults.standard.string(forKey: "oath.walletTestScope").flatMap(UUID.init(uuidString:)) != nil
    }
    private static let testsAccounts = ProcessInfo.processInfo.arguments.contains("-oath-hd-account-fixture")
    private static let includesUnpricedRow = ProcessInfo.processInfo.arguments.contains("-oath-unpriced-row-fixture")
    static let verifiesRows = ProcessInfo.processInfo.arguments.contains("-oath-scroll-verify")
    private static var testsSidebarWallets: Bool {
        ProcessInfo.processInfo.arguments.contains("-oath-sidebar-wallets") &&
        UserDefaults.standard.string(forKey: "oath.walletTestScope").flatMap(UUID.init(uuidString:)) != nil
    }
    @State private var session: OathWalletSession?
    @State private var settings = OathAppSettings(browserEnabled: ProcessInfo.processInfo.arguments.contains("-oath-test-browser"))
    @State private var failed = false
    @State private var probe = HomeScrollSampler()
    @State private var foregroundDepartures = 0
    @State private var nextSwapResponse = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let session {
                let home = OathHomeScreen(profile: session.displayedProfile, session: session,
                                          settings: settings, lockCoverHidden: true)
                    .overlay(alignment: .bottomTrailing) { HomeRefreshFixtureStatus(probe: probe) }
                    .overlay(alignment: .topLeading) {
                        Text(probe.report).font(.system(size: 1)).foregroundStyle(.clear)
                            .accessibilityLabel("Scroll sample")
                            .accessibilityValue(probe.report)
                            .accessibilityIdentifier("fixture.scroll.sample")
                            .allowsHitTesting(false)
                    }
                    .environment(settings)
                    .environment(\.oathSwapCatalog, HomeSwapFixtureTransport.catalog)
                    .overlay(alignment: .topTrailing) {
                        if HomeSwapFixtureTransport.heldPaths.indices.contains(nextSwapResponse) {
                            let path = HomeSwapFixtureTransport.heldPaths[nextSwapResponse]
                            Button("Release " + path) {
                                HomeSwapFixtureTransport.gates[path]?.continuation.finish()
                                nextSwapResponse += 1
                            }
                            .accessibilityIdentifier("fixture.swap.release." + path)
                        }
                    }
                if let chain = HomeSwapFixtureTransport.reviewNetwork {
                    if HomeSwapFixtureTransport.testsReviewNavigation {
                        HomeSwapEditorFixture(session: session, destinationChain: chain)
                    } else {
                        HomeSwapReviewFixture(session: session, destinationChain: chain)
                    }
                } else if Self.testsSidebarWallets {
                    OathLocalizedRoot(settings: settings) {
                        home.oathInAppLinks(walletUnlocked: session.isUnlocked)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text(verbatim: String(describing: scenePhase))
                            .font(.system(size: 1)).foregroundStyle(.clear)
                            .accessibilityIdentifier("fixture.scenePhase")
                            .accessibilityValue(String(foregroundDepartures))
                            .allowsHitTesting(false)
                    }
                    .onChange(of: scenePhase) { previous, current in
                        if previous == .active && current != .active { foregroundDepartures += 1 }
                    }
                } else {
                    home.oathLanguage(.english)
                }
            } else if failed { Text("Fixture setup failed") }
            else { ProgressView() }
        }
        .onDisappear { probe.stop() }
        .task {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                do { try await run() }
                catch is CancellationError { }
                catch {
                    OathDiagnostics.record(error, component: "home", operation: "scroll_fixture")
                    failed = true
                }
            }
        }
    }

    private func run() async throws {
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
        let db = if Self.testsTransfers { try await OathDataEnvironment.shared.database() }
            else { try await OathDatabase.open(at: directory.appendingPathComponent("scroll.sqlite")) }
        let tokenCount = Self.testsTransfers ? 0 : (Self.includesUnpricedRow ? 2 : 72)
        let tokens = (0..<tokenCount).map { index in
            AssetRecord(id: "bench-\(index)", networkID: "ethereum",
                        reference: String(format: "0x%040x", index + 1),
                        name: String(format: "Asset %02d", index), symbol: "T\(index)", decimals: 0)
        }
        try await OathDataEnvironment.seed(db)
        try await db.importWalletIfNeeded(.init(id: id.uuidString, name: "Scroll fixture", kind: (Self.testsAccounts || Self.testsTransfers) ? "hd" : "watchOnly",
            vaultReference: "fixture", createdAt: 1, backedUp: true), accounts: [
                .init(id: "fixture", walletID: id.uuidString, networkID: "ethereum",
                      address: Self.testsTransfers ? "0x0000000000000000000000000000000000000001" : "synthetic-scroll-account", derivationPath: (Self.testsAccounts || Self.testsTransfers) ? "m/44'/60'/0'/0/0" : "")])
        if Self.testsTransfers, let wallet = try await db.wallet(id.uuidString) {
            try await db.importWalletIfNeeded(wallet, accounts: [
                .init(id: "transfer-btc", walletID: id.uuidString, networkID: "bitcoin",
                      address: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", derivationPath: "m/44'/0'/0'/0/0")])
        }
        if HomeSwapFixtureTransport.testsReviewNavigation, let wallet = try await db.wallet(id.uuidString) {
            let address = "0x0000000000000000000000000000000000000001"
            try await db.importWalletIfNeeded(wallet, accounts: [OathImportChain.ethereum, .bnb].map { chain in
                .init(id: "review-" + chain.id, walletID: wallet.id, networkID: chain.id, address: address, derivationPath: "")
            })
            try await db.saveBalances([.init(accountID: "review-ethereum", assetID: "ethereum:native", networkID: "ethereum",
                                             amountAtomic: "1000000000000000000", observedAt: 1, source: "fixture")])
        }
        if Self.testsAccounts, let wallet = try await db.wallet(id.uuidString) {
            try await db.importWalletIfNeeded(wallet, accounts: [
                .init(id: "fixture-evm-1", walletID: id.uuidString, networkID: "ethereum",
                    address: "0x0000000000000000000000000000000000000001", derivationPath: "m/44'/60'/0'/0/1", accountIndex: 1),
                .init(id: "fixture-solana-0", walletID: id.uuidString, networkID: "solana",
                    address: "11111111111111111111111111111111", derivationPath: "m/44'/501'/0'/0'", accountIndex: 0)
            ])
        }
        if Self.testsSidebarWallets {
            let preferences = try await OathDataEnvironment.shared.database()
            try await preferences.saveExchangeRates(.init(rates: ["USD": "1", "EUR": "0.9"],
                observedAt: 1, fetchedAt: 1, source: "fixture"))
            let extraKinds = ["hd", "imported", "privateKey", "privateKey"]
            let extraCount = UserDefaults.standard.string(forKey: "oath.sidebarExtraWallets").flatMap(Int.init) ?? extraKinds.count
            for (index, kind) in extraKinds.prefix(max(0, extraCount)).enumerated() {
                let fixtureID = String(format: "00000000-0000-4000-8000-%012d", index + 1)
                try await db.importWalletIfNeeded(.init(id: fixtureID, name: "Fixture wallet \(index + 1)", kind: kind,
                    vaultReference: "fixture-\(index)", createdAt: Double(index + 2), backedUp: true), accounts: [])
            }
            var deleted = WalletRecord(id: UUID().uuidString, name: "Deleted fixture wallet", kind: "watchOnly",
                                       vaultReference: "fixture-trash", createdAt: 1)
            deleted.deletedAt = Date.now.timeIntervalSince1970
            try await db.importWalletIfNeeded(deleted, accounts: [])
        }
        var filter = PortfolioFilter()
        filter.hidesUnverifiedTokens = false
        filter.sort = .nameAscending
        try await db.savePortfolioFilter(filter, walletID: id.uuidString)
        try await db.seed(networks: [], assets: tokens)
        let startsEmpty = ProcessInfo.processInfo.arguments.contains("-oath-empty-home-fixture")
        if !startsEmpty {
            try await commit(tokens, generation: 1, db: db)
        }
        let probe = probe
        session = try await OathWalletSession.scrollFixtureSession(database: db, walletID: id, refresh: {
            probe.refreshState = "running"
            var outcome = "interrupted"
            defer { probe.refreshState = outcome }
            // The empty wallet gets its first holdings in one update. The
            // populated fixture keeps publishing balances during the next swipe.
            let lastGeneration = startsEmpty ? 2 : 121
            for generation in 2...lastGeneration {
                try Task.checkCancellation()
                try await commit(tokens, generation: generation, db: db)
                try await Task.sleep(for: .milliseconds(100))
            }
            outcome = "completed"
        })
        if let session { probe.start(session) }
        guard ProcessInfo.processInfo.arguments.contains("-oath-scroll-updating") else { return }
        let changing = tokens.enumerated().compactMap { $0.offset.isMultiple(of: 4) ? $0.element : nil }
        var generation = 2
        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(100))
            try await commit(changing, generation: generation, db: db)
            generation += 1
        }
    }

    private func commit(_ tokens: [AssetRecord], generation: Int, db: OathDatabase) async throws {
        try await db.saveBalances(tokens.map { .init(accountID: "fixture", assetID: $0.id,
            networkID: "ethereum", amountAtomic: String(generation), observedAt: Double(generation), source: "fixture") })
        let quotedTokens = Self.includesUnpricedRow ? tokens.filter { $0.id != "bench-1" } : tokens
        try await db.savePrices(quotedTokens.map { .init(assetID: $0.id, currency: "USD",
            value: generation.isMultiple(of: 2) ? "2" : "1", observedAt: Double(generation), source: "fixture") })
    }
}
/// A display-link gap measures delayed app callbacks, independently of XCTest's signpost duration.
@MainActor @Observable private final class HomeScrollSampler: NSObject {
    var report = ""
    var refreshState = "idle"
    var homeBodyChanges = ""
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private weak var session: OathWalletSession?
    @ObservationIgnored private weak var scroll: UIScrollView?
    private var previousTarget: Double?
    private var elapsed = 0.0
    private var delayed = 0.0
    private var previousTotal: AttributedString?
    static weak var current: HomeScrollSampler?
    private var dragRows = 0
    private var coastRows = 0
    private var dragChanges = 0
    private var coastChanges = 0
    private var initialHomeBodyCount = 0

    func start(_ session: OathWalletSession) {
        Self.current = self
        self.session = session
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func tick(_ link: CADisplayLink) {
        if scroll == nil {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            for window in windows {
                if let found = homeScroll(in: window) { scroll = found; break }
            }
        }
        guard let scroll else { return }
        let total = session?.homePortfolio.total
        defer { previousTotal = total }
        if scroll.isDragging || scroll.isDecelerating {
            if previousTarget == nil { initialHomeBodyCount = OathHomeScrollFixture.homeBodyEvaluations }
            if let previousTarget {
                let interval = link.targetTimestamp - link.timestamp
                elapsed += link.targetTimestamp - previousTarget
                let gap = link.timestamp - previousTarget
                if gap > interval * 0.5 { delayed += gap }
                if total != previousTotal {
                    if scroll.isDecelerating { coastChanges += 1 } else { dragChanges += 1 }
                }
            }
            previousTarget = link.targetTimestamp
        } else if previousTarget != nil {
            homeBodyChanges = String(OathHomeScrollFixture.homeBodyEvaluations - initialHomeBodyCount)
            report = String(format: "%.3f %.3f %d %d", elapsed, elapsed > 0 ? 1000 * delayed / elapsed : 0,
                            dragChanges, coastChanges)
            if OathHomeScrollFixture.verifiesRows { report += " \(dragRows) \(coastRows)" }
            dragRows = 0; coastRows = 0
            previousTarget = nil
            elapsed = 0; delayed = 0; dragChanges = 0; coastChanges = 0
        }
    }

    func rowChanged(in frame: CGRect) {
        guard let scroll, scroll.convert(scroll.bounds, to: scroll.window).intersects(frame) else { return }
        if scroll.isDecelerating { coastRows += 1 }
        else if scroll.isDragging { dragRows += 1 }
    }

    private func homeScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.accessibilityIdentifier == "home.scroll" { return scroll }
        // Lazy compactMap + Collection.first evaluates matching transforms
        // again while resolving indices. Recursive use multiplies traversal
        // work with hierarchy depth and contaminates the performance fixture.
        for child in view.subviews {
            if let found = homeScroll(in: child) { return found }
        }
        return nil
    }
}

/// Observe the witness separately so it cannot invalidate the measured Home.
private struct HomeRefreshFixtureStatus: View {
    let probe: HomeScrollSampler
    var body: some View {
        VStack {
            Text(probe.refreshState).accessibilityIdentifier("fixture.refresh.state")
            Text(probe.homeBodyChanges).accessibilityIdentifier("fixture.home.bodyChanges")
        }
        .font(.system(size: 1)).foregroundStyle(.clear).allowsHitTesting(false)
    }
}
/// Only the correctness run probes rendered rows. Initial realization is excluded.
struct OathScrollRowWitness: View {
    let display: String
    var body: some View {
        GeometryReader { geometry in
            Color.clear.onChange(of: display) {
                HomeScrollSampler.current?.rowChanged(in: geometry.frame(in: .global))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
