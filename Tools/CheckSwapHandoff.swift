import Foundation

// Host dependencies for the extracted app methods. Gates give the test full control of
// authentication and remote latency without real credentials, devices or transactions.
@MainActor final class Gate {
    var reached = false
    private var open = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        reached = true
        if !open { await withCheckedContinuation { waiter = $0 } }
    }
    func release() { open = true; waiter?.resume(); waiter = nil }
    func untilReached() async { while !reached { await Task.yield() } }
}
enum Failure: Error { case changed, expired, failed, denied, fee }
typealias OathSwapFailure = Failure
enum OathWalletError: Error { case locked }
enum OathSwapRouteIssue: Error { case unavailable }
struct Account: Sendable { let walletID: String; let id = "payer" }
struct Order: Sendable {
    let id = UUID()
    let sender: Account
    var sourceNetwork: String { "fixture" }
    @MainActor func isCurrent(in session: Session) -> Bool { session.current }
}
enum OathSwapSigner { typealias Plan = Int }
struct Plan: Sendable {
    enum Stage { case swap }
    let stage = Stage.swap, id = "action", plan = 7, created = Date.now
}
struct OathSwapPreparation: Sendable {
    let checkout: Order
    let plan = Plan()
    func matches(_ other: Order, maximumAge: Duration) -> Bool { true }
}
typealias OathSwapRouteTerms = Terms
struct Terms: Codable, Sendable {
    let walletID: String
    var legs: [Leg] { [Leg()] }
    struct Leg { let senderID = "payer" }
    func check(now: Date) throws {}
}
struct Route: Sendable {
    let terms: Terms, order: Order
    let first = Plan()
    var encodedTerms: Data { try! JSONEncoder().encode(terms) }
}
enum OathSwapRouteSeal {
    static func create(_ data: Data, key: Int) -> Data { data }
}
enum Selection: Sendable {
    case direct(OathSwapPreparation), route(Route)
    var first: Plan { switch self { case .direct(let d): d.plan; case .route(let r): r.first } }
    var order: Order { switch self { case .direct(let d): d.checkout; case .route(let r): r.order } }
}
struct OathSwapRouteTicket: Sendable {
    static var current: Self? { nil }
    let record = "", account = "payer", leg = 0, id = "action", plan = 7
}
typealias OathVaultContents = Int
actor Vault {
    @TaskLocal static var directSwapID: UUID?
    var pendingSwapConsents: [UUID: OathSwapConsent] = [:]
    var directSwapGrants: [UUID: (draft: OathSwapPreparation, expiry: ContinuousClock.Instant?)] = [:]
    struct Profile { let id: UUID }
    let profile: Profile?
    let contents: Int? = 1
    let auth: Gate
    struct Envelope { var passcodeEnabled = true }
    var envelope: Envelope? = Envelope(), encryptionKey: Int? = 1, walletMutation: UUID?
    var resetting = false, authenticationGeneration = UUID(), deny = false
    var demands = 0
    init(wallet: UUID, gate: Gate) { profile = Profile(id: wallet); auth = gate }
    func checkAuthentication(_ generation: UUID) throws {
        if generation != authenticationGeneration { throw CancellationError() }
    }
    func disablePasscode() { envelope?.passcodeEnabled = false }
    func openWithPasscode(_ digits: [UInt8], now: Date) throws -> Int {
        demands += 1
        if deny { throw Failure.denied }
        return 1
    }
    func openWithBiometrics(reason: String) async throws -> Int {
        demands += 1
        await auth.wait()
        if deny { throw Failure.denied }
        return 1
    }
    func lockForTest() { authenticationGeneration = UUID(); pendingSwapConsents.removeAll(); directSwapGrants.removeAll() }
    func setDenied() { deny = true }
    func verifiedSwapRoute(_ value: String) throws -> Terms { throw Failure.changed }
    func swapRouteKey(walletID: String) throws -> Int { 1 }
    func database() async throws -> Vault { self }
    func nativeSwapRoute(id: String, walletID: String) throws -> Int? { nil }
    func consume(_ wallet: String, account: String = "payer", send: String = "action", plan: Int = 7) throws {
        guard try swapSigningContents(walletID: wallet, accountID: account, sendID: send, matches: { $0 == plan }) != nil else { throw Failure.changed }
    }
}
@MainActor final class Session {
    let sendSessionGeneration = UUID()
    var foregroundVisit = UUID(), current = true
    let vault: Vault, auth = Gate(), network = Gate(), wallet = UUID()
    var statuses: [OathSwapReceiptStatus] = []
    var signed = 0, saved = 0, dismissed = false, failPreflight = false, feeShortage = false
    var swapActivity: Session { self }
    init() { vault = Vault(wallet: wallet, gate: auth) }
    func checkUncertain(_ id: String, session: Session) {}
}
enum OathSwapDirectExecution {
    enum Recovery: Error { case checkJournal }
    @MainActor static func submit(_ draft: OathSwapPreparation, receipt: Int, session: Session, digits: [UInt8]?, reason: String,
                                  didJournal: @MainActor @Sendable () async -> Void, authorize: @MainActor @Sendable () async throws -> Void) async throws {
        precondition(digits == nil && session.dismissed && session.statuses == [.preparing])
        await session.network.wait()
        try await authorize()
        if session.failPreflight { throw Failure.changed }
        if session.feeShortage { throw Failure.fee }
        try await session.vault.consume(draft.checkout.sender.walletID)
        do { try await session.vault.consume(draft.checkout.sender.walletID); preconditionFailure("replayed grant") }
        catch Failure.changed {}
        session.signed += 1
        await didJournal()
    }
}
enum OathSwapRouteExecution {
    @MainActor static func saveAuthorized(_ draft: Route, seal: Data, session: Session, receipt: Int,
                                          checkAuthorization: @MainActor () async throws -> Void) async throws {
        precondition(session.dismissed && session.statuses == [.preparing])
        await session.network.wait()
        try await checkAuthorization()
        if session.failPreflight { throw Failure.changed }
        if session.feeShortage { throw Failure.fee }
        session.saved += 1
    }
}
@MainActor final class UIApplication {
    static let shared = UIApplication()
    enum State { case active, inactive, background }
    var applicationState = State.active
}
enum Word { case sendSubmitFailed, wcQuoteUpdated }
struct Asset { let network = 0 }
enum OathSwapNotice: Equatable {
    case message(Word), feeShortage
    func nativeDeposit(source: Int) -> Int? { self == .feeShortage ? source : nil }
    static func fundingNotice(_ e: Error, source: Asset) -> Self? { (e as? Failure) == .fee ? .feeShortage : nil }
    static func preparation(_ e: Error, source: Asset) -> Self { .message(.wcQuoteUpdated) }
}
enum OathSendFailure { static func reason(_ e: Error, fallback: Word) -> (key: Word, value: Int) { (fallback, 0) } }
enum OathDiagnostics {
    @TaskLocal static var operationID: UUID?
    static func withChain<T>(_ chain: String, isolation: isolated (any Actor)? = #isolation,
                             operation: () async throws -> T) async rethrows -> T { try await operation() }
    static func record(_ e: Error, component: String, operation: String, context: [String: String] = [:]) {}
}
enum OathSwapReceiptStatus { case readyForReview, preparing, submitting, unavailable, cancelled, feeRequired, quoteChanged, notSubmitted }
@MainActor struct Submission {
    let selection: Selection, session: Session, sessionGeneration: UUID, foregroundVisit: UUID
    var consentExpiry: ContinuousClock.Instant? = nil
    struct Review { let source = Asset() }
    let details = 0, review = Review(), id = "action"
    var routeID: String? { if case .route = selection { "route" } else { nil } }
    func publish(_ status: OathSwapReceiptStatus, started: TimeInterval, notice: OathSwapNotice? = nil) { session.statuses.append(status) }
}
typealias OathSwapReview = Int
extension Int { typealias ID = Int }
typealias OathSwapCheckout = Order
struct OathSwapFundingIdentity: Equatable { let id: Int }
enum OathSwapFunding { typealias Maximum = Int }
typealias OathWalletAddress = Int
struct OathSwapActivityItem {
    let id = "transfer"
    let walletID: String
    let status: OathSwapReceiptStatus
    var needsAttention: Bool { status == .unavailable }
}
extension OathSwapReceiptStatus {
    var isTerminal: Bool { self == .notSubmitted }
}
@MainActor final class Activity {
    struct Recovery { let review: Int, notice: OathSwapNotice?, feeAddress: Int? }
    struct Notices {
        var unread: Set<String> = []
        mutating func submitted(_ item: OathSwapActivityItem) { if item.status.isTerminal { unread.insert(item.id) } }
    }
    let walletID = "wallet"
    var local: [String: OathSwapActivityItem] = [:], recovery: [String: Recovery] = [:]
    var items: [OathSwapActivityItem] = [], notices = Notices(), unread: Set<String> = [], announcements: [Bool] = []
    func trimRecovery() {}
    func enqueue(_ id: String, restart: Bool = false) { announcements.append(restart) }
    func checkTransitions() {
        func update(_ status: OathSwapReceiptStatus, wallet: String = "wallet") {
            handoff(.init(walletID: wallet, status: status), review: 0, notice: nil)
        }
        update(.preparing, wallet: "other")
        precondition(items.isEmpty)
        update(.preparing)
        update(.submitting)
        precondition(items.count == 1 && announcements == [false])
        update(.unavailable)
        update(.notSubmitted)
        precondition(announcements == [false, true, true] && unread.contains("transfer"))
        // A journal observation supersedes all in-memory updates for the same ID.
        local.removeAll()
        update(.preparing)
        precondition(items.first?.status == .notSubmitted && announcements.count == 3)
    }
}
typealias OathReviewedSwap = Selection
struct OathSwapConsent: Sendable {
    let order: Order, expiry: ContinuousClock.Instant, reject: Bool
    func validate(_ selection: Selection) throws {
        if reject || selection.order.sender.walletID != order.sender.walletID { throw Failure.changed }
        if expiry <= .now { throw Failure.expired }
    }
}
@MainActor struct Quoted {
    struct Work { let order: Order, result: Task<Selection, Error> }
    let work: Work, consent: OathSwapConsent?, session: Session, generation, visit: UUID
    let review = Submission.Review()
    func publish(_ status: OathSwapReceiptStatus, started: TimeInterval, notice: OathSwapNotice? = nil) { session.statuses.append(status) }
    func ready(_ selection: Selection, started: TimeInterval, changed: Bool) {
        session.statuses.append(changed ? .quoteChanged : .readyForReview)
    }
    func finish(_ selection: Selection, grant: UUID, reason: String, started: TimeInterval) async throws {
        try await session.vault.withValidatedSwap(grant, selection: selection) { seal in
            if case .direct(let draft) = selection {
                try await session.vault.consume(draft.checkout.sender.walletID)
                await MainActor.run { session.signed += 1 }
            } else {
                precondition(seal != nil)
                await MainActor.run { session.saved += 1 }
            }
        }
        do {
            try await session.vault.withValidatedSwap(grant, selection: selection) { _ in preconditionFailure("replayed consent") }
            preconditionFailure("replayed consent")
        } catch Failure.changed {}
    }
}
@main enum Check {
    enum Scenario: CaseIterable { case authorized, passcode, unsecured, denied, wrongPasscode, dismissedDuringAuth, changedWallet, interrupted, preflightFailure, feeShortage }
    @MainActor static func checkSharedPreparation() async throws {
        let coordinator = OathSwapPreparationCoordinator(), gate = Gate()
        let order = Order(sender: .init(walletID: "fixture"))
        let old = OathSwapWork.Key(funding: .init(id: 1), attempt: 0, generation: UUID(), maximum: UUID())
        let new = OathSwapWork.Key(funding: .init(id: 2), attempt: 0, generation: UUID(), maximum: UUID())
        let initial = coordinator.maximum(for: old.maximum!) {
            await gate.wait()
            try Task.checkCancellation()
            return 100
        }
        let claimed = coordinator.work(key: old, order: order, refresh: false) {
            _ = try await initial.value
            return .direct(.init(checkout: order))
        }
        let same = coordinator.work(key: old, order: order, refresh: false) { preconditionFailure("Duplicated preparation") }
        precondition(same === claimed)
        claimed.claimed = true
        await gate.untilReached()
        let speculative = coordinator.work(key: new, order: order, refresh: false) { .direct(.init(checkout: order)) }
        _ = coordinator.maximum(for: new.maximum!) { 200 }
        coordinator.discardSpeculation(keeping: nil, maximum: nil)
        precondition(speculative.result.isCancelled && !initial.isCancelled && !claimed.result.isCancelled)
        gate.release()
        _ = try await claimed.result.value
    }
    @MainActor static func checkDeadlineAtSigning() async throws {
        let session = Session()
        await session.vault.disablePasscode()
        let order = Order(sender: .init(walletID: session.wallet.uuidString))
        let terms = OathSwapConsent(order: order, expiry: .now.advanced(by: .milliseconds(250)), reject: false)
        let selection = Selection.direct(.init(checkout: order))
        try await session.vault.withSwapConsent(terms, digits: nil, reason: "fixture") { grant in
            try await session.vault.withValidatedSwap(grant, selection: selection) { _ in
                try await Task.sleep(until: terms.expiry.advanced(by: .milliseconds(2)), clock: .continuous)
                do { try await session.vault.consume(order.sender.walletID); preconditionFailure("Expired at signing") }
                catch Failure.expired {}
            }
        }
    }
    /// All six adapters feed the same checkout. Hold their unsigned preparation
    /// open together and assert authentication/dismissal while it is suspended.
    @MainActor static func checkQuotedHandoff() async throws {
        var inflight: [Task<Void, Error>] = []
        var authTimes: [Double] = [], closeTimes: [Double] = []
        func ms(_ start: ContinuousClock.Instant) -> Double {
            let v = start.duration(to: .now).components
            return Double(v.seconds) * 1000 + Double(v.attoseconds) / 1e15
        }
        for family in ["EVM", "UTXO", "SVM", "TVM", "STL", "MVM"] {
            for (index, mode) in ["direct", "route", "prepareOnly", "changed", "denied", "locked", "unsecured", "expired"].enumerated() {
                let session = Session(), remote = Gate()
                let order = Order(sender: .init(walletID: session.wallet.uuidString))
                let selection: Selection = mode == "route" ? .route(.init(terms: .init(walletID: order.sender.walletID), order: order)) : .direct(.init(checkout: order))
                let work = Task<Selection, Error> { await remote.wait(); return selection }
                let terms: OathSwapConsent? = mode == "prepareOnly" ? nil :
                    .init(order: order, expiry: .now.advanced(by: .seconds(mode == "expired" ? -1 : 60)), reject: mode == "changed")
                let submit = Quoted(work: .init(order: order, result: work), consent: terms, session: session,
                                    generation: session.sendSessionGeneration, visit: session.foregroundVisit)
                if mode == "denied" { await session.vault.setDenied() }
                if mode == "unsecured" { await session.vault.disablePasscode() }
                await remote.untilReached()
                let tap = ContinuousClock.now
                let task = Task { try await submit.start(digits: nil, reason: family) { session.dismissed = true } }
                if mode != "prepareOnly", mode != "unsecured" {
                    await session.auth.untilReached()
                    authTimes.append(ms(tap))
                    precondition(!session.dismissed)
                }
                let authorized = ContinuousClock.now
                session.auth.release()
                if mode == "denied" {
                    if case .success = await task.result { preconditionFailure("denied consent accepted") }
                    precondition(session.statuses.isEmpty && !session.dismissed)
                    remote.release()
                    continue
                }
                while !session.dismissed { await Task.yield() }
                closeTimes.append(ms(authorized))
                precondition(session.statuses == [.preparing] && session.signed + session.saved == 0)
                if mode == "locked" { await session.vault.lockForTest() }
                inflight.append(Task {
                    if index < 2 { try await Task.sleep(for: .seconds(10)) }
                    remote.release()
                    try await task.value
                    let prompts = await session.vault.demands
                    precondition(prompts == (mode == "prepareOnly" || mode == "unsecured" ? 0 : 1))
                    if ["changed", "locked", "expired"].contains(mode) {
                        precondition(session.statuses.last == .quoteChanged && session.signed + session.saved == 0)
                    }
                    else if mode == "prepareOnly" { precondition(session.statuses.last == .readyForReview && session.signed + session.saved == 0) }
                    else { precondition(session.signed + session.saved == 1) }
                })
            }
        }
        for task in inflight { try await task.value }
        func p95(_ times: [Double]) -> Double { times.sorted()[Int(ceil(Double(times.count) * 0.95)) - 1] }
        precondition(p95(authTimes) < 100 && p95(closeTimes) < 100)
        print(String(format: "Host checkout with 10-second preflight: tap to authentication p95 %.3f ms; authentication to handoff p95 %.3f ms.", p95(authTimes), p95(closeTimes)))
    }
    @MainActor static func main() async throws {
        try await checkSharedPreparation()
        try await checkDeadlineAtSigning()
        try await checkQuotedHandoff()
        Activity().checkTransitions()
        for route in [false, true] {
            for scenario in Scenario.allCases {
                let session = Session()
                let order = Order(sender: Account(walletID: session.wallet.uuidString))
                let selected: Selection = route ? .route(Route(terms: .init(walletID: order.sender.walletID), order: order)) : .direct(.init(checkout: order))
                let submission = Submission(selection: selected, session: session, sessionGeneration: session.sendSessionGeneration,
                                            foregroundVisit: session.foregroundVisit)
                if scenario == .denied || scenario == .wrongPasscode { await session.vault.setDenied() }
                if scenario == .unsecured { await session.vault.disablePasscode() }
                let usesPin = scenario == .passcode || scenario == .wrongPasscode
                let task = Task {
                    try await submission.start(digits: usesPin ? [0] : nil, reason: "fixture") {
                        if scenario == .dismissedDuringAuth { throw CancellationError() }
                        session.dismissed = true
                    }
                }
                if scenario != .unsecured, !usesPin {
                    await session.auth.untilReached()
                    precondition(!session.dismissed && !session.network.reached && session.statuses.isEmpty)
                    session.auth.release()
                }
                if [.denied, .wrongPasscode, .dismissedDuringAuth].contains(scenario) {
                    if case .success = await task.result { preconditionFailure("unapproved submission") }
                    precondition(!session.network.reached && session.statuses.isEmpty && !session.dismissed)
                    continue
                }
                await session.network.untilReached()
                precondition(session.dismissed && session.statuses == [.preparing] && session.signed + session.saved == 0)
                if scenario == .changedWallet { session.current = false }
                if scenario == .interrupted { session.foregroundVisit = UUID() }
                if scenario == .preflightFailure { session.failPreflight = true }
                if scenario == .feeShortage { session.feeShortage = true }
                session.network.release()
                try await task.value
                let demands = await session.vault.demands
                precondition(demands == (scenario == .unsecured ? 0 : 1))
                switch scenario {
                case .changedWallet, .interrupted: precondition(session.statuses.last == .cancelled && session.signed + session.saved == 0)
                case .feeShortage: precondition(session.statuses.last == .feeRequired && session.signed + session.saved == 0)
                case .preflightFailure: precondition(session.statuses.last == .quoteChanged && session.signed + session.saved == 0)
                default: precondition(session.signed + session.saved == 1)
                }
            }
        }
        for mismatch in ["wallet", "account", "id", "plan"] {
            let session = Session()
            session.auth.release()
            let wallet = session.wallet.uuidString
            let draft = OathSwapPreparation(checkout: Order(sender: Account(walletID: wallet)))
            try await session.vault.withDirectSwapAuthorization(draft, digits: nil, reason: "fixture") {
                do {
                    try await session.vault.consume(mismatch == "wallet" ? "wrong" : wallet, account: mismatch == "account" ? "wrong" : "payer",
                                                    send: mismatch == "id" ? "wrong" : "action", plan: mismatch == "plan" ? 8 : 7)
                    preconditionFailure("accepted changed terms")
                } catch Failure.changed {}
            }
        }
        print("Passed authenticated handoff with a suspended provider for direct and routed transfers, denied/cancelled auth, no-prompt handoff, lock/account changes, preflight failure, exact signing scope and replay rejection.")
    }
}
