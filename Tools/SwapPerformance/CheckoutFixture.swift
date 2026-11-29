import Foundation
import OathDiagnostics
import SQLite3

// Deterministic dependencies. The build script adds the selected revision's editor, confirmation,
// and each adapter's actual journal-to-send statements as extensions in this host executable.
enum Family: String, CaseIterable { case evm, solana, bitcoin, stellar, sui, tron }
struct Network: Sendable {
  let id: UInt64
  var diamondAddress: String? { nil }
}
struct Asset: Sendable {
  let symbol = "USD"
  let walletReference: String
  let network: Network
  typealias WalletKey = String
  var id: String { String(network.id) + "/" + walletReference }
  var walletKey: WalletKey { id }
}
struct NativeSwapReceiptDetails: Sendable {}
typealias OathWalletSession = Session
struct Account: Equatable, Sendable { var id = "fixture", walletID = "fixture" }
typealias HomeAccountSelection = Int
struct Item: Sendable {
  var amount = "100"
  var destination = Network(id: 56)
  var reference = "native"
}
enum OathSwapFailure: Error { case changed, noRoute, failed, expired }
enum OathWalletError: Error { case wrongPasscode, throttled }
enum OathBiometricCredentialError: Error { case cancelled }
enum Word {
  case wcQuoteUpdated, sendBalanceUnknown, wcSwapProgressUnavailable, unlockWait, unlockIncorrect,
    sendRefreshNeeded
}
struct Words { func text(_ value: String) -> String { value } }
enum OathSwapNotice: Equatable {
  case message(Word)
  case insufficient
  static func fundingNotice(_ e: Error, source: Asset) -> Self? { nil }
  static func preparation(_ e: Error, source: Asset) -> Self { .message(.wcQuoteUpdated) }
}
enum EVMSendAmount { static func less(_ a: String, _ b: String) -> Bool { Int(a)! < Int(b)! } }
struct OathSwapCheckout: Sendable {
  let id: UUID, sender: Account, recipient: Account, source: Asset, destination: Asset,
    sourceNetwork: String, atomic: String
  var minimum: String
  let vault: Vault
  let selection: HomeAccountSelection? = nil
  var intent: Self { self }
  @MainActor init?(
    review: Item, minimum: String, sender: Account, recipient: Account, session: Session
  ) {
    id = UUID()
    self.sender = sender
    self.recipient = recipient
    source = .init(walletReference: review.reference, network: .init(id: 1))
    destination = .init(walletReference: "output", network: review.destination)
    vault = session.vault
    sourceNetwork = vault.family.rawValue
    self.minimum = minimum
    atomic = review.amount
  }
  @MainActor func isCurrent(in session: Session) -> Bool { session.current }
  func requestID(_ stage: OathSwapSigner.Stage) -> String { id.uuidString }
}
struct OathLiFiQuote: Sendable {
  struct Estimate: Sendable { let toAmount = "90", toAmountMin = "89" }
  let estimate = Estimate(), tool = "fixture"
  let plan = 1
}
struct OathSwapBudget: Sendable { let asset: String }
struct JournalRow: Sendable { let hash = "fixture", signature = "fixture", signed = 1 }
enum Outcome { case accepted }
struct ReceiptResponse { init(txid: String, accepted: Bool) {} }
@MainActor final class Vault {
  let family: Family
  let path: String
  var sqlite: OpaquePointer?
  var counts: [String: Int] = [:]
  var onFinalBalance: (() -> Void)?
  var saved: ContinuousClock.Instant?, responded: ContinuousClock.Instant?, failCommit = false,
    failFunding = false
  init(_ family: Family) {
    self.family = family
    path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    precondition(sqlite3_open(path, &sqlite) == SQLITE_OK)
    precondition(
      sqlite3_exec(
        sqlite,
        "PRAGMA synchronous=FULL; CREATE TABLE journal(id INTEGER PRIMARY KEY CHECK(id=1), state TEXT)",
        nil, nil, nil) == SQLITE_OK)
  }
  func close() throws {
    sqlite3_close(sqlite)
    try FileManager.default.removeItem(atPath: path)
  }
  func database() async throws -> Vault { self }
  func hit(_ label: String) { counts[label, default: 0] += 1 }
  func finalBalance() async throws {
    hit("finalBalance")
    onFinalBalance?()
    onFinalBalance = nil
    try await Task.sleep(for: .milliseconds(45))
    if failFunding { throw OathSwapFailure.changed }
  }
  func finalNetworkPreflight() async throws {
    hit("finalNetworkPreflight")
    try await Task.sleep(for: .milliseconds(30))
  }
  func quote(_ order: OathSwapCheckout) async throws -> OathLiFiQuote {
    hit("executable")
    try await Task.sleep(for: .milliseconds(40))
    return .init()
  }
  func hasSaved() -> Bool {
    var stmt: OpaquePointer?
    precondition(
      sqlite3_prepare_v2(sqlite, "SELECT state FROM journal WHERE id=1", -1, &stmt, nil)
        == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW
  }
  func reopen() -> Bool {
    var db: OpaquePointer?
    var stmt: OpaquePointer?
    precondition(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(db) }
    precondition(
      sqlite3_prepare_v2(db, "SELECT state FROM journal WHERE id=1", -1, &stmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW
  }
  func nativeSwapOrders(walletID: String, id: String) async throws -> [JournalRow] {
    hasSaved() ? [.init()] : []
  }
  func hasNativeSwapSignature(id: String) async throws -> Bool { hasSaved() }
  func discardUnsignedSwap(id: String) async throws -> Bool { !hasSaved() }
  func trackNativeSwap(
    id: String, walletID: String, accountID: String, network: String, source: UInt64,
    destination: UInt64, tool: String, stage: String, pay: String, receive: String,
    payReference: String, receiveReference: String, recipientAccountID: String, receiptDetails: NativeSwapReceiptDetails? = nil
  ) async throws {}
  func save() throws -> JournalRow {
    if failCommit { throw OathSwapFailure.failed }
    precondition(
      sqlite3_exec(sqlite, "INSERT INTO journal VALUES (1,'signed')", nil, nil, nil) == SQLITE_OK)
    hit("save")
    saved = .now
    return JournalRow()
  }
  func ack() async throws -> Outcome {
    hit("submit")
    precondition(reopen())
    try await Task.sleep(for: .milliseconds(100))
    precondition(
      sqlite3_exec(sqlite, "UPDATE journal SET state='accepted' WHERE id=1", nil, nil, nil)
        == SQLITE_OK)
    responded = .now
    return .accepted
  }
  func journalEVMSignature(sendID: String, signed: JournalRow) async throws { _ = try save() }
  func journalWalletConnectSolana(
    id: String, walletID: String, accountID: String, request: Int, signed: Int
  ) async throws -> JournalRow { try save() }
  func journalWalletConnectBitcoin(
    id: String, walletID: String, accountID: String, plan: Review, signed: Int
  ) async throws -> JournalRow { try save() }
  func journalWalletConnectStellar(
    id: String, walletID: String, accountID: String, plan: Int, signed: JournalRow
  ) async throws -> JournalRow { try save() }
  func journalWalletConnectSui(
    id: String, walletID: String, accountID: String, plan: Review, signed: Int
  ) async throws -> JournalRow { try save() }
  func journalTronSwap(id: String, signed: JournalRow) async throws { _ = try save() }
  func transitionSend(_ id: String, from: String, to: String) async throws -> Bool { true }
  func submit(_ signed: JournalRow, plan: Int, reconcileFirst: Bool) async throws -> Outcome {
    try await ack()
  }
  func walletConnectSubmit(_ signed: Int, request: Int) async throws -> Outcome { try await ack() }
  func walletConnectSubmit(_ signed: JournalRow, review: Int) async throws -> Outcome {
    try await ack()
  }
  func submit(_ tx: Int, sender: String) async throws -> (ResultWithOutcome) {
    .init(outcome: try await ack())
  }
  func reconcileSwap(_ bytes: JournalRow) async throws -> Outcome { try await ack() }
  func broadcast(_ signed: Int, network: Int) async throws -> Outcome { try await ack() }
  func settleWalletConnectStellar(_ id: String, outcome: Outcome) async throws {}
  func settleWalletConnectBitcoin(_ id: String, status: Outcome) async throws {}
  func settleWalletConnectSolana(_ id: String, outcome: Outcome) async throws {}
  func settleWalletConnectSui(_ id: String, outcome: Outcome) async throws {}
  func settleTronSwap(id: String, outcome: Outcome) async throws {}
}
struct ResultWithOutcome { let outcome: Outcome }
struct Review {
  struct Request {
    let account = "fixture"
    let network = 1
  }
  let request = Request()
}
@MainActor final class Session {
  let vault: Vault
  var current = true
  init(_ v: Vault) { vault = v }
}
struct Catalog {
  func quoteForPreparation(_ order: OathSwapCheckout) async throws -> OathLiFiQuote {
    try await executable(order)
  }
  func executable(_ order: OathSwapCheckout) async throws -> OathLiFiQuote {
    try await order.vault.quote(order)
  }
}
enum OathSwapFunding {
  struct Maximum {
    let order: OathSwapCheckout, quote: OathLiFiQuote, received: ContinuousClock.Instant
  }
  @MainActor static func balances(_ order: OathSwapCheckout, vault: Vault) async throws
    -> OathSwapBudget
  {
    vault.hit("balance")
    try await Task.sleep(for: .milliseconds(60))
    return .init(asset: "100")
  }
  static func check(_ p: OathSwapSigner.Prepared, order: OathSwapCheckout, funds: OathSwapBudget)
    throws
  {
    guard !EVMSendAmount.less(funds.asset, order.atomic) else { throw OathSwapFailure.changed }
  }
  @MainActor static func prepare(_ order: OathSwapCheckout, quote: OathLiFiQuote, vault: Vault,
                                 catalog: Catalog, funds: OathSwapBudget) async throws -> OathSwapSigner.Prepared {
    let prepared = try await OathSwapSigner.prepare(order, quote: quote, vault: vault, funds: funds)
    try check(prepared, order: order, funds: funds)
    return prepared
  }
}
@MainActor final class OathWalletConnectService {
  static let shared = OathWalletConnectService()
  func resumeChainSubmissions() {}
}
enum OathSwapSigner {
  enum Stage: String { case swap }
  struct Prepared {
    let id: String
    let stage = Stage.swap
    let quote: OathLiFiQuote
    let created = Date.now
  }
  @MainActor static func prepare(
    _ order: OathSwapCheckout, quote: OathLiFiQuote, vault: Vault, funds: OathSwapBudget
  ) async throws -> Prepared {
    vault.hit("preflight")
    try await Task.sleep(for: .milliseconds(30))
    return .init(id: order.id.uuidString, quote: quote)
  }
}
struct FundingTask: Equatable {
  let key = 1, attempt = 0
  let generation = UUID()
}
struct FundingResult {
  let key: Int, attempt: Int, issue: OathSwapNotice?
  var generation: UUID? = nil
  var preparation: OathSwapPreparation? = nil
  var routePreparation: OathSwapRoutePreparation? = nil
}
// This timing fixture measures a single chain transaction for every adapter. The multi-step
// consent, settlement and recovery cases run in CheckSwapRoute and ExecutedSwapHistoryTests.
struct OathSwapRoutePreparation {}
struct FixtureQuote {
  enum Phase { case available(Int), multipleSteps(Int) }
  func phase(for item: Item) -> Phase { .available(1) }
}
enum OathSwapRouteExecution {
  static func prepare(_ route: Int, order: OathSwapCheckout, networks: [Network], session: Session,
                      catalog: Catalog, funds: OathSwapBudget, single: OathSwapSigner.Prepared? = nil) async throws -> OathSwapRoutePreparation {
    preconditionFailure("A single-transaction timing fixture entered multi-step execution")
  }
}
@MainActor final class CheckoutShell {
  let quote = FixtureQuote(), networks: [Network] = []
  struct Submission { let id: String, stage: OathSwapSigner.Stage, tool: String }
  let session: Session, catalog = Catalog(), strings = Words(), title = "fixture"
  var sender: Account? = Account(), recipient: Account? = Account(), quoteDraft: Item? = Item()
  var checkout: OathSwapCheckout, preparation: OathSwapPreparation?,
    maximumCandidate: OathSwapFunding.Maximum?
  var fundingTask: FundingTask? = FundingTask(), fundingResult: FundingResult?,
    verifiedPayBalance: (Int, String)?
  var prepared: OathSwapSigner.Prepared?, quoteSummary: (String, String, String)?,
    notice: OathSwapNotice?, submitted: JournalRow?
  var submission: Submission? {
    didSet { if submission != nil && presented == nil { presented = .now } }
  }
  var presented: ContinuousClock.Instant?, passcode = false, signing = false, visible = true,
    checkingInterruptedSubmission = false
  var revision = 0, digits: [UInt8] = []
  enum Scene { case active }
  let scene = Scene.active
  #if OPTIMIZED
    let balanceReads = OathSwapBalanceReads()
    let balanceKey: OathSwapBalanceReads.Key? = .init(
      wallet: "test", account: "test", owner: "test", asset: "native", scope: nil, pay: "100",
      native: "100", payDate: nil, nativeDate: nil, attempt: 0)
  #endif
  init(_ vault: Vault, bridge: Bool) {
    session = Session(vault)
    quoteDraft = Item(destination: .init(id: bridge ? 56 : 1))
    checkout = OathSwapCheckout(
      review: quoteDraft!, minimum: "89", sender: Account(), recipient: Account(), session: session)!
  }
  #if SINGLE_REVIEW
    // Use the same executable plan the editor handed to the review button. The underlying
    // submit/recovery method and each adapter's journal boundary are production code.
    func confirmPrepared(_ draft: OathSwapPreparation) {
      guard !signing, submission == nil else { return }
      signing = true
      Task {
        defer { signing = false }
        do {
          try await OathSwapDirectExecution.submit(draft, receipt: .init(), session: session, digits: nil,
            reason: "fixture", didJournal: { [self] in
              submission = .init(id: draft.plan.id, stage: draft.plan.stage, tool: draft.plan.quote.tool)
            }, authorize: { [self] in try await MainActor.run {
              guard visible, session.current else { throw CancellationError() }
            } })
          submitted = try await session.vault.nativeSwapOrders(walletID: draft.checkout.sender.walletID, id: draft.plan.id).first
        } catch { show(error, stage: "submit") }
      }
    }
  #endif
  func show(_ error: Error, stage: String) { notice = .message(.wcQuoteUpdated) }
  func dismiss() { visible = false }
}
typealias OathSwapAsset = Asset
typealias OathWalletVault = Vault
enum EVMSendError: Error { case busy }
