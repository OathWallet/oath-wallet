import OathDiagnostics
import Foundation
import Observation
import OathDatabase
import OathAnkr
import OathMarketData
import OathBitcoin
#if canImport(UIKit)
import UIKit
#endif

private extension WalletSnapshot {
    var hasObservedBalance: Bool {
        totalFiat != 0 || holdings.contains { $0.amountAtomic != nil }
            || accountSync.contains { $0.lastSuccess != nil && $0.totalBalanceUsd != nil }
    }
}

@MainActor @Observable
final class OathWalletSession {
    enum State { case loading, upgrading, onboarding, locked, home(OathWalletProfile), unavailable }
    enum LegacyPhase { case passcode, migrating, biometrics, failed }
    private(set) var legacyPhase: LegacyPhase = .migrating
    @ObservationIgnored private var legacySource: LegacyWalletSnapshot?
    @ObservationIgnored private let legacySourceURL: URL
    @ObservationIgnored private let legacySecrets: any OathLegacySecretReading
    var isUpgrading: Bool { if case .upgrading = state { true } else { false } }
    enum LockReason { case automatic, manual }
    var state: State = .loading
    var busy = false
    private(set) var animatesUnlock = true
    private(set) var unlockGreeting: OathStringKey?
    private(set) var unlockBiometrics: OathBiometricKind?
    private(set) var lockVisitID = UUID()
    @ObservationIgnored private var automaticPrompt = OathAutomaticBiometricPrompt()
    @ObservationIgnored private(set) var foregroundVisit = UUID()
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private let availableUnlockBiometrics: @MainActor () -> OathBiometricKind?
    var notice: OathStringKey?
    // Display-only metadata survives a lock so SwiftUI does not destroy the
    // current navigation/sheet hierarchy. Secrets still live only in the vault.
    private(set) var displayedProfile: OathWalletProfile?
    @ObservationIgnored private var storedPortfolio: WalletSnapshot?
    struct PortfolioContext: Equatable {
        let wallet: WalletRecord
        let accounts: [AccountRecord]
        let currency: String
        let selectedAccount: HomeAccountSelection?
    }
    // Navigation and account-scoped tasks only need a new value when their inputs change.
    private(set) var portfolioContext: PortfolioContext?
    private(set) var displayExchangeRate: Decimal?
    private(set) var portfolioRevision: UInt64 = 0
    private(set) var hasObservedHomeBalance = false
    // Navigation observes identity, not every quantity/checkpoint in a snapshot.
    private(set) var selectedHomeAccount: HomeAccountSelection?
    @ObservationIgnored private var snapshotRequest: UInt64 = 0
    private(set) var portfolio: WalletSnapshot? {
        get { access(keyPath: \.portfolio); return storedPortfolio }
        set {
            withMutation(keyPath: \.portfolio) { storedPortfolio = newValue }
            let selection = newValue?.selectedAccount
            let context = newValue.map { PortfolioContext(wallet: $0.wallet, accounts: $0.accounts, currency: $0.currency, selectedAccount: selection) }
            if portfolioContext != context { portfolioContext = context }
            let rate = newValue?.displayExchangeRate
            if displayExchangeRate != rate { displayExchangeRate = rate }
            if selectedHomeAccount != selection {
                assetHistoryPages.removeAll()
                selectedHomeAccount = selection
            }
            swapScreen.setWallet(newValue?.wallet.id, selection: selection)
            portfolioRevision &+= 1
            let hidden = portfolio?.settings["balancesHidden"] == "true"
            if balancesHidden != hidden { balancesHidden = hidden }
            if let portfolio, assetFilterEditorState?.walletID == portfolio.wallet.id {
                assetFilterEditorState?.model.acceptCommitted(portfolio.assetFilter)
            }
            homePortfolio.receive(newValue)
            let observed = newValue?.hasObservedBalance == true
            if hasObservedHomeBalance != observed { hasObservedHomeBalance = observed }
        }
    }
    let homePortfolio = OathHomePortfolioModel()
    let swapActivity = OathSwapActivityModel()
    let swapPreparation = OathSwapPreparationCoordinator()
    let swapScreen = OathSwapScreenState()
    // Cache the durable per-wallet UI preference. It contains no credentials
    // and does not change signing rules or wallet protection.
    private(set) var multisigNoticeStates: [UUID: MultisigNoticeState] = [:]
    private(set) var stablecoinSecurityStates: [UUID: StablecoinSecurityState] = [:]
    @ObservationIgnored private var assetHistoryPages: [OathHomeHistorySnapshot] = []
    private(set) var homeHistory: OathHomeHistorySnapshot?
    // Display evidence belongs to the wallet session, not a visible Home pill.
    // Keep it through modal presentation, scene inactivity and authentication.
    private(set) var balanceDaySummary: BalanceDaySummary?
    private struct BalanceDayScope: Equatable {
        let walletID: String
        let currency: String
        let interval: DateInterval
    }
    @ObservationIgnored private var balanceDayScope: BalanceDayScope?
    @ObservationIgnored private var balanceDayObservation: Task<Void, Never>?
    private(set) var wallets: [WalletRecord] = [] {
        didSet {
            // A deleted wallet may later be restored from a backup with the
            // same UUID. Reload its durable preference rather than a stale cache.
            let activeIDs = Set(wallets.compactMap { UUID(uuidString: $0.id) })
            multisigNoticeStates = multisigNoticeStates.filter { activeIDs.contains($0.key) }
            stablecoinSecurityStates = stablecoinSecurityStates.filter { activeIDs.contains($0.key) }
        }
    }
    private(set) var recentlyDeletedWallets: [WalletRecord] = []
    @ObservationIgnored private var deletionTimer: Task<Void, Never>?
    private(set) var changingWallet = false
    private(set) var resetting = false
    private var activeBitcoinRefreshes = 0
    var bitcoinRefreshing: Bool { activeBitcoinRefreshes > 0 }
    private(set) var bitcoinRefreshFailed = false
    private(set) var bitcoinRevision = 0
    private(set) var usesSyntheticPortfolio = false
    @ObservationIgnored private var fixtureRefreshWork: (@MainActor @Sendable () async throws -> Void)?
    @ObservationIgnored private var homeActivationWork: Task<Void, Never>?
    @ObservationIgnored private var bitcoinDiscoveryWork: Task<Void, Never>?
    @ObservationIgnored private var bitcoinWork: Task<Void, Never>?
    @ObservationIgnored private var solanaWork: Task<Void, Never>?
    @ObservationIgnored private var ankrWork: Task<Void, Never>?
    @ObservationIgnored private var assetFilterWork: Task<Void, Never>?
    @ObservationIgnored private var assetFilterEditorState: (walletID: String, model: OathAssetFilterModel)?
    @ObservationIgnored private var addedTokenPriceWork: Task<Void, Never>?
    @ObservationIgnored let tokenSelection = OathTokenSelectionModel()
    let managedTokenOperations = OathManagedTokenOperations()
    @ObservationIgnored private let managedTokenRefreshes = OathManagedTokenRefreshQueue()
    private(set) var ankrRefreshFailed = false
    private(set) var ankrRevision = 0
    private(set) var resetFailed = false
    var isLocked: Bool { if case .locked = state { true } else { false } }
    var isUnlocked: Bool { if case .home = state { true } else { false } }
    var allowsAutomaticBiometricUnlock: Bool { isLocked && lockReason == .automatic }
    // Session-owned intent survives lock-screen recreation and scene activation.
    // A manual lock requires an explicit PIN entry or biometric-button tap.
    private var lockReason: LockReason = .automatic
    var allowsBackgroundWalletWork: Bool { !resetting && (isUnlocked || isLocked) }
    private var completingInitialSetup = false
    private(set) var welcomesWithRetainedWallets = false
    var presentsOnboarding: Bool {
        if case .onboarding = state { return true }
        return completingInitialSetup || welcomesWithRetainedWallets
    }
    var pendingCustomizationID: String? {
        guard let id = displayedProfile?.id.uuidString,
              wallets.contains(where: { $0.id == id && $0.needsCustomization }) else { return nil }
        return id
    }
    // A separate observable scalar prevents every balance/sync checkpoint
    // from invalidating every screen that only reads the visibility setting.
    private(set) var balancesHidden = false
    private(set) var biometricRepairNeeded = false
    private(set) var security = OathWalletSecurityState()
    @ObservationIgnored private var lockPolicy = OathAutoLockPolicy()
    @ObservationIgnored private var backgroundLock: Task<Void, Never>?
    @ObservationIgnored private var vaultLockWork: Task<Void, Never>?
    let vault: OathWalletVault
    @ObservationIgnored private var generation = UUID() {
        didSet {
            activeBitcoinRefreshes = 0
            bitcoinDiscoveryWork?.cancel()
            bitcoinDiscoveryWork = nil
            homeActivationWork?.cancel()
            homeActivationWork = nil
            assetFilterEditorState?.model.cancel()
            assetFilterEditorState = nil
        }
    }
    var sendSessionGeneration: UUID { generation }
    @ObservationIgnored private var unlockWork: Task<OathWalletProfile, Error>?
    @ObservationIgnored private let portfolioRefresh = PortfolioRefreshCoordinator<WalletSnapshot>()
    @ObservationIgnored private var balanceSnapshotWork: Task<Void, Never>?
    @ObservationIgnored private var observationCurrency: String?
    @ObservationIgnored private var walletsObservation: Task<Void, Never>?
    @ObservationIgnored private var walletWork: Task<OathWalletProfile, Error>?
    @ObservationIgnored private let protectedDataAvailable: @MainActor () -> Bool
    @ObservationIgnored private var waitingForProtectedStartup = false
    @ObservationIgnored private var loadingProtectedWallet = false

    init(vault: OathWalletVault? = nil, legacySourceURL: URL = OathLegacyUpgrade.sourceURL,
         legacySecrets: any OathLegacySecretReading = OathLegacyKeychain(),
         protectedDataAvailable: (@MainActor () -> Bool)? = nil,
         availableUnlockBiometrics: @escaping @MainActor () -> OathBiometricKind? = OathBiometricKind.availableForUnlock) {
        self.availableUnlockBiometrics = availableUnlockBiometrics
        self.legacySourceURL = legacySourceURL
        self.legacySecrets = legacySecrets
        self.protectedDataAvailable = protectedDataAvailable ?? {
            #if canImport(UIKit)
            UIApplication.shared.isProtectedDataAvailable
            #else
            true
            #endif
        }
        if let vault { self.vault = vault; return }
        #if DEBUG && targetEnvironment(simulator)
        // Test isolation, not an authentication bypass. Every test still uses
        // the real Keychain, encryption, passcode flow, and unlock checks.
        if let scope = UserDefaults.standard.string(forKey: "oath.walletTestScope"), UUID(uuidString: scope) != nil {
            let service = "org.oathwallet.tests." + scope
            let installation = OathInstallationSecurity.live(namespace: service)
            self.vault = OathWalletVault(storage: OathInstallationVaultStorage(
                raw: OathVaultKeychain(service: service + ".wallet-vault"), installation: installation),
                biometricStore: OathBiometricCredentialStore(service: service + ".wallet-biometry-v1",
                                                              installation: installation))
            return
        }
        #endif
        self.vault = OathWalletVault()
    }

    func resumeProtectedStartup() async {
        guard waitingForProtectedStartup, protectedDataAvailable() else { return }
        await load()
    }

    func load() async {
        guard !loadingProtectedWallet, case .loading = state else { return }
        // A background/cold scene may connect before iOS releases protected
        // files. Return promptly so scene restoration never waits for unlock.
        // In particular, no absent key/credential can be inferred in this state.
        guard protectedDataAvailable() else { waitingForProtectedStartup = true; return }
        // MainActor methods can reenter at await. Scene/protected-data callbacks
        // must not open the same vault again while the first load is suspended.
        loadingProtectedWallet = true
        defer { loadingProtectedWallet = false }
        waitingForProtectedStartup = false
        await OathDiagnostics.$operationID.withValue(UUID()) {
            await loadProtectedWallet()
        }
    }

