import Foundation

// Boundary fakes. Home's actual scheduling, eligibility and cloud-status
// policy are inserted by the runner, rather than copied into the assertions.
@MainActor final class Database {
    var calls = 0
    var pending: [String: WalletBackupOffer] = [:]
    var continuations: [String: CheckedContinuation<Void, Never>] = [:]
    var fails = false
    var status: WalletCloudBackupStatus = .unconfirmed
    func claimBackupOfferWithStatus(walletID: String) async throws -> WalletBackupOfferClaim? {
        calls += 1
        await withCheckedContinuation { continuations[walletID] = $0 }
        if fails { throw CocoaError(.fileWriteUnknown) }
        guard let offer = pending[walletID], status.visibleOffer(for: offer) != nil else { return nil }
        pending[walletID] = nil
        return WalletBackupOfferClaim(offer: offer, cloud: status)
    }
    func finish(_ id: UUID) { continuations.removeValue(forKey: id.uuidString)?.resume() }
}
@MainActor struct Vault {
    let db: Database
    func database() async throws -> Database { db }
}
struct Restriction { var acknowledged = false; var restricted: [Int] = [] }
@MainActor final class Session {
    let vault: Vault
    var displayedProfile: Profile?
    var isUnlocked = true, changingWallet = false, resetting = false, presentsOnboarding = false
    var pendingCustomizationID: String?
    var stablecoinSecurityStates: [UUID: Restriction] = [:]
    init(_ db: Database) { vault = Vault(db: db) }
}
@MainActor final class OathWalletConnectService {
    static let shared = OathWalletConnectService()
    var needsPresentation = false, presentationOpen = false
}
@MainActor final class OathWalletLinkInbox {
    static let shared = OathWalletLinkInbox()
    var pending: Int?
}
@MainActor final class OathVaultImportInbox {
    static let shared = OathVaultImportInbox()
    var pending: Int?, active: Int?
}
enum OathDiagnostics {
    @TaskLocal static var operationID: UUID?
    static func record(_ error: Error, component: String, operation: String) {}
}
struct Profile { let id: UUID }
struct Wallet { var pendingBackupOffer: WalletBackupOffer? }
struct Sidebar { var isVisible = false }
enum Phase { case active, inactive, background }
enum Tab { case wallet, explore }
enum Sheet: Equatable {
    case backup(UUID, WalletBackupOffer), multisig(UUID, [Int]), stablecoin(UUID, [Int]), editor
}
@MainActor final class Home {
    let session: Session
    var profile: Profile? { didSet { session.displayedProfile = profile } }
    var currentWallet: Wallet?
    var scenePhase = Phase.active
    var selectedTab = Tab.wallet
    var lockCoverHidden = true
    var walletPath: [Int] = []
    var showsAppSettings = false
    var sidebarRemovalActive = false
    var sidebar = Sidebar()
    var showsScanner = false
    var searchPresented = false
    var walletActionFailed = false
    var scannedRecipient: Int?
    var pendingWalletDestination: Int?
    var scanError: Int?
    var hasPendingMultisigNotice = false
    var multisigFindings: [Int] = []
    var securityNotices = WalletSecurityNoticeQueue()
    var sheet: Sheet?
    struct Display { let walletID: String? }
    var portfolioPresentation: Display { .init(walletID: profile?.id.uuidString) }

    // PRODUCTION_SCHEDULING

    // Model the request view's lifetime, including coalesced updates.
    private var previous: SecurityNoticeRequest?
    func render() {
        guard previous != nextSecurityNotice else { return }
        previous = nextSecurityNotice
        presentNextSecurityNotice()
    }

    init(offer: WalletBackupOffer = .cloudOrManual) {
        let db = Database()
        session = Session(db)
        select(UUID(), offer: offer)
    }
    func select(_ id: UUID, offer: WalletBackupOffer) {
        profile = Profile(id: id)
        currentWallet = Wallet(pendingBackupOffer: offer)
        backupStatus = nil
        session.vault.db.pending[id.uuidString] = offer
    }
    func dismiss() {
        sheet = nil
        presentedSheetID = nil
        securityNotices.didDismiss()
    }
}