    private func loadProtectedWallet() async {
        let token = generation
        var stage = "reset_journal"
        do {
            // Explicit recovery and authenticated empty-vault cleanup outrank
            // old-source reads. Ordinary pre-release reset intent does not.
            let recoveryReset = try await vault.hasPendingLegacyRecoveryReset()
            let emptyWalletReset = try await vault.hasPendingEmptyWalletReset()
            if recoveryReset || emptyWalletReset {
                guard token == generation else { return }
                resetting = true
                Task { await continueReset() }
                return
            }
            stage = "legacy_read"
            if let source = try await LegacyWalletSource.read(at: legacySourceURL),
               try await vault.needsLegacyMigration(source) {
                guard token == generation else { return }
                legacySource = source
                legacyPhase = source.security.appLockEnabled ? .passcode : .migrating
                state = .upgrading
                if !source.security.appLockEnabled { Task { await self.upgradeLegacy(digits: nil) } }
                return
            }
            // Present recovery progress immediately after an interrupted reset;
            // never keep UIKit's launch surface waiting for file cleanup.
            stage = "reset_journal"
            if try await vault.hasPendingReset() {
                guard token == generation else { return }
                resetting = true
                Task { await continueReset() }
                return
            }
            stage = "vault_read"
            let exists = try await vault.exists()
            stage = "security_read"
            let security = exists ? try await vault.securityState() : .init()
            guard token == generation, case .loading = state else { return }
            self.security = security
            if exists, !security.passcodeEnabled {
                stage = "unlock"
                let profile = try await vault.unlockWithoutPasscode(stage: &stage)
                stage = "home_prepare"
                try await openHome(profile, token: token)
                return
            }
            // SQL metadata can populate the real Home behind the blur without
            // opening the vault. Legacy/missing metadata must not block unlock.
            stage = "locked_display"
            let snapshot = exists ? await OathDiagnostics.attemptOptional("lockedDisplaySnapshot", body: { try await vault.lockedDisplaySnapshot() }) : nil
            let records = exists ? (await OathDiagnostics.attempt("displayWallets", body: { try await vault.displayWallets() })) : nil
            guard token == generation, case .loading = state else { return }
            if let snapshot, let profile = OathDiagnostics.attempt("decode_locked_profile", body: { try OathWalletProfile.stored(snapshot) }) {
                try await prepareHomeDisplay(snapshot, database: vault.database(), token: token)
                guard token == generation else { return }
                displayedProfile = profile
                portfolio = snapshot
                // Public names only, to keep the selected name consistent in
                // Home's cold-launch backdrop. The vault still owns membership.
                wallets = records ?? [snapshot.wallet]
            }
            guard token == generation, case .loading = state else { return }
            state = exists ? .locked : .onboarding
            if exists { prepareUnlockPresentation() }
        } catch is CancellationError {
            // An interrupted scene connection can retry local readiness; it is
            // not a failed vault or a reason to manufacture an unavailable UI.
        } catch {
            guard token == generation, case .loading = state else { return }
            // The device can lock between the availability check and an I/O
            // completion. Only known protected-access failures may wait. An
            // unlocked permission failure or missing entitlement still reports.
            if !protectedDataAvailable(), Self.isProtectedStartupAccessFailure(error) {
                waitingForProtectedStartup = true
                return
            }
            OathDiagnostics.record(error, operation: "load", context: ["stage": stage])
            state = .unavailable
        }
    }

    private static func isProtectedStartupAccessFailure(_ error: any Error) -> Bool {
        if case OathPasscodeSaveError.deviceLocked = error { return true }
        if case OathInstallationSecurityError.keychain(-25308) = error { return true }
        let value = error as NSError
        return value.domain == NSCocoaErrorDomain &&
            [CocoaError.fileReadNoPermission.rawValue, CocoaError.fileWriteNoPermission.rawValue].contains(value.code)
    }

    func upgradeLegacy(digits: [UInt8]?) async {
        guard isUpgrading, !busy, let source = legacySource else { return }
        busy = true; notice = nil
        let token = generation
        await vaultLockWork?.value
        guard token == generation else { return }
        legacyPhase = .migrating
        let sourceURL = legacySourceURL
        let secrets = legacySecrets
        let work = Task { [vault] in
            try await OathDiagnostics.$operationID.withValue(UUID()) {
                try await vault.migrateLegacy(source, digits: digits, secrets: secrets, sourceURL: sourceURL)
            }
        }
        unlockWork = work
        defer { if token == generation { busy = false; unlockWork = nil } }
        do {
            let profile = try await work.value
            guard token == generation else { return }
            try await openHome(profile, token: token)
        } catch is CancellationError {
            // Background cancellation retains the original stores and retries after authentication.
        } catch {
            guard token == generation else { return }
            switch error as? OathWalletError {
            case .wrongPasscode: legacyPhase = .passcode; notice = .unlockIncorrect
            case .throttled: legacyPhase = .passcode; notice = .unlockWait
            default:
                // Never attach legacy rows, references or decrypted material to diagnostics.
                OathDiagnostics.record(DiagnosticFailure("legacy_upgrade_failed"), component: "legacy_upgrade", operation: "migrate",
                                       context: ["stage": "authenticated_commit"])
                legacyPhase = .failed
                notice = (error as? LegacyUpgradeError) == .unsupportedWallet ? .legacyUpgradeUnsupported : .legacyUpgradeFailure
            }
        }
    }

    func retryLegacyUpgrade() {
        guard isUpgrading, !busy, !resetting else { return }
        // Re-read public metadata so a repaired/restored source is not compared
        // forever against the snapshot from the first failed attempt.
        notice = nil; legacySource = nil
        state = .loading
        Task { await load() }
    }

    func finishLegacyProtection(enableBiometrics: Bool) async {
        guard isUpgrading, legacyPhase == .biometrics, !busy else { return }
        busy = true; notice = nil
        let token = generation
        defer { if token == generation { busy = false } }
        do {
            if enableBiometrics {
                let result = try await vault.enableBiometrics(strings: .current)
                guard token == generation else { return }
                guard case .enabled = result else { return } // Cancellation keeps the explicit transition on screen.
            }
            try await vault.finishLegacyBiometricTransition()
            try await openHome(try await vault.unlockedProfile(), token: token)
        } catch is CancellationError { }
        catch {
            OathDiagnostics.record(DiagnosticFailure("legacy_protection_transition"), component: "legacy_upgrade", operation: "protection")
            if token == generation { notice = .legacyUpgradeFailure }
        }
    }

    func finishedSetup(requiresCustomization: Bool = true) async {
        // Keep the original NavigationStack alive after the atomic vault save.
        // It pushes Customize after Face ID instead of being replaced by Home.
        completingInitialSetup = requiresCustomization
        let token = generation
        do { try await openHome(try await vault.unlockedProfile(), token: token) }
        catch {
            OathDiagnostics.record(error)
            if token == generation { state = .locked; prepareUnlockPresentation() }
        }
    }

    func finishInitialCustomization() {
        guard isUnlocked, !wallets.isEmpty, pendingCustomizationID == nil else { return }
        completingInitialSetup = false
        welcomesWithRetainedWallets = false
    }

    func refreshSecurity() async throws {
        let token = generation
        let updated = try await vault.securityState()
        guard token == generation else { throw CancellationError() }
        security = updated
        if !updated.biometricsEnabled { biometricRepairNeeded = false }
        if !updated.passcodeEnabled {
            backgroundLock?.cancel(); lockPolicy.reset()
            if isLocked {
                await vaultLockWork?.value
                guard token == generation else { throw CancellationError() }
                try await openHome(try await vault.unlockWithoutPasscode(), token: token)
            }
        }
    }

    func enteredBackground(delay: OathLockDelay, now: ContinuousClock.Instant = .now) {
        foregroundVisit = UUID()
        isInBackground = true
        if isUpgrading {
            if resetting || legacyPhase == .failed { return }
            if legacySource == nil { requestLock(reason: .automatic); return }
            generation = UUID(); unlockWork?.cancel(); unlockWork = nil
            busy = false; notice = nil
            legacyPhase = legacySource?.security.appLockEnabled == true ? .passcode : .migrating
            let previous = vaultLockWork
            vaultLockWork = Task { [vault] in await previous?.value; await vault.lock() }
            return
        }
        guard security.passcodeEnabled else { return }
        if isLocked, busy {
            // Invalidate the credential read and any local Home preparation
            // before a late Face ID reply can publish an unlocked session.
            requestLock(reason: .automatic)
            return
        }
        guard isUnlocked else { return }
        lockPolicy.leave(delay: delay, now: now)
        if lockPolicy.requiresLock(now: now) { requestLock(reason: .automatic); return }
        backgroundLock?.cancel()
        guard let deadline = lockPolicy.deadline else { return }
        backgroundLock = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, self.lockPolicy.requiresLock(now: .now) else { return }
            self.requestLock(reason: .automatic)
        }
    }

    /// Called synchronously before foreground content becomes interactive.
    /// iOS may suspend the timer, so elapsed time is checked again on return.
    func enteringForeground(now: ContinuousClock.Instant = .now) {
        let returning = isInBackground
        isInBackground = false
        if isUpgrading, !busy, legacyPhase == .migrating {
            Task { await upgradeLegacy(digits: nil) }
        }
        backgroundLock?.cancel(); backgroundLock = nil
        if security.passcodeEnabled, lockPolicy.requiresLock(now: now) {
            requestLock(reason: .automatic)
        } else if returning, isLocked {
            prepareUnlockPresentation()
        }
        lockPolicy.reset()
        Task { await purgeExpiredWallets() }
        Task {
            if isUnlocked, !resetting, !changingWallet {
                let token = generation
                if case .home(let current) = state {
                    await OathDiagnostics.attempt("recover_portfolio_observation") {
                        let database = try await vault.database()
                        ensurePortfolioObservation(database: database, walletID: current.id, token: token,
                            currency: Locale.autoupdatingCurrent.currency?.identifier ?? "USD")
                    }
                }
                await recordBalanceSnapshot(.appOpen)
                await refreshBalanceDay()
                await OathPostSendBalanceRefresh.shared.resume(vault: vault)
            }
        }
    }

    func lock(reason: LockReason = .manual) async {
        guard security.passcodeEnabled else { return }
        requestLock(reason: reason)
        await vaultLockWork?.value
    }

    private func requestLock(reason: LockReason) {
        guard !resetting else { return }
        // Repeated lifecycle locks must not undo an existing manual-lock choice.
        if !isLocked || reason == .manual { lockReason = reason }
        backgroundLock?.cancel(); backgroundLock = nil
        lockPolicy.reset()
        generation = UUID()
        homePortfolio.cancel()
        stopBalanceDayObservation()
        homeActivationWork?.cancel(); homeActivationWork = nil
        bitcoinWork?.cancel(); bitcoinWork = nil
        ankrWork?.cancel(); ankrWork = nil
        assetFilterWork?.cancel(); assetFilterWork = nil
        addedTokenPriceWork?.cancel(); addedTokenPriceWork = nil
        tokenSelection.cancel()
        managedTokenOperations.cancel(); managedTokenRefreshes.cancel()
        solanaWork?.cancel(); solanaWork = nil
        portfolioRefresh.stop()
        balanceSnapshotWork?.cancel(); balanceSnapshotWork = nil
        walletsObservation?.cancel()
        walletsObservation = nil
        deletionTimer?.cancel(); deletionTimer = nil
        walletWork?.cancel()
        walletWork = nil
        changingWallet = false
        observationCurrency = nil
        // Freeze the last committed display values underneath the native blur.
        // No observation or refresh may publish new values until authenticated.
        unlockWork?.cancel()
        unlockWork = nil
        busy = false
        notice = nil
        state = .locked
        prepareUnlockPresentation()
        let previous = vaultLockWork
        vaultLockWork = Task { [vault] in
            await previous?.value
            await OathPostSendBalanceRefresh.shared.pause()
            await OathBitcoinSync.shared.cancel()
            await OathAnkrSync.shared.cancel()
            await vault.lock()
        }
    }

    private func prepareUnlockPresentation() {
        guard !isInBackground else { return }
        lockVisitID = UUID()
        automaticPrompt.didEnterBackground()
        unlockBiometrics = security.biometricsEnabled && !biometricRepairNeeded ? availableUnlockBiometrics() : nil
        unlockGreeting = allowsAutomaticBiometricUnlock && unlockBiometrics == .faceID ? OathUnlockGreetings.next() : nil
    }

    func choseUnlockInput() { automaticPrompt.userChoseAuthentication() }

    func attemptAutomaticUnlock(visit: UUID, hasPasscodeInput: Bool) async {
        guard visit == lockVisitID, !isInBackground, allowsAutomaticBiometricUnlock,
              automaticPrompt.claim(isActive: true, isBusy: busy, canUseBiometrics: unlockBiometrics != nil,
                                    hasPasscodeInput: hasPasscodeInput, hasNotice: notice != nil) else { return }
        await unlockWithBiometrics(automatically: true)
    }

    func unlock(_ digits: [UInt8]) async {
        guard !isInBackground, !busy, case .locked = state else { return }
        animatesUnlock = true
        busy = true; notice = nil
        let token = UUID()
        generation = token
        await vaultLockWork?.value
        guard token == generation else { return }
        let vault = vault
        let work = Task {
            try await OathDiagnostics.$operationID.withValue(token) {
                try await vault.unlock(digits: digits)
            }
        }
        unlockWork = work
        defer { if token == generation { busy = false; unlockWork = nil } }
        do {
            let profile = try await work.value
            guard token == generation else { return }
            // Only a verified wallet passcode may replace a missing/stale key.
            // A fresh system match is still required to enable biometrics.
            if biometricRepairNeeded {
                let result = await OathDeviceBiometrics(
                    credentialStore: vault.biometricStore,
                    credentialProvider: { try await vault.biometricCredential() }
                ).enableIfAvailable()
                guard token == generation else { return }
                if case .enabled = result { biometricRepairNeeded = false }
            }
            try await openHome(profile, token: token)
        } catch is CancellationError {
            // Locking/backgrounding cancels an attempt without an error dialog.
        } catch {
            guard token == generation else { return }
            switch error as? OathWalletError {
            // Rejection and lockout are authentication results. The vault still
            // reports original crypto/storage failures before mapping errors;
            // a second generic wrongPasscode event adds no failure evidence.
            case .throttled: notice = .unlockWait
            case .wrongPasscode: notice = .unlockIncorrect
            default:
                OathDiagnostics.$operationID.withValue(token) { OathDiagnostics.record(error) }
                notice = .walletUnavailable
            }
        }
    }

    func unlockWithBiometrics(automatically: Bool = false) async {
        guard !isInBackground, !busy, security.biometricsEnabled, !biometricRepairNeeded, case .locked = state else { return }
        // Enforce intent here as well as in the view: a queued automatic request
        // must not start authentication after the user explicitly locks the app.
        guard !automatically || allowsAutomaticBiometricUnlock else { return }
        busy = true; notice = nil
        let token = UUID()
        generation = token
        await vaultLockWork?.value
        guard token == generation else { return }
        let vault = vault
        let reason = OathLocalizer.current.text(.unlockReason)
        let requiresFreshMatch = automatically && unlockBiometrics == .faceID
        let work = Task {
            try await OathDiagnostics.$operationID.withValue(token) {
                try await vault.unlockWithBiometrics(reason: reason, requiringFreshMatch: requiresFreshMatch)
            }
        }
        unlockWork = work
        defer {
            if token == generation {
                busy = false
                unlockWork = nil
                if isLocked { unlockGreeting = nil }
            }
        }
        do {
            let profile = try await work.value
            guard token == generation else { return }
            animatesUnlock = automatically && unlockGreeting != nil
            try await OathDiagnostics.$operationID.withValue(token) {
                try await openHome(profile, token: token)
            }
        } catch is CancellationError {
            // Never resurrect an attempt after the app has been locked.
        } catch {
            // A declined/locked biometric prompt uses the app PIN fallback;
            // it is expected authentication control flow, not an app failure.
            if (error as? OathBiometricCredentialError)?.isExpectedAuthenticationOutcome != true {
                OathDiagnostics.$operationID.withValue(token) {
                    OathDiagnostics.record(error, component: "wallet_session", operation: "biometric_unlock")
                }
            }
            guard token == generation else { return }
            switch error as? OathBiometricCredentialError {
            case .missing where automatically:
                // A passcode-only wallet has no enrolled credential. Opening
                // its screen must not show an error or opt it into biometrics.
                break
            case .missing, .invalid:
                biometricRepairNeeded = true
            case .cancelled, .unavailable, .keychain: break
            default: notice = .walletUnavailable
            }
        }
    }

    func backedUp() async throws {
        let updated = try await vault.markBackedUp()
        guard case .home(let current) = state, current.id == updated.id else { return }
        publishHome(updated)
    }

    func refresh() async throws {
        guard case .home(let current) = state else { return }
        let token = generation
        var coordinating = false
        do {
            let database = try await vault.database()
            let currency = Locale.autoupdatingCurrent.currency?.identifier ?? "USD"
            ensurePortfolioObservation(database: database, walletID: current.id, token: token, currency: currency)
            try await database.checkStorageForRefresh()
            coordinating = true
            try await portfolioRefresh.perform(work: {
                async let balanceEvent: Void = recordBalanceSnapshot(.refresh)
                async let bitcoin: Result<Void, Error> = refreshBitcoinResult()
                async let ankr: Result<Void, Error> = refreshAnkrResult()
                let results = await (bitcoin, ankr)
                await balanceEvent
                if token == generation { await recordBalanceSnapshot(.balanceUpdate, settled: true) }
                return [BalanceRefreshOutcome(results.0), BalanceRefreshOutcome(results.1)]
            }, read: {
                try await database.homeSnapshot(walletID: current.id.uuidString, currency: currency)
            }, isCurrent: {
                token == generation && isUnlocked && displayedProfile?.id == current.id
            }, publish: { value in
                try await applyPortfolioSnapshot(value, walletID: current.id, token: token, database: database)
                ensurePortfolioObservation(database: database, walletID: current.id, token: token, currency: currency)
            })
        } catch {
            // Provider/reconciliation failures are reported at their owning boundary.
            if !coordinating { OathDiagnostics.record(error, component: "portfolio_refresh", operation: "prepare") }
            guard token == generation, case .home = state else { return }
            throw error
        }
    }

    /// Local history only: values and wallet identifiers never enter telemetry.
    /// SQLite performs the snapshot read and append off the main actor.
    func recordBalanceSnapshot(_ reason: BalanceSnapshotReason, settled: Bool = false,
                               openingHome: Bool = false) async {
        guard case .home(let profile) = state, !resetting, !changingWallet || openingHome else { return }
        let token = generation
        await OathDiagnostics.$operationID.withValue(UUID()) {
            do {
                let database = try await vault.database()
                try Task.checkCancellation()
                guard token == generation, case .home(let active) = state, active.id == profile.id else { return }
                try await database.recordCurrentBalance(walletID: profile.id.uuidString,
                    currency: Locale.autoupdatingCurrent.currency?.identifier ?? "USD", reason: reason, settled: settled)
            } catch is CancellationError { } // Expected lock/navigation cancellation.
            catch { OathDiagnostics.record(error, component: "balance_history", operation: "append_snapshot") }
        }
    }

    private func scheduleBalanceSnapshot(token: UUID) {
        balanceSnapshotWork?.cancel()
        balanceSnapshotWork = Task { [weak self] in
            // Coalesce rapid provider/price commits, never their visible balance
            // updates. Session ownership also captures changes off the Home tab.
            do { try await Task.sleep(for: .milliseconds(450)) }
            catch { return } // Expected replacement, lock or wallet switch.
            guard let self, token == self.generation, self.isUnlocked else { return }
            await self.recordBalanceSnapshot(.balanceUpdate)
        }
    }

    func balanceChange(on interval: DateInterval) -> BalanceDayChange? {
        guard let portfolio, let summary = balanceDaySummary,
              summary.walletID == portfolio.wallet.id,
              summary.hiddenAssetIDs == portfolio.hiddenAssetIDs,
              summary.interval == interval else { return nil }
        if let change = summary.change(for: portfolio) { return change }
        // An empty first-discovery history has no measured change yet. An
        // interrupted read is different: it retains its last valid summary.
        guard summary.opening == nil else { return nil }
        return BalanceDayChange(opening: portfolio.totalFiat, current: portfolio.totalFiat)
    }

    /// Additional period observations are scoped to the current unlocked wallet.
    /// The caller owns cancellation and reports read failures at its UI boundary.
    func observeBalancePeriod(_ period: BalanceHistoryPeriod, at date: Date) async throws -> AsyncThrowingStream<BalanceDaySummary, Error> {
        guard isUnlocked, !resetting, !changingWallet, let portfolio else { throw CancellationError() }
        let token = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard token == generation, isUnlocked, self.portfolio?.wallet.id == portfolio.wallet.id,
              self.portfolio?.currency == portfolio.currency else { throw CancellationError() }
        return database.observeBalanceDay(walletID: portfolio.wallet.id, currency: portfolio.currency,
            interval: period.interval(containing: date))
    }

    func observeBalanceChart(_ period: BalanceHistoryPeriod, at date: Date) async throws -> AsyncThrowingStream<BalanceChartHistory, Error> {
        guard isUnlocked, !resetting, !changingWallet, let portfolio else { throw CancellationError() }
        let token = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard token == generation, isUnlocked, self.portfolio?.wallet.id == portfolio.wallet.id,
              self.portfolio?.currency == portfolio.currency else { throw CancellationError() }
        return database.observeBalanceChartHistory(walletID: portfolio.wallet.id, currency: portfolio.currency,
            interval: period.interval(containing: date), homeScope: true)
    }

    /// Resume/re-scope only when needed. Navigation never clears display data.
    func refreshBalanceDay() async {
        guard isUnlocked, !resetting, !changingWallet, let portfolio else { return }
        let token = generation
        await OathDiagnostics.$operationID.withValue(UUID()) {
            do {
                let database = try await vault.database()
                guard token == generation, isUnlocked, self.portfolio?.wallet.id == portfolio.wallet.id,
                      self.portfolio?.currency == portfolio.currency else { return }
                observeBalanceDay(database: database, walletID: portfolio.wallet.id,
                    currency: portfolio.currency, interval: BalanceDaySummary.interval(containing: Date()), token: token)
            } catch is CancellationError { } // Expected scene or wallet teardown.
            catch { OathDiagnostics.record(error, component: "balance_history", operation: "resume_day") }
        }
    }

    private func stopBalanceDayObservation() {
        balanceDayObservation?.cancel(); balanceDayObservation = nil
        balanceDayScope = nil
    }

    private func observeBalanceDay(database: OathDatabase, walletID: String, currency: String,
                                   interval: DateInterval, token: UUID) {
        let scope = BalanceDayScope(walletID: walletID, currency: currency, interval: interval)
        guard balanceDayScope != scope || balanceDayObservation == nil else { return }
        stopBalanceDayObservation()
        balanceDayScope = scope
        balanceDayObservation = Task { [weak self] in
            await OathDiagnostics.$operationID.withValue(UUID()) {
                do {
                    for try await summary in database.observeBalanceDay(walletID: walletID, currency: currency, interval: interval) {
                        guard !Task.isCancelled, let self, token == self.generation, self.isUnlocked,
                              self.balanceDayScope == scope, self.portfolio?.wallet.id == walletID,
                              self.portfolio?.currency == currency else { return }
                        self.balanceDaySummary = summary
                    }
                } catch is CancellationError { } // Expected lock, wallet change or day rollover.
                catch { OathDiagnostics.record(error, component: "balance_history", operation: "observe_day") }
                if let self, token == self.generation, self.balanceDayScope == scope, !Task.isCancelled {
                    self.balanceDayObservation = nil
                }
            }
        }
    }

    func refreshBitcoin() async throws {
        guard case .home(let current) = state else { return }
        let token = generation
        let ids = Set(current.addresses.filter { UTXONetwork(rawValue: $0.chain.id) != nil }.compactMap(\.accountID))
        guard !ids.isEmpty else { return }
        activeBitcoinRefreshes += 1
        defer { if token == generation { activeBitcoinRefreshes -= 1 } }
        do {
            async let quote: Void = refreshBitcoinPrice()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for id in ids { group.addTask { [vault] in try await OathBitcoinSync.shared.refresh(accountID: id, vault: vault) } }
                try await group.waitForAll()
            }
            await quote
            guard token == generation else { return }
            bitcoinRefreshFailed = false; bitcoinRevision += 1
        } catch is CancellationError {
            // A wallet reset can cancel the ledger write before scene teardown.
            throw CancellationError()
        } catch { OathDiagnostics.record(error);
            guard token == generation, !Task.isCancelled else { return }
            bitcoinRefreshFailed = true; bitcoinRevision += 1
            throw error
        }
    }

    private func refreshBitcoinResult() async -> Result<Void, Error> {
        do { try await refreshBitcoin(); return .success(()) } catch { OathDiagnostics.record(error); return .failure(error) }
    }
    private func refreshAnkrResult() async -> Result<Void, Error> {
        do { try await refreshAnkr(); return .success(()) } catch { OathDiagnostics.record(error); return .failure(error) }
    }
    func refreshAnkr() async throws {
        guard case .home(let current) = state,
              current.addresses.contains(where: { AnkrSynchronizer.supports(networkID: $0.chain.id) || IndexedEVMChain(rawValue: $0.chain.id) != nil || $0.chain == .cronos || $0.chain == .story || $0.chain == .solana || $0.chain == .tron || $0.chain == .ton || $0.chain == .aptos || $0.chain == .sui || $0.chain == .thorchain || $0.chain == .near || $0.chain == .xrpl || $0.chain == .stellar || $0.chain == .polkadot || $0.chain == .robinhood || $0.chain == .arc || $0.chain == .hyperevm || $0.chain == .monad || $0.chain == .unichain || $0.chain == .celo || $0.chain == .chiliz || $0.chain == .filecoin || $0.chain == .sei || $0.chain == .zerog || $0.chain == .iotex }) else { return }
        let token = generation
        do {
            let database = try await vault.database()
            try await database.checkStorageForRefresh()
            let accountIDs = Set(current.addresses.compactMap(\.accountID))
            let evmAccountIDs = Set(current.addresses.filter { AnkrSynchronizer.supports(networkID: $0.chain.id) }.compactMap(\.accountID))
            let cronosAccountIDs = Set(current.addresses.filter { $0.chain == .cronos }.compactMap(\.accountID))
            // Ankr inventories can omit unfunded native coins or their prices.
            // Fetch their public quotes independently, including Telos/X Layer,
            // on both initial Home load and pull-to-refresh. A ledger failure
            // must not cancel otherwise usable market prices.
            async let tokenQuotes: Void = refreshPortfolioTokenQuotes(walletID: current.id.uuidString, accountIDs: accountIDs)
            async let nativeQuotes: Void = refreshAnkrNativeQuotes(networkIDs: current.addresses.map { $0.chain.id })
            async let cronos: Result<Void, Error> = refreshCronosResult(walletID: current.id.uuidString, accountIDs: cronosAccountIDs)
            async let solana: Result<Void, Error> = refreshSolanaResult()
            async let evm: Result<Void, Error> = refreshEVMResult(walletID: current.id.uuidString, accountIDs: evmAccountIDs)
            async let tron: Result<Void, Error> = refreshTronResult()
            async let ton: Result<Void, Error> = refreshTonResult()
            async let aptos: Result<Void, Error> = refreshAptosResult()
            async let sui: Result<Void, Error> = refreshSuiResult()
            async let thorchain: Result<Void, Error> = refreshThorchainResult()
            async let near: Result<Void, Error> = refreshNearResult()
            async let xrpl: Result<Void, Error> = refreshXrplResult()
            async let polkadot: Result<Void, Error> = refreshPolkadotResult()
            async let stellar: Result<Void, Error> = refreshStellarResult()
            async let robinhood: Result<Void, Error> = refreshRobinhoodResult()
            async let monad: Result<Void, Error> = refreshIndexedEVMResult(.monad)
            async let chiliz: Result<Void, Error> = refreshIndexedEVMResult(.chiliz)
            async let filecoin: Result<Void, Error> = refreshIndexedEVMResult(.filecoin)
            async let iotex: Result<Void, Error> = refreshIndexedEVMResult(.iotex)
            async let plasma = refreshIndexedEVMResult(.plasma)
            async let worldchain = refreshIndexedEVMResult(.worldchain)
            async let elysium = refreshIndexedEVMResult(.elysium)
            async let story: Result<Void, Error> = refreshIndexedEVMResult(.story)
            async let zerog: Result<Void, Error> = refreshIndexedEVMResult(.zerog)
            async let sei: Result<Void, Error> = refreshIndexedEVMResult(.sei)
            async let celo: Result<Void, Error> = refreshIndexedEVMResult(.celo)
            async let unichain: Result<Void, Error> = refreshIndexedEVMResult(.unichain)
            async let hyperevm: Result<Void, Error> = refreshHyperEVMResult()
            async let arc: Result<Void, Error> = refreshArcResult()
            let results = await (solana, evm, tron, ton, aptos, sui, near, xrpl, stellar, robinhood, arc, hyperevm, monad, unichain, thorchain, celo, chiliz, polkadot, filecoin, sei, zerog, iotex, story)
            let newMainnets = await [plasma, worldchain, elysium]
            let cronosResult = await cronos
            await nativeQuotes
            await tokenQuotes
            guard token == generation, !Task.isCancelled else { throw CancellationError() }
            // Include tokens discovered by this inventory. Existing quotes reuse
            // their short cache; this never delays committed balance observation.
            await refreshPortfolioTokenQuotes(walletID: current.id.uuidString, accountIDs: accountIDs)
            guard token == generation, !Task.isCancelled else { throw CancellationError() }
            // All chains have finished before propagating an original failure.
            // Successful chains keep their committed state even when another fails.
            for result in [results.0, results.1, results.2, results.3, results.4, results.5, results.6, results.7, results.8, results.9, results.10, results.11, results.12, results.13, results.14, results.15, results.16, results.17, results.18, results.19, results.20, results.21, results.22] { try result.get() }
            for result in newMainnets { try result.get() }
            try cronosResult.get()
            ankrRefreshFailed = false; ankrRevision += 1
        } catch {
            // Keep a failure/partial refresh visible, but carry its existing
            // diagnostic ownership through Result, automatic and pull-to-refresh
            // callers. Unmarked failures get one report at this boundary.
            let reported = OathDiagnostics.recordedForPropagation(error)
            guard token == generation, !Task.isCancelled else { return }
            ankrRefreshFailed = true; ankrRevision += 1
            throw reported
        }
    }

    private func refreshCronosResult(walletID: String, accountIDs: Set<String>) async -> Result<Void, Error> {
        do {
            try await OathAnkrSync.shared.refreshCronos(walletID: walletID, accountIDs: accountIDs)
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "cronos"]))
        }
    }

    func refreshCronos() async throws {
        guard OathImportChain.cronos.isEnabled else { return }
        guard case .home(let current) = state, isUnlocked,
              current.addresses.contains(where: { $0.chain == .cronos }) else { return }
        let token = generation
        try await OathAnkrSync.shared.refreshCronos(walletID: current.id.uuidString, accountIDs: Set(current.addresses.filter { $0.chain == .cronos }.compactMap(\.accountID)))
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }

    private func refreshEVMResult(walletID: String, accountIDs: Set<String>) async -> Result<Void, Error> {
        do { try await OathAnkrSync.shared.refresh(walletID: walletID, accountIDs: accountIDs); return .success(()) }
        catch {
            // Preserve failure and partial-balance UI state. The refreshAnkr,
            // Result and automatic-refresh callers must not log this again.
            return .failure(OathDiagnostics.recordedForPropagation(error))
        }
    }
    private func refreshPortfolioTokenQuotes(walletID: String, accountIDs: Set<String>) async {
        guard !Task.isCancelled else { return }
        await OathDiagnostics.attempt("portfolio_token_quotes") {
            let service = try await OathMarketEnvironment.shared.service()
            await service.refreshTokenQuotes(walletID: walletID, accountIDs: accountIDs)
        }
    }

    private func refreshAnkrNativeQuotes(networkIDs: [String]) async {
        let networks = networkIDs.filter { AnkrSynchronizer.supports(networkID: $0) }
        guard !networks.isEmpty, !Task.isCancelled else { return }
        await OathDiagnostics.attempt("refresh_native_quotes") {
            let service = try await OathMarketEnvironment.shared.service()
            await service.refreshNativeQuotes(networkIDs: networks)
        }
    }
    private func refreshSolanaResult() async -> Result<Void, Error> {
        do {
            try await refreshSolana()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "solana"]))
        }
    }
    private func refreshTronResult() async -> Result<Void, Error> {
        do {
            try await refreshTron()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "tron"]))
        }
    }
    func refreshTron() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .tron }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshTron(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshTonResult() async -> Result<Void, Error> {
        do {
            try await refreshTon()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "ton"]))
        }
    }
    func refreshTon() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .ton }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshTon(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshAptosResult() async -> Result<Void, Error> {
        do {
            try await refreshAptos()
            return .success(())
        } catch {
            // AptosSynchronizer records incomplete inventory at the account refresh.
            if (error as? AptosError) != .incomplete { OathDiagnostics.record(error) }
            return .failure(error)
        }
    }
    func refreshAptos() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .aptos }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshAptos(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshSuiResult() async -> Result<Void, Error> {
        do {
            try await refreshSui()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "sui"]))
        }
    }
    func refreshSui() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .sui }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshSui(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshThorchainResult() async -> Result<Void, Error> {
        do {
            try await refreshThorchain()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "thorchain"]))
        }
    }
    func refreshThorchain() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .thorchain }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshThorchain(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshNearResult() async -> Result<Void, Error> {
        do {
            try await refreshNear()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "near"]))
        }
    }
    func refreshNear() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .near }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshNear(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshXrplResult() async -> Result<Void, Error> {
        do {
            try await refreshXrpl()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "xrpl"]))
        }
    }
    func refreshXrpl() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .xrpl }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshXrpl(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshPolkadotResult() async -> Result<Void, Error> {
        do {
            try await refreshPolkadot()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "polkadot"]))
        }
    }
    func refreshPolkadot() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .polkadot }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshPolkadot(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshStellarResult() async -> Result<Void, Error> {
        do {
            try await refreshStellar()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "stellar"]))
        }
    }
    func refreshStellar() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .stellar }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshStellar(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshIndexedEVMResult(_ chain: IndexedEVMChain) async -> Result<Void, Error> {
        do {
            try await refreshIndexedEVM(chain)
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": chain.rawValue]))
        }
    }
    func refreshIndexedEVM(_ chain: IndexedEVMChain) async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain.id == chain.rawValue }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshIndexedEVM(accountID: id, chain: chain) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshHyperEVMResult() async -> Result<Void, Error> {
        do {
            try await refreshHyperEVM()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "hyperevm"]))
        }
    }
    func refreshHyperEVM() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .hyperevm }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshHyperEVM(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshRobinhoodResult() async -> Result<Void, Error> {
        do {
            try await refreshRobinhood()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "robinhood"]))
        }
    }
    func refreshRobinhood() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .robinhood }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshRobinhood(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    private func refreshArcResult() async -> Result<Void, Error> {
        do {
            try await refreshArc()
            return .success(())
        } catch {
            return .failure(OathDiagnostics.recordedForPropagation(error, context: ["chain": "arc"]))
        }
    }
    func refreshArc() async throws {
        guard case .home(let current) = state, isUnlocked else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .arc }.compactMap(\.accountID)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshArc(accountID: id) } }
            try await group.waitForAll()
        }
        guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
    }
    func solanaReceivePathChanged() {
        solanaWork?.cancel()
        solanaWork = Task { [weak self] in await OathDiagnostics.attempt("refresh_solana") { try await self?.refreshSolana() } }
    }
    func refreshSolana() async throws {
        guard case .home(let current) = state else { return }
        let token = generation
        let ids = current.addresses.filter { $0.chain == .solana }.compactMap(\.accountID)
        // Register both public derivations before the synchronizer resolves
        // the active address, including legacy Trust-default wallets.
        for id in ids {
            _ = try await vault.solanaReceiveState(accountID: id)
            guard token == generation, isUnlocked, !Task.isCancelled else { throw CancellationError() }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { try await OathAnkrSync.shared.refreshSolana(accountID: id) } }
            try await group.waitForAll()
        }
    }

    private func refreshBitcoinPrice() async {
        let networks = Set(displayedProfile?.addresses.filter { UTXONetwork(rawValue: $0.chain.id) != nil }.map { $0.chain.id } ?? [])
        await withTaskGroup(of: Void.self) { group in
            for network in networks {
                group.addTask {
                    do {
                        let service = try await OathMarketEnvironment.shared.service()
                        _ = try await service.quote(for: MarketAsset(id: network + ":native", networkID: network, reference: "native", decimals: 8))
                    } catch { OathDiagnostics.record(error); /* Keep the cached USD quote on pricing failures. */ }
                }
            }
        }
    }

    func toggleBalancesHidden() async throws {
        guard case .home = state else { throw OathWalletError.locked }
        let database = try await vault.database()
        try await database.toggleBalanceVisibility()
    }

    func loadMultisigNoticeState(walletID: UUID) async throws -> MultisigNoticeState {
        if let cached = multisigNoticeStates[walletID] { return cached }
        let token = generation
        let database = try await vault.database()
        let state = try await database.multisigNoticeState(walletID: walletID.uuidString)
        try Task.checkCancellation()
        guard token == generation, !resetting else { throw CancellationError() }
        if wallets.contains(where: { $0.id == walletID.uuidString }) {
            // A concurrent acknowledgement wins over this older read.
            if let cached = multisigNoticeStates[walletID] { return cached }
            multisigNoticeStates[walletID] = state
        }
        return state
    }

    func checkStablecoinRestrictions(walletID: UUID, accounts: [StablecoinRestrictionAccount]) async {
        let token = generation
        await OathDiagnostics.$operationID.withValue(UUID()) {
            do {
                let database = try await vault.database()
                guard token == generation, !resetting else { return }
                // Even provider-file decoding stays off the UI actor.
                let checker = await Task.detached(priority: .utility) {
                    OathDiagnostics.$operationID.withValue(UUID()) {
                        OathTokenRPCConfiguration.bundled().makeStablecoinRestrictionCheck()
                    }
                }.value
                guard token == generation, !resetting else { return }
                // A utility task owns the scan after launch. Cancellation of a
                // SwiftUI .task cannot lose a finding or trigger a second probe.
                await StablecoinSecurityScan.shared.run(database: database, walletID: walletID.uuidString, accounts: accounts, checker: checker)
                let saved = try await database.stablecoinSecurityState(walletID: walletID.uuidString)
                guard token == generation, !resetting, wallets.contains(where: { $0.id == walletID.uuidString }) else { return }
                // Do not overwrite a concurrent Got it with an older read.
                if stablecoinSecurityStates[walletID]?.acknowledged != true { stablecoinSecurityStates[walletID] = saved }
            } catch is CancellationError { /* Lock/reset teardown is expected. */ }
            catch {
                if (error as? StoreError) != .missingRecord {
                    OathDiagnostics.record(error, component: "stablecoin_security", operation: "load_wallet_findings")
                }
            }
        }
    }

    func acknowledgeStablecoinSecurity(walletID: UUID) async throws {
        guard isUnlocked, !changingWallet, !resetting, displayedProfile?.id == walletID else { throw CancellationError() }
        let token = generation
        let database = try await vault.database()
        guard token == generation, isUnlocked, !changingWallet, !resetting, displayedProfile?.id == walletID else { throw CancellationError() }
        try await database.acknowledgeStablecoinSecurity(walletID: walletID.uuidString)
        let saved = try await database.stablecoinSecurityState(walletID: walletID.uuidString)
        if token == generation, !resetting { stablecoinSecurityStates[walletID] = saved }
    }

    func acknowledgeMultisigNotice(walletID: UUID) async throws {
        guard isUnlocked, !changingWallet, !resetting, displayedProfile?.id == walletID else {
            throw CancellationError()
        }
        let token = generation
        let database = try await vault.database()
        guard token == generation, isUnlocked, !changingWallet, !resetting, displayedProfile?.id == walletID else {
            throw CancellationError()
        }
        let saved = try await database.acknowledgeMultisigNotice(walletID: walletID.uuidString)
        if token == generation, !resetting, wallets.contains(where: { $0.id == walletID.uuidString }) {
            multisigNoticeStates[walletID] = saved
        }
    }

    func assetFilterEditor(walletID: String, currency: String, selection: PortfolioFilter) -> OathAssetFilterModel {
        if let cached = assetFilterEditorState, cached.walletID == walletID { return cached.model }
        assetFilterEditorState?.model.cancel()
        let token = generation
        let model = OathAssetFilterModel(selection: selection, currency: currency) { [weak self] value in
            guard let self, self.generation == token, self.isUnlocked,
                  !self.changingWallet, !self.resetting, self.displayedProfile?.id.uuidString == walletID else {
                throw CancellationError()
            }
            try await self.saveAssetFilters(value, walletID: walletID)
        }
        assetFilterEditorState = (walletID, model)
        return model
    }

    private func saveAssetFilters(_ selection: PortfolioFilter, walletID: String) async throws {
        guard isUnlocked, !changingWallet, !resetting, displayedProfile?.id.uuidString == walletID else {
            throw OathWalletError.locked
        }
        let token = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard token == generation, isUnlocked else { throw CancellationError() }
        let previous = try await database.portfolioFilter(walletID: walletID)
        try Task.checkCancellation()
        guard token == generation, isUnlocked, !changingWallet, !resetting,
              displayedProfile?.id.uuidString == walletID else { throw CancellationError() }
        try await database.savePortfolioFilter(selection, walletID: walletID)
        let snapshot = try await database.homeSnapshot(walletID: walletID, currency: portfolio?.currency ?? "USD")
        try Task.checkCancellation()
        guard token == generation, isUnlocked, !changingWallet, !resetting,
              displayedProfile?.id.uuidString == walletID else { throw CancellationError() }
        portfolio = snapshot
        if previous.hidesUnverifiedTokens && !selection.hidesUnverifiedTokens {
            assetFilterWork?.cancel()
            assetFilterWork = Task {
                await OathDiagnostics.attempt("refresh_unfiltered_balances") {
                    try await OathAnkrSync.shared.refreshBalances(walletID: walletID, accountIDs: Set(portfolio?.accounts.map(\.id) ?? []))
                }
            }
        }
    }

    /// Visibility never removes balances, history or signing accounts. A settings
    /// page may edit another wallet without publishing it over the active one.
    func setAssetHidden(_ hidden: Bool, assetID: String, walletID: String) async throws {
        guard isUnlocked, !changingWallet, !resetting else { throw CancellationError() }
        let request = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard request == generation, isUnlocked, !resetting else { throw CancellationError() }
        try await database.setAssetHidden(hidden, assetID: assetID, walletID: walletID)
        guard portfolio?.wallet.id == walletID else { return }
        let snapshot = try await database.homeSnapshot(walletID: walletID, currency: portfolio?.currency ?? "USD")
        guard request == generation, isUnlocked, portfolio?.wallet.id == walletID else { throw CancellationError() }
        portfolio = snapshot
    }

    func setManagedTokenEnabled(_ enabled: Bool, row: OathManagedTokenRow, walletID: String) async throws {
        let ticket = generation
        func check() throws {
            try Task.checkCancellation()
            guard ticket == generation, isUnlocked, !changingWallet, !resetting,
                  wallets.contains(where: { $0.id == walletID && $0.deletedAt == nil }) else { throw CancellationError() }
        }
        try check()
        let database = try await vault.database()
        let managed = try await database.managedAssets(walletID: walletID, currency: portfolio?.currency ?? "USD")
        try check()
        let cached = try await database.asset(networkID: row.networkID, reference: row.reference)
        try check()
        if let cached, let decimals = row.decimals, cached.decimals != decimals {
            throw StoreError.conflictingIdentity
        }
        // Metadata is shared across wallets. A validated stored identity can be
        // tracked offline even when this wallet has never held that token.
        let existing = cached
        var enabledAsset: AssetRecord?
        if let existing {
            if enabled {
                enabledAsset = try await database.enableManagedToken(existing, walletID: walletID)
            } else {
                try await database.setAssetHidden(!enabled, assetID: existing.id, walletID: walletID)
            }
        } else {
            guard enabled, let token = row.token,
                  managed.networks.contains(where: { $0.id == token.network.id }),
                  try TokenDiscoveryNetworks.canonical(token.reference, network: token.network.id) == token.reference else {
                throw StoreError.conflictingIdentity
            }
            let owner = managed.holdings.first { $0.networkID == token.network.id }?.address
            let resolved = try await OathTokenService.shared.resolveForAdding(token, owner: owner)
            guard let decimals = resolved.decimals else { throw OathTokenLookupError.metadataUnavailable }
            try check()
            enabledAsset = try await database.enableManagedToken(.init(id: resolved.id, networkID: resolved.network.id,
                reference: resolved.reference, name: resolved.name, symbol: resolved.symbol, decimals: decimals,
                logo: resolved.logoURL?.absoluteString), walletID: walletID)
        }
        try check()
        // Settings can manage an inactive wallet. Its observer owns the update;
        // never replace the active portfolio or refresh using another wallet's accounts.
        guard portfolio?.wallet.id == walletID else { return }
        // The write succeeded. A presentation read failure must not roll back a
        // committed switch; the independent database observer can still recover.
        if let snapshot = await OathDiagnostics.attempt("managed_token_snapshot", body: {
            try await database.homeSnapshot(walletID: walletID, currency: self.portfolio?.currency ?? "USD")
        }) {
            try check()
            portfolio = snapshot
        }
        if let asset = enabledAsset {
            queueManagedTokenRefresh(asset, walletID: walletID, ticket: ticket)
        }
    }

    private func queueManagedTokenRefresh(_ asset: AssetRecord, walletID: String, ticket: UUID) {
        managedTokenRefreshes.enqueue("price:" + asset.id) { [weak self] in
            guard let self, self.generation == ticket, self.isUnlocked else { return }
            await OathDiagnostics.$chain.withValue(asset.networkID) {
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    do {
                        let service = try await OathMarketEnvironment.shared.service()
                        _ = try await service.quote(for: .init(id: asset.id, networkID: asset.networkID,
                            reference: asset.reference, decimals: asset.decimals))
                    } catch is CancellationError { }
                    catch {
                        if error as? MarketDataError != .notListed {
                            OathDiagnostics.record(error, component: "manage_tokens", operation: "price")
                        }
                    }
                }
            }
        }
        let accounts = portfolio?.accounts.filter { $0.networkID == asset.networkID } ?? []
        managedTokenRefreshes.enqueue("balance:" + walletID + ":" + asset.networkID) { [weak self] in
            guard let self, self.generation == ticket, self.isUnlocked else { return }
            await OathDiagnostics.$chain.withValue(asset.networkID) {
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    do {
                        if asset.networkID == "cronos" {
                            try await OathAnkrSync.shared.refreshCronos(walletID: walletID, accountIDs: Set(accounts.map(\.id)))
                        } else if AnkrSynchronizer.supports(networkID: asset.networkID) {
                            try await OathAnkrSync.shared.refreshBalances(walletID: walletID, accountIDs: Set(accounts.map(\.id)), networkIDs: [asset.networkID])
                        } else {
                            for account in accounts {
                                try Task.checkCancellation()
                                do { try await self.refreshManagedAccount(account) }
                                catch is CancellationError { throw CancellationError() }
                                catch { OathDiagnostics.record(error, component: "manage_tokens", operation: "balance_account") }
                            }
                        }
                    } catch is CancellationError { }
                    catch { OathDiagnostics.record(error, component: "manage_tokens", operation: "balance") }
                }
            }
        }
    }

    private func refreshManagedAccount(_ account: AccountRecord) async throws {
        let sync = OathAnkrSync.shared
        switch account.networkID {
        case "solana": try await sync.refreshSolana(accountID: account.id)
        case "tron": try await sync.refreshTron(accountID: account.id)
        case "ton": try await sync.refreshTon(accountID: account.id)
        case "aptos": try await sync.refreshAptos(accountID: account.id)
        case "sui": try await sync.refreshSui(accountID: account.id)
        case "thorchain": try await sync.refreshThorchain(accountID: account.id)
        case "near": try await sync.refreshNear(accountID: account.id)
        case "xrpl": try await sync.refreshXrpl(accountID: account.id)
        case "polkadot": try await sync.refreshPolkadot(accountID: account.id)
        case "stellar": try await sync.refreshStellar(accountID: account.id)
        case "arc": try await sync.refreshArc(accountID: account.id)
        case "hyperevm": try await sync.refreshHyperEVM(accountID: account.id)
        case "robinhood": try await sync.refreshRobinhood(accountID: account.id)
        default:
            guard let chain = IndexedEVMChain(rawValue: account.networkID) else { throw StoreError.invalidValue("network") }
            try await sync.refreshIndexedEVM(accountID: account.id, chain: chain)
        }
    }

    @discardableResult
    func addToken(_ token: OathTokenDefinition, walletID: String, showOnHome: Bool = false) async throws -> WalletSnapshot {
        guard token.network.chain.isEnabled, isUnlocked, !changingWallet, !resetting, displayedProfile?.id.uuidString == walletID else {
            throw OathWalletError.locked
        }
        let request = generation
        func checkWallet() throws {
            try Task.checkCancellation()
            guard request == generation, isUnlocked, !changingWallet, !resetting,
                  displayedProfile?.id.uuidString == walletID else { throw CancellationError() }
        }
        let reference = token.isNativeRepresentation ? "native" : token.reference
        guard try TokenDiscoveryNetworks.canonical(token.reference, network: token.network.id) == reference else {
            throw OathTokenLookupError.invalidAddress
        }
        let database = try await vault.database()
        try checkWallet()
        var record: AssetRecord
        if showOnHome, let saved = try await database.asset(networkID: token.network.id, reference: reference) {
            if let decimals = token.decimals, decimals != saved.decimals { throw StoreError.conflictingIdentity }
            record = saved
        } else {
            let owner = portfolio?.accounts.first { $0.networkID == token.network.id }?.address
            let resolved = try await OathDiagnostics.withChain(token.network.id) {
                try await OathTokenService.shared.resolveForAdding(token, owner: owner)
            }
            guard let decimals = resolved.decimals else { throw OathTokenLookupError.metadataUnavailable }
            record = AssetRecord(id: resolved.id, networkID: resolved.network.id, reference: reference,
                name: resolved.name, symbol: resolved.symbol,
                decimals: resolved.isNativeRepresentation ? resolved.network.chain.nativeDecimals : decimals,
                logo: resolved.logoURL?.absoluteString)
        }
        try checkWallet()
        if showOnHome {
            record = try await database.enableManagedToken(record, walletID: walletID, showOnHome: true)
        } else if !token.isNativeRepresentation {
            record = try await database.trackAsset(record, walletID: walletID)
        }
        let snapshot = try await database.homeSnapshot(walletID: walletID, currency: portfolio?.currency ?? "USD")
        try checkWallet()
        portfolio = snapshot
        if showOnHome {
            queueManagedTokenRefresh(record, walletID: walletID, ticket: request)
            return snapshot
        }
        // Adding a token publishes immediately. Resolve its public price without
        // waiting for a balance refresh or requiring the user to open details.
        // The shared service coalesces detail/other callers and publishes to the
        // same price table observed by Home. No wallet identity enters a request.
        let asset = MarketAsset(id: record.id, networkID: record.networkID, reference: record.reference, decimals: record.decimals)
        addedTokenPriceWork?.cancel()
        addedTokenPriceWork = Task {
            async let balanceRefresh: Void? = OathDiagnostics.attempt("added_cronos_balance") {
                if asset.networkID == "cronos" { try await OathAnkrSync.shared.refreshCronos(walletID: walletID, accountIDs: Set(snapshot.accounts.map(\.id))) }
            }
            await OathDiagnostics.$chain.withValue(asset.networkID) {
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    do {
                        let service = try await OathMarketEnvironment.shared.service()
                        _ = try await service.quote(for: asset)
                    } catch {
                        // A valid token need not have a public trading market.
                        if error as? MarketDataError != .notListed {
                            OathDiagnostics.record(error, component: "market_price", operation: "added_token_quote")
                        }
                    }
                }
            }
            _ = await balanceRefresh
        }
        return snapshot
    }

    func walletName(_ wallet: WalletRecord?, strings: OathLocalizer) -> String {
        OathWalletNaming.displayName(wallet, strings: strings)
    }

    func selectWallet(_ id: UUID) async throws {
        try await selectWalletAccount(id, path: nil)
    }

    func selectWalletAccount(_ id: UUID, path: String?) async throws {
        try await selectWalletAccount(id, selection: path.map { .init(family: .evm, path: $0) })
    }

    func selectWalletAccount(_ id: UUID, selection: HomeAccountSelection?) async throws {
        guard isUnlocked else { throw OathWalletError.locked }
        guard displayedProfile?.id != id || portfolio?.selectedAccount != selection else { return }
        _ = try await changeWallet { vault in
            let database = try await vault.database()
            try await database.setHomeAccount(walletID: id.uuidString, selection: selection)
            return try await vault.selectWallet(id)
        }
        OathHaptics.shared.play(.selection)
    }

    func reorderWallets(_ ids: [String]) async throws {
        guard isUnlocked, !changingWallet, Set(ids) == Set(wallets.map(\.id)) else { throw OathWalletError.locked }
        let token = generation
        let database = try await vault.database()
        guard token == generation, isUnlocked else { throw CancellationError() }
        try await database.reorderWallets(ids)
        guard token == generation, isUnlocked else { throw CancellationError() }
        let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        wallets.sort { positions[$0.id, default: 0] < positions[$1.id, default: 0] }
        OathHaptics.shared.play(.selection)
    }

    func removeWallets(_ action: OathWalletRemovalAction, authorization: UUID) async throws {
        if action.resetsApp {
            try await performReset { [vault] in
                try await vault.beginReset(removing: action, authorization: authorization)
            }
            return
        }
        let token = generation
        let database = try await vault.database()
        try await database.validateWalletRemoval(action.ids)
        guard token == generation, isUnlocked else { throw CancellationError() }
        // The vault repeats validation before committing; preflight avoids a
        // Home teardown for the ordinary pending-transaction rejection.
        _ = try await changeWallet { try await $0.removeWallets(action, authorization: authorization) }
        OathHaptics.shared.play(.success)
    }

    func recoverDeletedWallets(_ ids: Set<String>) async throws {
        _ = try await changeWallet { try await $0.recoverDeletedWallets(ids) }
        OathHaptics.shared.play(.success)
    }

    private func scheduleDeletionCleanup() {
        deletionTimer?.cancel()
        guard let oldest = recentlyDeletedWallets.compactMap(\.deletedAt).min() else { return }
        let delay = max(1, oldest + OathVaultContents.retention - Date.now.timeIntervalSince1970)
        deletionTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.deletionTimer = nil
            await self?.purgeExpiredWallets()
        }
    }

    func purgeExpiredWallets() async {
        guard isUnlocked, !changingWallet,
              recentlyDeletedWallets.contains(where: {
                  $0.deletedAt.map { Date.now.timeIntervalSince1970 - $0 >= OathVaultContents.retention } == true
              }) else { return }
        do { _ = try await changeWallet { try await $0.maintainDeletedWallets() } }
        catch { OathDiagnostics.record(error); if isUnlocked { notice = .walletChangeFailed } }
    }

    func renameWallet(_ id: String, name: String) async throws {
        guard isUnlocked else { throw OathWalletError.locked }
        guard !changingWallet else { throw OathWalletError.unavailable }
        guard wallets.contains(where: { $0.id == id }) else { throw StoreError.missingRecord }
        let token = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard token == generation, isUnlocked else { throw CancellationError() }
        // GRDB commits on its writer queue. Existing observations refresh the
        // list and selected portfolio; a rename never switches wallets or keys.
        try await database.renameWallet(id, name: name)
        guard token == generation, isUnlocked else { throw CancellationError() }
        OathHaptics.shared.play(.success)
    }

    func restoreWallet(_ restoration: OathRestoredWallet) async throws {
        _ = try await changeWallet { try await $0.restoreWallet(restoration) }
        OathHaptics.shared.play(.success)
    }

    @discardableResult
    func addWallet(requestID: UUID, importing phrase: OathValidatedMnemonic? = nil,
                   privateKey: OathImportedPrivateKey? = nil, multisig: OathMultisigMaterial? = nil) async throws -> String {
        let profile = try await changeWallet { try await $0.addWallet(requestID: requestID, importing: phrase, privateKey: privateKey, multisig: multisig) }
        OathHaptics.shared.play(.success)
        return profile.id.uuidString
    }

    func customizeWallet(_ id: String, name: String, colorHex: String?, keepDefaultName: Bool = false,
                         strings: OathLocalizer = .current) async throws {
        guard isUnlocked else { throw OathWalletError.locked }
        guard !changingWallet else { throw OathWalletError.unavailable }
        guard let wallet = wallets.first(where: { $0.id == id }) else { throw StoreError.missingRecord }
        let token = generation
        let database = try await vault.database()
        try Task.checkCancellation()
        guard token == generation, isUnlocked else { throw CancellationError() }
        let committed = try await database.customizeWallet(id, name: name, colorHex: colorHex, keepDefaultName: keepDefaultName,
                                                           automaticNameWhenEmpty: OathWalletNaming.automaticName(wallet, strings: strings))
        try Task.checkCancellation()
        guard token == generation, isUnlocked,
              let index = wallets.firstIndex(where: { $0.id == id && $0.vaultReference == committed.vaultReference }) else {
            throw CancellationError()
        }
        wallets[index] = committed
        if portfolio?.wallet.id == id { portfolio?.applyCustomization(from: committed) }
        OathHaptics.shared.play(.success)
    }

    @discardableResult
    func addPassphraseWallet(sourceID: String, passphrase: String, requestID: UUID) async throws -> String {
        let profile = try await changeWallet {
            try await $0.addPassphraseWallet(sourceID: sourceID, passphrase: passphrase, requestID: requestID)
        }
        OathHaptics.shared.play(.success)
        return profile.id.uuidString
    }

    func addEVMAccounts(walletID: String, paths: [String]) async throws {
        try await addHDAccounts(walletID: walletID, family: .evm, paths: paths)
    }

    func addHDAccounts(walletID: String, family: HDAccountFamily, paths: [String], discoveryGeneration: UUID? = nil) async throws {
        try await OathDiagnostics.$operationID.withValue(UUID()) {
            try await OathDiagnostics.$chain.withValue(family == .evm ? nil : family.rawValue) {
                _ = try await changeWallet { try await $0.addHDAccounts(walletID: walletID, family: family, paths: paths, discoveryGeneration: discoveryGeneration) }
            }
        }
        OathHaptics.shared.play(.success)
    }

    func importDiscoveredHDAccounts(_ paths: [String], walletID: String, family: HDAccountFamily, generation: UUID) async throws -> Int {
        try Task.checkCancellation()
        let additions = try await vault.newDiscoveredHDPaths(paths, walletID: walletID, family: family, generation: generation)
        guard !additions.isEmpty else { return 0 }
        try await addHDAccounts(walletID: walletID, family: family, paths: additions, discoveryGeneration: generation)
        return additions.count
    }

    func removeHDAccount(walletID: String, selection: HomeAccountSelection, authorization: UUID) async throws {
        try await OathDiagnostics.$operationID.withValue(OathDiagnostics.operationID ?? UUID()) {
            try await OathDiagnostics.$chain.withValue(selection.family == .evm ? nil : selection.family.rawValue) {
                _ = try await changeWallet { try await $0.removeHDAccount(walletID: walletID, selection: selection, authorization: authorization) }
            }
        }
        OathHaptics.shared.play(.success)
    }

    func addSeedPasswordWallet(sourceID: String, password: String, requestID: UUID) async throws -> String {
        let profile = try await changeWallet { vault in
            do { return try await vault.addSeedPasswordWallet(sourceID: sourceID, password: password, requestID: requestID) }
            catch is CancellationError { throw CancellationError() }
            catch let error as OathWalletError {
                // diagnostics: seed-password-propagation; changeWallet reports failures and excludes duplicates.
                throw error
            }
            catch {
                // Cryptographic library errors can contain key expressions; expose only a stable failure code.
                OathDiagnostics.record(DiagnosticFailure("electrum_password_derivation_failed"), component: "wallet", operation: "derive_seed_password", context: ["chain": "bitcoin"])
                throw OathWalletError.unavailable
            }
        }
        OathHaptics.shared.play(.success)
        return profile.id.uuidString
    }

    @discardableResult
    private func changeWallet(_ operation: @escaping @Sendable (OathWalletVault) async throws -> OathWalletProfile) async throws -> OathWalletProfile {
        guard isUnlocked else { throw OathWalletError.locked }
        guard !changingWallet else { throw OathWalletError.unavailable }
        let token = UUID()
        generation = token
        homePortfolio.cancel()
        stopBalanceDayObservation()
        changingWallet = true
        ankrWork?.cancel(); ankrWork = nil
        assetFilterWork?.cancel(); assetFilterWork = nil
        addedTokenPriceWork?.cancel(); addedTokenPriceWork = nil
        tokenSelection.cancel()
        managedTokenOperations.cancel(); managedTokenRefreshes.cancel()
        solanaWork?.cancel(); solanaWork = nil
        homeActivationWork?.cancel(); homeActivationWork = nil
        bitcoinWork?.cancel(); bitcoinWork = nil
        deletionTimer?.cancel(); deletionTimer = nil
        portfolioRefresh.stop()
        balanceSnapshotWork?.cancel(); balanceSnapshotWork = nil
        walletsObservation?.cancel()
        let vault = vault
        let work = Task {
            await OathPostSendBalanceRefresh.shared.pause()
            await OathAnkrSync.shared.cancel()
            await OathBitcoinSync.shared.cancel()
            try Task.checkCancellation()
            return try await operation(vault)
        }
        walletWork = work
        defer {
            if token == generation {
                changingWallet = false; walletWork = nil
            }
        }
        do {
            let profile = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard token == generation else { throw CancellationError() }
            try await openHome(profile, token: token)
            return profile
        } catch {
            // A duplicate wallet is an expected form result; cancellation is navigation control flow.
            if case OathWalletError.duplicatePassphraseWallet = error { }
            else if !(error is CancellationError) { OathDiagnostics.record(error) }
            guard token == generation else { throw CancellationError() }
            // If SQL/presentation failed after a vault commit, reconcile the
            // actual selection. Never display one wallet with another's keys.
            do {
                // Finishing a cancelled editor still needs a fresh snapshot.
                // Do not carry its cancellation into this bounded recovery read
                // or a normal Back action would unnecessarily lock the app.
                try await Task { @MainActor in
                    guard token == self.generation, self.isUnlocked else { throw CancellationError() }
                    try await self.openHome(try await vault.maintainDeletedWallets(), token: token)
                }.value
            }
            catch { OathDiagnostics.record(error); if token == generation { await lock(reason: .automatic) } }
            throw error
        }
    }

    private func openHome(_ profile: OathWalletProfile, token: UUID) async throws {
        guard token == generation else { throw CancellationError() }
        // Unlock/migration has already reconciled the encrypted membership. A
        // credential-anchor profile is not a wallet and must never open Home.
        let emptyWalletReset = try await OathDiagnostics.$operationID.withValue(UUID()) {
            try await vault.beginEmptyWalletResetIfNeeded()
        }
        if emptyWalletReset {
            await continueReset()
            return
        }
        if try await vault.legacyBiometricTransitionRequired() {
            guard token == generation else { throw CancellationError() }
            security = try await vault.securityState()
            legacyPhase = .biometrics
            state = .upgrading
            return
        }
        let security = try await vault.securityState()
        let database = try await vault.database()
        let currency = Locale.autoupdatingCurrent.currency?.identifier ?? "USD"
        let records = try await vault.wallets(includingDeleted: true)
        let active = records.filter { $0.deletedAt == nil }
        if active.contains(where: { $0.id == profile.id.uuidString }) {
            try await database.normalizeHomeAccountSelection(walletID: profile.id.uuidString)
        }
        let snapshot = active.contains(where: { $0.id == profile.id.uuidString })
            ? try await database.homeSnapshot(walletID: profile.id.uuidString, currency: currency) : nil
        if let snapshot { try await prepareHomeDisplay(snapshot, database: database, token: token) }
        guard token == generation else { throw CancellationError() }
        self.security = security
        portfolio = snapshot
        wallets = active
        recentlyDeletedWallets = records.filter { $0.deletedAt != nil }
        if let snapshot {
            publishHome(try OathWalletProfile.stored(snapshot))
            observePortfolio(database: database, walletID: profile.id, token: token, currency: currency)
            observeBalanceDay(database: database, walletID: snapshot.wallet.id, currency: snapshot.currency,
                interval: BalanceDaySummary.interval(containing: Date()), token: token)
        } else {
            homePortfolio.reset(); assetHistoryPages.removeAll(); homeHistory = nil
            stopBalanceDayObservation(); balanceDaySummary = nil
            displayedProfile = nil
            lockReason = .automatic
            state = .home(profile)
        }
        observeWallets(database: database, ids: Set(records.map(\.id)), token: token)
        scheduleDeletionCleanup()
        guard token == generation, isUnlocked else { throw CancellationError() }
        homeActivationWork?.cancel()
        let activation = Task { [weak self] in
            guard let self, self.generation == token, self.isUnlocked, !Task.isCancelled else { return }
            await self.recordBalanceSnapshot(.appOpen, openingHome: true)
            guard self.generation == token, self.isUnlocked, !Task.isCancelled else { return }
            await OathPostSendBalanceRefresh.shared.resume(vault: self.vault)
        }
        homeActivationWork = activation
        bitcoinWork?.cancel()
        bitcoinRefreshFailed = false
        bitcoinWork = Task { [weak self] in
            await activation.value
            guard token == self?.generation, !Task.isCancelled else { return }
            await OathDiagnostics.attempt("refresh_bitcoin") { try await self?.refreshBitcoin() }
        }
        // Home refreshes the selected account. Give newly added or restored
        // siblings their first full receive/change scan without holding up Home.
        bitcoinDiscoveryWork?.cancel()
        let visible = Set(snapshot?.accounts.map(\.id) ?? [])
        let undisplayed = profile.addresses.filter {
            UTXONetwork(rawValue: $0.chain.id) != nil && $0.accountID.map { !visible.contains($0) } == true
        }
        bitcoinDiscoveryWork = Task { [weak self] in
            // Each sibling already races multiple peers. Bound the number of
            // additional scans so a large restore leaves capacity for Home.
            _ = await OathDiagnostics.attempt("discover_hd_accounts") { [weak self] in
                _ = try await BitcoinConcurrent.map(undisplayed, limit: 2) { [weak self] address in
                    await self?.discoverBitcoinAccount(address, database: database, token: token)
                }
            }
        }
        let initialBitcoinWork = bitcoinWork
        ankrWork?.cancel()
        ankrRefreshFailed = false
        ankrWork = Task { [weak self] in
            await activation.value
            guard token == self?.generation, !Task.isCancelled else { return }
            await OathDiagnostics.attempt("refresh_ankr") { try await self?.refreshAnkr() }
            await initialBitcoinWork?.value
            guard let self, token == self.generation, self.isUnlocked, !Task.isCancelled else { return }
            // A missing quote or failed provider must not prevent comparison of
            // the usable total after the first discovery cycle has finished.
            await self.recordBalanceSnapshot(.balanceUpdate, settled: true)
        }
    }

    private func discoverBitcoinAccount(_ address: OathWalletAddress, database: OathDatabase, token: UUID) async {
        guard token == generation, isUnlocked, !Task.isCancelled, let id = address.accountID else { return }
        await OathDiagnostics.$chain.withValue(address.chain.id) {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                // A failed sibling must not prevent discovery of later accounts.
                _ = await OathDiagnostics.attempt("discover_hd_account") {
                    guard try await database.bitcoinState(accountID: id)?.lastSuccess == nil,
                          token == generation, isUnlocked, !Task.isCancelled else { return }
                    try await OathBitcoinSync.shared.refresh(accountID: id, vault: vault)
                }
            }
        }
    }

    private func prepareHomeDisplay(_ snapshot: WalletSnapshot, database: OathDatabase, token: UUID) async throws {
        try await OathDiagnostics.$operationID.withValue(UUID()) {
            try await prepareHomeDisplaySnapshot(snapshot, database: database, token: token)
        }
    }

    private func prepareHomeDisplaySnapshot(_ snapshot: WalletSnapshot, database: OathDatabase, token: UUID) async throws {
        guard token == generation else { throw CancellationError() }
        // Settings and wallet loading run concurrently at cold launch. Resolve
        // the saved app language from this snapshot rather than an unready mirror.
        let preference = snapshot.settings["language"].flatMap(OathLanguagePreference.init(rawValue:)) ?? .system
        let locale = preference.resolve().locale.identifier
        let input = OathHomePortfolioInput(walletID: snapshot.wallet.id, holdings: snapshot.holdings,
            currency: snapshot.currency, total: snapshot.totalFiat,
            filter: snapshot.assetFilter.adjusted(for: snapshot.currency), query: "",
            formattingLocale: locale, sortingLocale: locale, hiddenAssetIDs: snapshot.hiddenAssetIDs)
        // SQL and formatting run on their own executors. No provider request or
        // authentication callback controls the availability of saved rows.
        let day = BalanceDaySummary.interval(containing: Date())
        async let dailySummary = OathDiagnostics.attempt("prepare_balance_day") {
            try await database.balanceDay(walletID: snapshot.wallet.id, currency: snapshot.currency, interval: day)
        }
        let prepared = try await homePortfolio.prepare(input)
        let summary = await dailySummary
        guard token == generation, !Task.isCancelled else { throw CancellationError() }
        try homePortfolio.publish(prepared)
        if homeHistory?.walletID != snapshot.wallet.id || homeHistory?.currency != snapshot.currency {
            assetHistoryPages.removeAll()
            homeHistory = nil
        }
        // Preserve the matching last-known baseline if this best-effort local
        // read fails; never borrow another wallet/currency/day's comparison.
        if let summary { balanceDaySummary = summary }
        else if balanceDaySummary?.walletID != snapshot.wallet.id || balanceDaySummary?.currency != snapshot.currency
            || balanceDaySummary?.interval != day { balanceDaySummary = nil }
    }

    func historyPage(for asset: OathHomeHistorySnapshot.Asset?, walletID: String, currency: String) -> OathHomeHistorySnapshot? {
        guard isUnlocked, !changingWallet, !resetting, portfolioContext?.wallet.id == walletID,
              portfolioContext?.currency == currency else { return nil }
        let path = selectedHomeAccount?.identity
        if let asset, let page = assetHistoryPages.last(where: {
            $0.asset == asset && $0.walletID == walletID && $0.currency == currency && $0.accountPath == path
        }) { return page }
        guard let homeHistory, homeHistory.walletID == walletID, homeHistory.currency == currency,
              homeHistory.accountPath == path else { return nil }
        if let asset { return homeHistory.preview(for: asset) }
        return homeHistory
    }

    func rememberHomeHistory(_ page: OathHomeHistorySnapshot) {
        guard isUnlocked, !changingWallet, !resetting, portfolio?.wallet.id == page.walletID,
              portfolio?.currency == page.currency, portfolio?.selectedAccountIdentity == page.accountPath else { return }
        if let asset = page.asset {
            assetHistoryPages.removeAll { $0.asset == asset }
            assetHistoryPages.append(page)
            if assetHistoryPages.count > 12 { assetHistoryPages.removeFirst() }
        } else if homeHistory != page {
            // An updated ledger can insert, hide or regroup a previously cached row.
            // Open screens keep their own visible page and observe these commits.
            assetHistoryPages.removeAll()
            homeHistory = page
        }
    }

    // Keep one local page ready for transactions committed while another tab is open.
    func observeHomeHistory(walletID: String, currency: String, localeIdentifier: String) async {
        let token = generation
        let accountPath = portfolio?.selectedAccountIdentity
        await OathDiagnostics.$operationID.withValue(UUID()) {
            do {
                let db = try await vault.database()
                try Task.checkCancellation()
                for try await page in db.observeChainHistory(walletID: walletID, currency: currency,
                    limit: OathHomeHistorySnapshot.pageSize + 1, localeIdentifier: localeIdentifier, homeScope: true, observePrices: false, prepareReceipts: true) {
                    guard !Task.isCancelled, token == generation else { return }
                    rememberHomeHistory(.init(walletID: walletID, currency: currency,
                                              localeIdentifier: localeIdentifier, items: page, accountPath: accountPath))
                }
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                OathDiagnostics.record(error, component: "history", operation: "prepare_home_history")
            }
        }
    }

    private func observeWallets(database: OathDatabase, ids: Set<String>, token: UUID) {
        walletsObservation?.cancel()
        walletsObservation = Task { [weak self] in
            do {
                for try await records in database.observeWallets(includingDeleted: true) {
                    guard let self, token == self.generation, self.isUnlocked else { return }
                    self.wallets = records.filter { ids.contains($0.id) && $0.deletedAt == nil }
                    self.recentlyDeletedWallets = records.filter { ids.contains($0.id) && $0.deletedAt != nil }
                }
            } catch is CancellationError { }
            catch { OathDiagnostics.record(error);
                guard !Task.isCancelled, let self, token == self.generation else { return }
                self.notice = .walletUnavailable
            }
        }
    }

    private func ensurePortfolioObservation(database: OathDatabase, walletID: UUID, token: UUID, currency: String) {
        guard token == generation, isUnlocked, displayedProfile?.id == walletID else { return }
        if !portfolioRefresh.isObserving || observationCurrency != currency {
            observePortfolio(database: database, walletID: walletID, token: token, currency: currency)
        }
    }

    private func observePortfolio(database: OathDatabase, walletID: UUID, token: UUID, currency: String) {
        observationCurrency = currency
        portfolioRefresh.observe(stream: {
            database.observeHomeWallet(walletID: walletID.uuidString, currency: currency)
        }, isCurrent: { [weak self] in
            guard let self else { return false }
            return token == self.generation && self.isUnlocked && self.displayedProfile?.id == walletID
        }, publish: { [weak self] value in
            try await self?.applyPortfolioSnapshot(value, walletID: walletID, token: token, database: database)
        }, exhausted: { [weak self] in
            guard let self, token == self.generation else { return }
            self.observationCurrency = nil
            self.notice = .walletUnavailable
        })
    }

    private func applyPortfolioSnapshot(_ value: WalletSnapshot, walletID: UUID, token: UUID, database: OathDatabase) async throws {
        guard token == generation, case .home(let active) = state, active.id == walletID else { return }
        snapshotRequest &+= 1
        let request = snapshotRequest, revision = portfolioRevision
        let changes = try await Self.compare(portfolio, with: value)
        guard token == generation, isUnlocked, request == snapshotRequest, revision == portfolioRevision,
              !Task.isCancelled else { return }
        if changes.changed { portfolio = value }
        observeBalanceDay(database: database, walletID: walletID.uuidString, currency: value.currency,
                          interval: BalanceDaySummary.interval(containing: Date()), token: token)
        if changes.balanceChanged {
            scheduleBalanceSnapshot(token: token)
        }
        if active != changes.profile { publishHome(changes.profile) }
    }

    @concurrent private static func compare(_ previous: WalletSnapshot?, with value: WalletSnapshot)
        async throws -> (changed: Bool, balanceChanged: Bool, profile: OathWalletProfile) {
        let balanceChanged = previous?.currency != value.currency || previous?.totalFiat != value.totalFiat
            || previous?.valuationComplete != value.valuationComplete || previous?.holdings != value.holdings
        return (balanceChanged || previous != value, balanceChanged, try OathWalletProfile.stored(value))
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Used only with the fixture's freshly created, keyless wallet and temporary database.
    static func scrollFixtureSession(database: OathDatabase, walletID: UUID,
                                     refresh: (@MainActor @Sendable () async throws -> Void)? = nil) async throws -> OathWalletSession {
        let scope = "org.oathwallet.scroll-fixture." + walletID.uuidString
        let installation = OathInstallationSecurity.live(namespace: scope)
        let vault = OathWalletVault(storage: OathVaultKeychain(service: scope + ".vault"),
                                    biometricStore: OathBiometricCredentialStore(service: scope + ".biometry",
                                                                                 installation: installation),
                                    database: database)
        let session = OathWalletSession(vault: vault)
        session.usesSyntheticPortfolio = true
        session.fixtureRefreshWork = refresh
        let snapshot = try await database.homeSnapshot(walletID: walletID.uuidString, currency: "USD")
        try await session.prepareHomeDisplay(snapshot, database: database, token: session.generation)
        session.portfolio = snapshot
        let records = try await database.wallets(includingDeleted: true)
        session.wallets = records.filter { $0.deletedAt == nil }
        session.recentlyDeletedWallets = records.filter { $0.deletedAt != nil }
        session.publishHome(try OathWalletProfile.stored(snapshot))
        session.observePortfolio(database: database, walletID: walletID, token: session.generation, currency: "USD")
        return session
    }
    #endif

    private func publishHome(_ profile: OathWalletProfile) {
        if displayedProfile != profile { displayedProfile = profile }
        lockReason = .automatic
        state = .home(profile)
    }

    func resetFailedLegacyUpgrade() async {
        guard isUpgrading, legacyPhase == .failed, !busy, !resetting, let source = legacySource else { return }
        busy = true
        defer { busy = false }
        let operationID = UUID()
        do {
            try await OathDiagnostics.$operationID.withValue(operationID) {
                try await vault.beginFailedLegacyReset(source: source)
            }
            await continueReset()
        } catch {
            OathDiagnostics.$operationID.withValue(operationID) {
                OathDiagnostics.record(DiagnosticFailure("legacy_recovery_reset_failed"),
                    component: "legacy_upgrade", operation: "begin_reset", context: ["stage": "journal"])
            }
            notice = .resetFailed
        }
    }

    func resetApp(authorization: UUID) async throws {
        try await performReset { [vault] in try await vault.beginReset(authorization: authorization) }
    }

    private func performReset(_ begin: () async throws -> Void) async throws {
        guard isUnlocked, !resetting, !changingWallet else { throw OathWalletError.locked }
        // Consume the capability and commit durable intent before leaving the
        // warning. Failure here erases nothing; reload using the current security mode.
        do { try await begin() }
        catch { OathDiagnostics.record(error);
            // A journal write failure can leave the in-memory vault locked,
            // even when the user disabled their PIN. Reconcile both modes.
            generation = UUID()
            managedTokenOperations.cancel(); managedTokenRefreshes.cancel()
            displayedProfile = nil; portfolio = nil; wallets = []; recentlyDeletedWallets = []
            homePortfolio.reset(); assetHistoryPages.removeAll(); homeHistory = nil
            stopBalanceDayObservation(); balanceDaySummary = nil
            deletionTimer?.cancel(); deletionTimer = nil
            completingInitialSetup = false
            state = .loading
            await load()
            throw error
        }
        await continueReset()
        OathHaptics.shared.play(resetFailed ? .error : .success)
    }

    func retryReset() async {
        guard resetting, resetFailed else { return }
        await continueReset()
        OathHaptics.shared.play(resetFailed ? .error : .success)
    }

    private func continueReset() async {
        resetting = true; resetFailed = false
        homeActivationWork?.cancel(); homeActivationWork = nil
        bitcoinWork?.cancel(); bitcoinWork = nil
        ankrWork?.cancel(); ankrWork = nil
        assetFilterWork?.cancel(); assetFilterWork = nil
        addedTokenPriceWork?.cancel(); addedTokenPriceWork = nil
        tokenSelection.cancel()
        managedTokenOperations.cancel(); managedTokenRefreshes.cancel()
        solanaWork?.cancel(); solanaWork = nil
        await OathSendStatusTracking.shared.beginReset()
        await OathPostSendBalanceRefresh.shared.reset()
        await OathBitcoinSync.shared.cancel()
        await OathAnkrSync.shared.cancel()
        generation = UUID()
        backgroundLock?.cancel(); backgroundLock = nil; lockPolicy.reset()
        portfolioRefresh.stop()
        balanceSnapshotWork?.cancel(); balanceSnapshotWork = nil
        walletsObservation?.cancel(); walletsObservation = nil
        walletWork?.cancel(); walletWork = nil
        unlockWork?.cancel(); unlockWork = nil
        observationCurrency = nil
        displayedProfile = nil; portfolio = nil; wallets = []; recentlyDeletedWallets = []
        homePortfolio.reset(); assetHistoryPages.removeAll(); homeHistory = nil
        stopBalanceDayObservation(); balanceDaySummary = nil
        deletionTimer?.cancel(); deletionTimer = nil
        changingWallet = false; busy = false; notice = nil
        biometricRepairNeeded = false; completingInitialSetup = false; welcomesWithRetainedWallets = false
        legacySource = nil; legacyPhase = .migrating
        lockReason = .automatic
        state = .loading
        do {
            _ = try await vault.resumeResetIfNeeded()
            security = .init()
            state = .onboarding
            resetting = false
            OathSendStatusTracking.shared.endReset()
        } catch { OathDiagnostics.record(error);
            // No rollback to a partially erased wallet, and no false success.
            // The confirmed durable operation may only retry to completion.
            resetFailed = true
        }
    }
}