@main struct Check {
    @MainActor static func main() async {
        for offer in [WalletBackupOffer.cloudOrManual, .cloudOnly, .manualOnly] {
            let home = Home(offer: offer)
            let id = home.profile!.id
            home.render()
            await drain()
            precondition(home.session.vault.db.calls == 0, "Do not consume before native Home appears")
            home.homeHasAppeared = true
            precondition(!home.balanceHistoryVisible && home.defersHomePreparation)
            home.render()
            await drain()
            for _ in 0..<200 { home.presentNextSecurityNotice() }
            await drain()
            precondition(home.session.vault.db.calls == 1, "Home should claim once even before the cloud observation emits")
            // Simulate the wallet observation arriving before claim completion.
            home.currentWallet?.pendingBackupOffer = nil
            precondition(home.backupStatusWalletID == id, "Keep local status observation alive during claim")
            precondition(!home.balanceHistoryVisible, "Do not start the chart between SQL and claim completion")
            home.session.vault.db.finish(id)
            await drain()
            home.render()
            precondition(home.sheet == .backup(id, offer), "Claim completion must present without a second appearance")
            precondition(home.backupStatus?.walletID == id && home.backupStatus?.cloud == .unconfirmed)
            precondition(home.shouldPreparePortfolio, "Opening backup must not suspend background wallet work")
            home.presentedSheetID = "backup"
            home.sheet = nil
            precondition(!home.balanceHistoryVisible && home.defersHomePreparation, "Wait until onDismiss")
            home.dismiss()
            precondition(home.balanceHistoryVisible && !home.defersHomePreparation)
            for _ in 0..<200 { home.presentNextSecurityNotice() }
            await drain()
            precondition(home.sheet == nil && home.session.vault.db.calls == 1, "Dismissal must not repeat the offer")
        }

        // In the opposite order the wallet still says pending when the
        // write finishes. No other observation or appearance will fire.
        let late = Home(offer: .cloudOnly)
        late.homeHasAppeared = true
        let lateID = late.profile!.id
        late.session.vault.db.status = .uploading
        late.backupStatus = (UUID(), .uploaded)
        late.render()
        await drain()
        late.session.vault.db.finish(lateID)
        await drain()
        late.render()
        precondition(late.sheet == .backup(lateID, .cloudOnly) && late.backupStatus?.cloud == .uploading)
        late.dismiss()
        late.render()
        await drain()
        precondition(late.session.vault.db.calls == 1 && late.balanceHistoryVisible, "Ignore stale pending metadata")
        late.currentWallet?.pendingBackupOffer = nil
        precondition(late.sheet == nil)

        let uploaded = Home(offer: .cloudOnly)
        uploaded.homeHasAppeared = true
        uploaded.session.vault.db.status = .uploaded
        uploaded.render()
        await drain()
        uploaded.session.vault.db.finish(uploaded.profile!.id)
        await drain()
        uploaded.render()
        precondition(uploaded.sheet == nil && uploaded.session.vault.db.calls == 1)
        precondition(uploaded.balanceHistoryVisible && !uploaded.defersHomePreparation,
                     "An empty claim must release Home even if receipt observation never arrives")
        let uploadedID = uploaded.profile!.id
        uploaded.backupStatus = (uploadedID, .uploaded)
        uploaded.render()
        uploaded.session.vault.db.status = .unconfirmed
        uploaded.backupStatus = (uploadedID, .unconfirmed)
        uploaded.render()
        await drain()
        uploaded.session.vault.db.finish(uploadedID)
        await drain()
        uploaded.render()
        precondition(uploaded.sheet == .backup(uploadedID, .cloudOnly), "A removed receipt can restore eligibility")

        let home = Home()
        home.homeHasAppeared = true
        let id = home.profile!.id
        home.presentedSheetID = "create-import-editor"
        precondition(!home.balanceHistoryVisible)
        home.presentNextSecurityNotice()
        await drain()
        precondition(home.session.vault.db.calls == 0, "Wait for actual editor dismissal, not just a nil sheet binding")
        home.dismiss()
        precondition(!home.balanceHistoryVisible, "Skip intermediate Home visit before backup")
        home.render()
        await drain()
        precondition(home.session.vault.db.calls == 1)
        home.session.changingWallet = true
        home.session.vault.db.finish(id)
        await drain()
        home.render()
        precondition(home.sheet == nil && home.claimedBackupOffers[id] != nil, "Retain a claim if another flow wins")
        let other = UUID()
        home.select(other, offer: .cloudOnly)
        home.session.changingWallet = false
        home.render()
        await drain()
        home.session.vault.db.finish(other)
        await drain()
        home.render()
        precondition(home.sheet == .backup(other, .cloudOnly), "Never present a claim for the previous wallet")
        home.currentWallet?.pendingBackupOffer = nil
        home.dismiss()
        home.profile = Profile(id: id)
        home.backupStatus = (id, .unconfirmed)
        home.render()
        precondition(home.sheet == .backup(id, .cloudOrManual), "Resume the deferred claim when its wallet returns")

        let failed = Home()
        failed.homeHasAppeared = true
        failed.session.vault.db.fails = true
        failed.render()
        await drain()
        failed.session.vault.db.finish(failed.profile!.id)
        await drain()
        precondition(failed.sheet == nil && failed.balanceHistoryVisible, "Failures must not block normal Home work")
        let firstRetry = failed.pendingBackupRetry!
        await failed.retryBackupOffer(firstRetry)
        await drain()
        precondition(failed.session.vault.db.calls == 2, "Retry without a second Home event")
        failed.session.vault.db.finish(failed.profile!.id)
        await drain()
        let nextRetry = failed.pendingBackupRetry!
        precondition(nextRetry.delay > firstRetry.delay)
        failed.session.vault.db.fails = false
        await failed.retryBackupOffer(nextRetry)
        await drain()
        precondition(failed.session.vault.db.calls == 3, "A second failure cannot strand the reminder")
        failed.session.vault.db.finish(failed.profile!.id)
        await drain()
        failed.render()
        precondition(failed.sheet != nil && failed.pendingBackupRetry == nil)
        failed.dismiss()
        failed.render()
        await failed.retryBackupOffer(firstRetry)
        await drain()
        precondition(failed.sheet == nil && failed.session.vault.db.calls == 3)

        let interrupted = Home()
        interrupted.homeHasAppeared = true
        interrupted.session.vault.db.fails = true
        interrupted.render()
        await drain()
        interrupted.session.vault.db.finish(interrupted.profile!.id)
        await drain()
        let pending = interrupted.pendingBackupRetry!
        interrupted.scenePhase = .background
        interrupted.render()
        await interrupted.retryBackupOffer(pending)
        await drain()
        precondition(interrupted.session.vault.db.calls == 1 && interrupted.pendingBackupRetry == nil)
        interrupted.scenePhase = .active
        interrupted.session.vault.db.fails = false
        interrupted.render()
        await drain()
        interrupted.session.vault.db.finish(interrupted.profile!.id)
        await drain()
        interrupted.render()
        precondition(interrupted.sheet != nil)

        for blocked in 0..<10 {
            let home = Home()
            home.homeHasAppeared = true
            switch blocked {
            case 0: home.scenePhase = .inactive
            case 1: home.session.isUnlocked = false
            case 2: home.lockCoverHidden = false
            case 3: home.selectedTab = .explore
            case 4: home.session.pendingCustomizationID = "fixture"
            case 5: home.session.presentsOnboarding = true
            case 6: home.showsScanner = true
            case 7: home.walletPath = [1]
            case 8: home.session.displayedProfile = Profile(id: UUID())
            default: home.session.resetting = true
            }
            home.presentNextSecurityNotice()
            await drain()
            precondition(home.session.vault.db.calls == 0, "Unavailable Home cannot consume its reminder")
        }
        print("PASS: created/imported offers, delayed SQL/observation ordering, 200 duplicate events, immediate completion, dismissal barrier, wallet switch, retry, once-only delivery and background-work independence")
    }
    @MainActor static func drain() async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