/// One formatter for the customization preview, Home and background saving.
/// The confirmed text is durable even when the automatic local label changes language.
enum OathWalletNaming {
    static func syncedName(_ wallet: WalletRecord, strings: OathLocalizer = .current) -> String {
        if !wallet.name.isEmpty { return wallet.name }
        if let confirmed = wallet.confirmedName, !confirmed.isEmpty { return confirmed }
        return displayName(wallet, strings: strings)
    }
    static func displayName(_ wallet: WalletRecord?, strings: OathLocalizer) -> String {
        guard let wallet else { return strings.text(.mainWalletName) }
        if !wallet.name.isEmpty { return wallet.name }
        return automaticName(wallet, strings: strings)
    }

    static func automaticName(_ wallet: WalletRecord, strings: OathLocalizer) -> String {
        if wallet.kind == "passphrase" {
            return strings.format(.passphraseWalletName, strings.number(max(1, wallet.nameIndex)))
        }
        let base: String
        switch wallet.nameGroup {
        case "multisig": base = strings.text(.multisigNoticeTitle)
        case "imported": base = strings.text(.importedWalletName)
        case "restored": base = strings.text(.restoredWalletName)
        case let group? where group.hasPrefix("network:"):
            let networkID = String(group.dropFirst("network:".count))
            let network = OathImportChain(rawValue: networkID)?.name ?? networkID
            base = strings.format(.networkWalletName, strings.invariant(network))
        default: base = strings.text(.mainWalletName)
        }
        return wallet.nameIndex > 0 ? strings.format(.indexedWalletName, base, strings.number(wallet.nameIndex)) : base
    }

}

/// Keeps one idempotent local creation alive while the user edits its pending presentation.
@MainActor @Observable
final class OathWalletCreationPreparation {
    private(set) var failed = false
    @ObservationIgnored private var work: Task<Bool, Never>?
    @ObservationIgnored private var attempt: UUID?

    @discardableResult
    func start(_ persist: @escaping @MainActor () async throws -> Void) -> Task<Bool, Never> {
        if let work { return work }
        let id = UUID()
        attempt = id
        failed = false
        let current = Task {
            do {
                try Task.checkCancellation()
                try await persist()
                try Task.checkCancellation()
                return self.attempt == id
            } catch {
                // diagnostics: wallet-creation-feedback; changeWallet already reports persistence failures.
                if self.attempt == id {
                    self.work = nil
                    self.failed = !(error is CancellationError) && !Task.isCancelled
                }
                return false
            }
        }
        work = current
        return current
    }

    func cancel() {
        attempt = nil
        work?.cancel()
        work = nil
        failed = false
    }
}
