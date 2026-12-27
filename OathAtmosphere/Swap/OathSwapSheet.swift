import OathAnkr
import OathDatabase
import OathDiagnostics
import SwiftUI

/// The action captures exactly the executable terms on the first sheet. Background quote refreshes
/// may update an idle review, but cannot change an authorization or reopen a submitted payment.
enum OathReviewedSwap: Sendable {
    case direct(OathSwapPreparation)
    case route(OathSwapRoutePreparation)
    var order: OathSwapCheckout {
        switch self { case .direct(let draft): draft.checkout; case .route(let draft): draft.order }
    }
    var first: OathSwapSigner.Prepared {
        switch self { case .direct(let draft): draft.plan; case .route(let draft): draft.first }
    }
    var routeDraft: OathSwapRoutePreparation? { if case .route(let draft) = self { draft } else { nil } }
    var payout: String? {
        switch self { case .direct(let draft): draft.plan.quote.estimate.toAmount; case .route(let draft): draft.terms.legs.last?.expected }
    }
    var minimum: String? {
        switch self { case .direct(let draft): draft.plan.quote.estimate.toAmountMin; case .route(let draft): draft.terms.legs.last?.minimum }
    }
    var estimatedSeconds: TimeInterval? {
        switch self { case .direct(let draft): draft.plan.quote.estimate.executionDuration?.seconds; case .route(let draft): draft.terms.estimatedSeconds }
    }
}

struct OathSwapSheet: View {
    @Binding var agreementStage: OathSwapAgreementStage
    let review: OathSwapReview
    let quote: OathSwapQuoteModel
    let format: OathSendAmountFormat
    let retry: () -> Void
    let session: OathWalletSession
    let currency: String
    let payPrice: Decimal?
    var receivePrice: Decimal? = nil
    let preparation: OathSwapPreparation?
    let routePreparation: OathSwapRoutePreparation?
    let checkoutChanged: (Bool) -> Void
    let canContinue: Bool
    let consent: OathSwapConsent?
    let makeWork: () -> OathSwapWork?
    let blockingNotice: OathSwapNotice?
    let recover: (OathSwapNotice) -> Void
    let didHandoff: () -> Void

    private enum Phase { case review, passcode }
    @State private var phase = Phase.review
    @State private var transferID: String?
    @State private var pinned: OathReviewedSwap?
    @State private var pending: OathQuotedSubmission?
    @State private var details: NativeSwapReceiptDetails?
    @State private var working = false
    @State private var visible = false
    @State private var interrupted = false
    @State private var notice: OathSwapNotice?
    @State private var passcodeError: OathStringKey?
    @State private var biometric: OathBiometricKind?
    @State private var footerHeight: CGFloat = 0
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    private var offer: OathReviewedSwap? {
        if let routePreparation { return .route(routePreparation) }
        if let preparation, preparation.plan.stage == .swap { return .direct(preparation) }
        return nil
    }
    private var displayed: OathReviewedSwap? { pinned ?? offer }
    private var actionTitle: OathStringKey { review.isBridge ? .historyBridge : .historySwap }
    private var auth: OathSwapAuthentication {
        .init(passcode: session.security.passcodeEnabled, biometrics: session.security.biometricsEnabled,
              availableSymbol: session.biometricRepairNeeded ? nil : biometric?.symbol)
    }
    private var route: OathLiFiRoutes.Route? {
        if let route = displayed?.routeDraft?.route { return route }
        return quote.displayRoute(for: review)
    }

    private var passcodeBack: (() -> Void)? {
        guard transferID == nil, phase == .passcode else { return nil }
        return { cancelAuthorization() }
    }

    private var navigation: OathSheetNavigationConfiguration {
        var navigation = OathSheetNavigationConfiguration(strings: strings, title: transferID == nil ? review.title : actionTitle,
            backIdentifier: "swap.back", onBack: passcodeBack, onClose: { dismiss() })
        navigation.actionsEnabled = transferID != nil || !working
        navigation.preservesNativeButtonBackground = true
        navigation.closeIdentifier = "swap.close"
        return navigation
    }

    private var showsCheckout: Bool { agreementStage == .accepted && session.isUnlocked }

    private var pageID: String {
        guard showsCheckout else { return agreementStage == .loading ? "agreement.loading" : "agreement" }
        if let transferID { return transferID }
        return phase == .passcode ? "passcode" : "review"
    }

    private var footer: some View {
        let shown = displayed
        let preparing = (shown == nil && consent == nil || !canContinue) &&
            (notice ?? blockingNotice).map { $0.refreshesAutomatically } != false
        return OathActionButton(title: strings.text(actionTitle), icon: auth.symbol,
                                isWorking: working || (preparing && route != nil && review.accounts != nil), isInteractionBlocked: working) {
            if let shown { begin(shown) } else { beginQuoted() }
        }
        .disabled(working || !canContinue || (notice ?? blockingNotice) != nil || preparing)
        .accessibilityIdentifier("swap.authorize")
        .frame(maxWidth: OathActionMetrics.maximumWidth)
        .padding(.horizontal, 20).padding(.top, 14).frame(maxWidth: .infinity)
        .background(Color(uiColor: OathSurfaceColors.groupedCanvas))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
    }

    private var showsFooter: Bool { showsCheckout && transferID == nil && phase == .review }

    var body: some View {
        VStack(spacing: 0) {
            // Keep the same native detent while agreement, review and passcode change height.
            OathContentSizedSheet(contentID: pageID, navigation: showsCheckout ? navigation : nil, opaqueBackground: true,
                                  bottomActionHeight: showsFooter ? footerHeight : 0, tracksIntrinsicHeight: true) {
                if showsCheckout {
                    content.fixedSize(horizontal: false, vertical: true)
                } else {
                    OathSwapAgreementGate(state: $agreementStage, onClose: { dismiss() })
                }
            }
            if showsFooter { footer }
        }
        .presentationCompactAdaptation(.sheet)
        .interactiveDismissDisabled((working && transferID == nil) || (!showsCheckout && agreementStage == .saving))
        .environment(\.oathShimmersWhileLoading, false)
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            if !working { pending?.work.claimed = false }
        }
        .onChange(of: scene) { _, next in
            if next == .background, pinned != nil || pending != nil { interrupted = true }
        }
        .onChange(of: showsCheckout && scene == .active && session.security.biometricsEnabled && !session.biometricRepairNeeded, initial: true) { _, active in
            if active { refreshBiometry() }
        }
        .onChange(of: session.isUnlocked) { _, unlocked in if !unlocked { dismiss() } }
    }

    @ViewBuilder private var content: some View {
        if let transferID {
            // The authenticated task belongs to the wallet, not this presentation.
            // The same sheet follows only its own ID, even during a fast journal replacement.
            if let item = session.swapActivity.item(transferID) {
                OathSwapActivityDetail(item: item, session: session) { id, fresh in
                    if session.swapActivity.requestReview(id, fresh: fresh) { dismiss() }
                }
            } else {
                ContentUnavailableView(strings.text(.swapReceiptUnavailable), systemImage: "clock")
            }
        } else {
            checkoutPage
        }
    }

    @ViewBuilder private var checkoutPage: some View {
        switch phase {
        case .review:
            let selection = displayed
            let issue = notice ?? (pinned == nil ? blockingNotice : nil)
            let valuationRoute = selection?.routeDraft?.route ?? selection?.first.quote.previewRoute() ?? route
            let values = valuationRoute.flatMap { OathSwapQuoteValues(route: $0, receiveAtomic: selection?.payout,
                payPrice: payPrice, receivePrice: receivePrice, currency: currency, exchangeRate: session.portfolio?.displayExchangeRate) }
            let money = OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: currency)
            VStack(spacing: 0) {
                let preparing = selection == nil && issue == nil && (route == nil || review.accounts != nil)
                OathSwapPayoutSummary(review: review, route: route, preparing: preparing, format: format,
                                      reviewedReceive: selection?.payout, reviewedMinimum: selection?.minimum,
                                      estimatedFiat: values?.estimatedFiat(locale: strings.language.locale) { money.money($0) },
                                      maximumFee: reviewedFee(selection), totalDebit: selection == nil ? consent?.maximumDebit : nil,
                                      approvalLegs: selection?.routeDraft?.terms.legs.filter {
                                          !$0.source.isNative && ["EVM", "TVM"].contains($0.source.network.family)
                                              && $0.approvalSpender?.isEmpty == false
                                      } ?? [])
                if let issue, !issue.refreshesAutomatically {
                    let deposit = issue.nativeDeposit(source: review.source.network)
                    OathSwapInlineFeedback(notice: issue,
                        actionTitle: deposit.map { strings.format(.receiveAssetTitle, $0.symbol) } ?? strings.text(issue.recoveryKey ?? .sendEditAmount)) {
                        if deposit != nil || issue.needsAmountEdit || issue.marksAmountInvalid || issue.recoveryKey == .sendChooseAsset || issue.recoveryKey == .sendEditAmount { recover(issue) }
                        else { cancelAuthorization(); retry() }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 6)
                }
            }
            .accessibilityIdentifier("swap.review.summary")
        case .passcode:
            OathSecretPasscodePage(session: session, busy: working, notice: $passcodeError, title: actionTitle,
                                   identifier: "swap.passcode") { digits in
                if let pinned { execute(pinned, digits: digits) }
                else if let pending { executeQuoted(pending, digits: digits) }
            }
            .environment(\.oathFitsPasscodeSheet, true)
        }
    }

    private func refreshBiometry() {
        biometric = session.security.biometricsEnabled && !session.biometricRepairNeeded ? OathBiometricKind.availableForUnlock() : nil
    }

    /// Review and the saved receipt use the same native fee limits, including
    /// allowance/reset transactions already reserved by each prepared leg.
    private func maximumFees(for selection: OathReviewedSwap) -> [NativeSwapReceiptFee] {
        let limits: [(OathSwapNetwork, String)]
        if let draft = selection.routeDraft {
            limits = draft.terms.legs.map { ($0.source.network, $0.maxGas) }
        } else {
            limits = [(selection.order.source.network, selection.first.fundingFee)]
        }
        return receiptFees(limits)
    }

    private func receiptFees(_ limits: [(OathSwapNetwork, String)]) -> [NativeSwapReceiptFee] {
        return limits.map { network, amount in
            let native = OathSwapAsset(network: network, token: network.nativeToken, walletReference: "native")
            let rate = session.portfolio?.displayExchangeRate
            let catalogPrice = native.unitPrice(currency: currency, exchangeRate: rate)
            let price: Decimal?
            if review.source.isNative, review.source.network.id == network.id {
                price = payPrice ?? review.source.unitPrice(currency: currency, exchangeRate: rate) ?? catalogPrice
            } else if review.destination.isNative, review.destination.network.id == network.id {
                price = review.destination.unitPrice(currency: currency, exchangeRate: rate) ?? catalogPrice
            } else {
                price = catalogPrice
            }
            return .init(asset: .init(network: network.chain.id, reference: "native", symbol: native.symbol,
                                     decimals: native.token.decimals, unitPrice: price), amount: amount)
        }
    }

    private func reviewedFee(_ selection: OathReviewedSwap?) -> String? {
        let fees = selection.map(maximumFees) ?? receiptFees(consent?.legs.map { ($0.network, $0.cap) } ?? [])
        guard !fees.isEmpty, let total = OathSwapReceiptFeeTotal.maximum(fees, valuing: true) else { return nil }
        if selection != nil, let fiat = total.fiat {
            return "≤" + OathSwapReview.formattedFee(fiat, currencyCode: currency, locale: strings.language.locale, rounding: .up)
        }
        // A missing market price is optional metadata, not a missing network fee.
        // Preserve every component if even one asset cannot be valued.
        var amounts: [String] = []
        for component in total.components {
            guard let units = OathSendAmount.units(component.amount, decimals: component.asset.decimals) else { return nil }
            amounts.append(units.replacingOccurrences(of: ".", with: strings.language.locale.decimalSeparator ?? ".") + " " + component.asset.symbol)
        }
        return "≤" + amounts.joined(separator: " + ")
    }

    private func begin(_ selection: OathReviewedSwap) {
        guard visible, showsCheckout, phase == .review, !working, pinned == nil, notice == nil, canContinue, blockingNotice == nil,
              offer?.order.id == selection.order.id, selection.order.isCurrent(in: session), scene == .active else { return }
        guard quote.isFresh(for: review), (0...90).contains(Date.now.timeIntervalSince(selection.first.created)) else { retry(); return }
        OathSwapTiming.mark("Checkout tapped", selection.order.id)
        details = receiptDetails(for: selection)
        interrupted = false
        pinned = selection
        checkoutChanged(true)
        if auth != .none { OathSwapTiming.mark("Authentication requested", selection.order.id) }
        if auth == .passcode { phase = .passcode }
        else { execute(selection, digits: nil) }
    }

    private func receiptDetails(for selection: OathReviewedSwap) -> NativeSwapReceiptDetails {
        let units = OathSendAmount.units(review.atomic, decimals: review.source.token.decimals)
        let local = units.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
            .flatMap { amount in payPrice.flatMap { FiatConversion.multiply(amount, $0) } }
        let rate = currency == "USD" ? Decimal(1) : session.portfolio?.displayExchangeRate
        let quoted = selection.first.quote.estimate.fromAmountUSD?.value.flatMap { usd in
            rate.flatMap { $0 > 0 ? FiatConversion.multiply(usd, $0) : nil }
        }
        return .init(amount: review.atomic, decimals: review.source.token.decimals, fiat: local ?? quoted,
                     currency: currency, estimatedSeconds: selection.estimatedSeconds,
                     sourceAsset: review.source.receiptAsset(currency: currency, rate: session.portfolio?.displayExchangeRate),
                     destinationAsset: review.destination.receiptAsset(currency: currency, rate: session.portfolio?.displayExchangeRate),
                     expectedReceive: selection.payout,
                     maximumFees: maximumFees(for: selection))
    }

    private func beginQuoted() {
        guard visible, showsCheckout, phase == .review, !working, pending == nil, pinned == nil, canContinue,
              notice == nil, blockingNotice == nil, scene == .active else { return }
        guard let limits = consent, limits.canAuthorizePreview else { return }
        guard quote.canOpenReview(for: review), let route, let work = makeWork() else { retry(); return }
        guard !work.claimed else { return }
        OathSwapTiming.mark("Checkout tapped", work.order.id)
        let asset = review.source.receiptAsset(currency: currency, rate: session.portfolio?.displayExchangeRate)
        let receipt = NativeSwapReceiptDetails(amount: review.atomic, decimals: asset.decimals,
            fiat: OathSwapReceiptPresentation.fiat(review.atomic, asset: asset), currency: currency,
            estimatedSeconds: nil, sourceAsset: asset,
            destinationAsset: review.destination.receiptAsset(currency: currency, rate: session.portfolio?.displayExchangeRate),
            expectedReceive: route.toAmount, maximumFees: receiptFees(limits.legs.map { ($0.network, $0.cap) }))
        let submission = OathQuotedSubmission(work: work, consent: limits, review: review, details: receipt,
            session: session, generation: session.sendSessionGeneration, visit: session.foregroundVisit)
        work.claimed = true
        pending = submission
        checkoutChanged(true)
        interrupted = false
        if auth != .none { OathSwapTiming.mark("Authentication requested", work.order.id) }
        if auth == .passcode { phase = .passcode }
        else { executeQuoted(submission, digits: nil) }
    }

    private func executeQuoted(_ submission: OathQuotedSubmission, digits: [UInt8]?) {
        guard !working else { return }
        working = true
        passcodeError = nil
        let reason = strings.text(actionTitle)
        Task {
            await OathDiagnostics.$operationID.withValue(submission.work.order.id) {
                await OathDiagnostics.withChain(submission.work.order.sourceNetwork) {
                    do {
                        try await submission.start(digits: digits, reason: reason) {
                            guard visible, !interrupted, pending?.work === submission.work else { throw CancellationError() }
                            OathSwapTiming.mark("Receipt opened", submission.work.order.id)
                            session.swapActivity.followHandoff(submission.id)
                            transferID = submission.id
                            didHandoff()
                        }
                        submission.work.claimed = false
                    } catch {
                        if !visible { submission.work.claimed = false }
                        if shouldReportAuthorization(error) { OathDiagnostics.record(error, component: "swap", operation: "authorize_swap") }
                        if visible { authorizationFailed(error) }
                    }
                }
            }
        }
    }

    private func shouldReportAuthorization(_ error: any Error) -> Bool {
        if let biometric = error as? OathBiometricCredentialError { return !biometric.isExpectedAuthenticationOutcome }
        switch error {
        case is CancellationError, OathWalletError.wrongPasscode, OathWalletError.throttled: return false
        default: return true
        }
    }
    private func authorizationFailed(_ error: any Error) {
        working = false
        switch error {
        case is CancellationError, OathBiometricCredentialError.cancelled: cancelAuthorization()
        case is OathBiometricCredentialError:
            phase = .passcode
        case OathWalletError.wrongPasscode: phase = .passcode; passcodeError = .unlockIncorrect
        case OathWalletError.throttled: phase = .passcode; passcodeError = .unlockWait
        default:
            cancelAuthorization()
            let issue = OathSwapNotice.preparation(error, source: review.source)
            // Only refresh the quote. A new authorization always requires another tap.
            if issue.refreshesAutomatically { retry() }
            else { notice = issue }
        }
    }

    private func cancelAuthorization() {
        phase = .review
        pinned = nil
        pending?.work.claimed = false
        pending = nil
        details = nil
        notice = nil
        passcodeError = nil
        checkoutChanged(false)
    }

    private func execute(_ selection: OathReviewedSwap, digits: [UInt8]?) {
        guard !working, let details else { return }
        working = true
        passcodeError = nil
        let submission = OathSwapSubmission(selection: selection, review: review, details: details, session: session,
            sessionGeneration: session.sendSessionGeneration, foregroundVisit: session.foregroundVisit)
        let reason = strings.text(actionTitle)
        // An action-owned task survives dismissal. Only the authentication callback reads sheet state.
        Task {
            await OathDiagnostics.$operationID.withValue(selection.order.id) {
                await OathDiagnostics.withChain(selection.order.sourceNetwork) {
                    do {
                        try await submission.start(digits: digits, reason: reason) {
                            guard visible, !interrupted, pinned?.order.id == selection.order.id else { throw CancellationError() }
                            OathSwapTiming.mark("Receipt opened", selection.order.id)
                            session.swapActivity.followHandoff(submission.id)
                            transferID = submission.id
                            didHandoff()
                        }
                    } catch {
                        // Submission failures after handoff are handled by the activity, independently of this view.
                        if shouldReportAuthorization(error) { OathDiagnostics.record(error, component: "swap", operation: "authorize_swap") }
                        guard visible else { return }
                        authorizationFailed(error)
                    }
                }
            }
        }
    }
}

private extension OathSwapCheckout {
    @MainActor func feeAddress(for notice: OathSwapNotice?, session: OathWalletSession) -> OathWalletAddress? {
        // A later bridge step can need gas on a different network. Never
        // suggest depositing that asset at the first leg's address.
        guard let deposit = notice?.nativeDeposit(source: source.network), deposit.network == source.network.chain.name,
              let snapshot = session.portfolio, snapshot.wallet.id == sender.walletID,
              let account = snapshot.accounts.first(where: { $0.id == sender.id && $0.address == sender.address }) else { return nil }
        return OathReceiveAsset.feeAddress(for: account, address: account.address, in: snapshot)
    }
}

/// Immutable consent and activity identity outlive the sheet and any subsequent editor changes.
@MainActor private struct OathSwapSubmission {
    let selection: OathReviewedSwap
    let review: OathSwapReview
    let details: NativeSwapReceiptDetails
    let session: OathWalletSession
    let sessionGeneration, foregroundVisit: UUID
    var consentExpiry: ContinuousClock.Instant? = nil

    private var routeID: String? { selection.routeDraft?.terms.id.uuidString }
    var id: String { routeID ?? selection.first.id }

    private func checkConsent() throws {
        try Task.checkCancellation()
        guard sessionGeneration == session.sendSessionGeneration, foregroundVisit == session.foregroundVisit,
              selection.order.isCurrent(in: session), UIApplication.shared.applicationState != .background else { throw CancellationError() }
        if let consentExpiry, consentExpiry <= .now { throw OathSwapFailure.expired }
        guard (0...90).contains(Date.now.timeIntervalSince(selection.first.created)) else { throw OathSwapFailure.expired }
    }

    func start(digits: [UInt8]?, reason: String, accepted: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try checkConsent()
        switch selection {
        case .direct(let draft):
            try await session.vault.withDirectSwapAuthorization(draft, digits: digits, reason: reason) {
                try await process(accepted: accepted) { journaled, check in
                    try await OathSwapDirectExecution.submit(draft, receipt: details, session: session, digits: nil,
                        reason: reason, didJournal: journaled, authorize: check)
                }
            }
        case .route(let draft):
            let seal = try await session.vault.authorizeSwapRoute(draft.encodedTerms, walletID: draft.terms.walletID,
                                                                 digits: digits, reason: reason)
            try await process(accepted: accepted) { _, check in
                try await OathSwapRouteExecution.saveAuthorized(draft, seal: seal, session: session, receipt: details,
                                                                checkAuthorization: check)
            }
        }
    }

    func submitValidated(seal: Data?, reason: String, started: TimeInterval, replacePreparation: @MainActor () throws -> Void) async throws {
        try await process(accepted: replacePreparation, started: started) { journaled, check in
            switch selection {
            case .direct(let draft):
                try await OathSwapDirectExecution.submit(draft, receipt: details, session: session, digits: nil,
                    reason: reason, didJournal: journaled, authorize: check)
            case .route(let draft):
                guard let seal else { throw OathSwapFailure.changed }
                try await OathSwapRouteExecution.saveAuthorized(draft, seal: seal, session: session,
                    receipt: details, checkAuthorization: check)
            }
        }
    }

    private func process(accepted: @MainActor () throws -> Void, started: TimeInterval = Date.now.timeIntervalSince1970,
                         work: (_ journaled: @escaping @MainActor @Sendable () async -> Void,
                                _ check: @escaping @MainActor @Sendable () async throws -> Void) async throws -> Void) async throws {
        try checkConsent()
        try accepted()
        publish(.preparing, started: started)
        OathSwapTiming.mark("Progress published", selection.order.id)
        do {
            try await work({
                OathSwapTiming.mark("Signature journaled", selection.order.id)
                publish(.submitting, started: started)
            }, {
                // Face ID may still be relinquishing the foreground when the sheet closes.
                while true {
                    try checkConsent()
                    if UIApplication.shared.applicationState == .active { return }
                    try await Task.sleep(for: .milliseconds(100))
                }
            })
        } catch {
            if !(error is CancellationError), OathSwapNotice.fundingNotice(error, source: review.source) == nil {
                OathDiagnostics.record(error, component: "swap", operation: "submit")
            }
            if case OathSwapDirectExecution.Recovery.checkJournal = error {
                publish(.unavailable, started: started)
                session.swapActivity.checkUncertain(id, session: session)
                return
            }
            if let routeID {
                // A lost database acknowledgement must never offer a second authorization.
                do {
                    let db = try await session.vault.database()
                    if try await db.nativeSwapRoute(id: routeID, walletID: selection.order.sender.walletID) != nil { return }
                } catch {
                    if !(error is CancellationError) { OathDiagnostics.record(error, component: "swap", operation: "recover_route_receipt") }
                    publish(.unavailable, started: started)
                    session.swapActivity.checkUncertain(id, session: session)
                    return
                }
            }
            if error is CancellationError { publish(.cancelled, started: started); return }
            let notice: OathSwapNotice
            if let funding = OathSwapNotice.fundingNotice(error, source: review.source) { notice = funding }
            else if error as? OathSwapFailure == .failed { notice = .message(.sendSubmitFailed) }
            else if error is OathSwapFailure || error is OathSwapRouteIssue || error is URLError {
                notice = .preparation(error, source: review.source)
            } else { notice = .message(OathSendFailure.reason(error, fallback: .sendSubmitFailed).key) }
            let status: OathSwapReceiptStatus = notice.nativeDeposit(source: review.source.network) != nil ? .feeRequired :
                (notice == .message(.wcQuoteUpdated) ? .quoteChanged : .notSubmitted)
            publish(status, started: started, notice: notice)
        }
    }

    private func publish(_ status: OathSwapReceiptStatus, started: TimeInterval, notice: OathSwapNotice? = nil) {
        let order = selection.order
        let item = OathSwapActivityItem(id: id, walletID: order.sender.walletID, routeID: routeID,
            source: details.sourceAsset, destination: details.destinationAsset,
            receipt: .init(status: status, details: details, payout: nil, startedAt: started,
                settledAt: status.isTerminal ? Date.now.timeIntervalSince1970 : nil, payWasSent: false),
            orders: [], createdAt: started)
        session.swapActivity.handoff(item, review: review, notice: notice,
                                     feeAddress: order.feeAddress(for: notice, session: session))
    }
}

/// This operation owns immutable presentation and preparation data. Its only view
/// callback runs before waiting for the provider. All later updates go to activity.
@MainActor private struct OathQuotedSubmission {
    let work: OathSwapWork
    let consent: OathSwapConsent
    let review: OathSwapReview
    let details: NativeSwapReceiptDetails
    let session: OathWalletSession
    let generation, visit: UUID

    var id: String { "preparing-" + work.order.id.uuidString }
    private func checkSession() throws {
        try Task.checkCancellation()
        guard session.sendSessionGeneration == generation, session.foregroundVisit == visit,
              work.order.isCurrent(in: session), UIApplication.shared.applicationState != .background else { throw CancellationError() }
    }
    func start(digits: [UInt8]?, reason: String, accepted: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try checkSession()
        try await session.vault.withSwapConsent(consent, digits: digits, reason: reason) { grant in
            try await handoff(grant: grant, reason: reason, accepted: accepted)
        }
    }
    private func handoff(grant: UUID, reason: String, accepted: @MainActor () throws -> Void) async throws {
        try checkSession()
        try accepted()
        let started = Date.now.timeIntervalSince1970
        publish(.preparing, started: started)
        OathSwapTiming.mark("Progress published", work.order.id)
        var prepared: OathReviewedSwap?
        do {
            let selection = try await work.result.value
            try checkSession()
            prepared = selection
            try await finish(selection, grant: grant, reason: reason, started: started)
        } catch is CancellationError {
            publish(.cancelled, started: started)
        } catch {
            if let prepared, error as? OathSwapFailure == .changed || error as? OathSwapFailure == .expired {
                ready(prepared, started: started)
            } else {
                OathDiagnostics.record(error, component: "swap", operation: "prepare_accepted_transfer",
                                       context: ["chain": work.order.sourceNetwork])
                let notice = OathSwapNotice.preparation(error, source: review.source)
                publish(notice.nativeDeposit(source: review.source.network) == nil ? .notSubmitted : .feeRequired,
                        started: started, notice: notice)
            }
        }
    }

    private func finish(_ selection: OathReviewedSwap, grant: UUID, reason: String, started: TimeInterval) async throws {
        let adjusted = adjustedReview(selection.order.atomic)
        let receipt = NativeSwapReceiptDetails(amount: adjusted.atomic, decimals: details.decimals,
            fiat: details.sourceAsset.flatMap { OathSwapReceiptPresentation.fiat(adjusted.atomic, asset: $0) },
            currency: details.currency, estimatedSeconds: selection.estimatedSeconds, sourceAsset: details.sourceAsset,
            destinationAsset: details.destinationAsset, expectedReceive: selection.payout, maximumFees: details.maximumFees)
        let submission = OathSwapSubmission(selection: selection, review: adjusted, details: receipt,
            session: session, sessionGeneration: generation, foregroundVisit: visit, consentExpiry: consent.expiry)
        try await session.vault.withValidatedSwap(grant, selection: selection) { seal in
            try await submission.submitValidated(seal: seal, reason: reason, started: started) {
                session.swapActivity.removePreparation(id, replacingWith: submission.id)
            }
        }
    }

    private func adjustedReview(_ amount: String) -> OathSwapReview {
        .init(source: review.source, destination: review.destination, atomic: amount, accounts: review.accounts)
    }
    private func ready(_ selection: OathReviewedSwap, started: TimeInterval) {
        session.swapActivity.offerReview(.init(selection: selection, review: adjustedReview(selection.order.atomic),
            sessionGeneration: generation, foregroundVisit: visit), for: id)
        publish(.quoteChanged, started: started)
    }
    private func publish(_ status: OathSwapReceiptStatus, started: TimeInterval, notice: OathSwapNotice? = nil) {
        let item = OathSwapActivityItem(id: id, walletID: work.order.sender.walletID, routeID: nil,
            source: details.sourceAsset, destination: details.destinationAsset,
            receipt: .init(status: status, details: details, payout: nil, startedAt: started,
                           settledAt: status.isTerminal ? Date.now.timeIntervalSince1970 : nil, payWasSent: false),
            orders: [], createdAt: started)
        session.swapActivity.handoff(item, review: review, notice: notice,
                                     feeAddress: work.order.feeAddress(for: notice, session: session))
    }
}

/// The receive network belongs to the payout. Bridges also identify the network being debited.
struct OathSwapPayoutSummary: View {
    let review: OathSwapReview
    let route: OathLiFiRoutes.Route?
    let preparing: Bool
    let format: OathSendAmountFormat
    var reviewedReceive: String? = nil
    var reviewedMinimum: String? = nil
    var estimatedFiat: String? = nil
    var maximumFee: String? = nil
    var totalDebit: String? = nil
    var approvalLegs: [OathSwapRouteTerms.Leg] = []
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.layoutDirection) private var readingDirection
    @State private var showsExactAmounts = false
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 44
    @ScaledMetric(relativeTo: .title2) private var detailSize: CGFloat = 23

    var body: some View {
        let pay = OathSwapReviewAmount(totalDebit ?? review.atomic, decimals: review.source.token.decimals, role: .pay)
        let decimals = review.destination.token.decimals
        let receive = (reviewedReceive ?? route?.toAmount).flatMap { OathSwapReviewAmount($0, decimals: decimals, role: .estimatedReceive) }
        let minimum = (reviewedMinimum ?? route?.toAmountMin).flatMap { OathSwapReviewAmount($0, decimals: decimals, role: .minimumPayout) }
        let canExpand = [pay, receive, minimum].contains { $0?.isAbbreviated == true }
        VStack(spacing: 0) {
            precisionControl(.wcEstimatedReceive, amount: receive, asset: review.destination, canExpand: canExpand, valuation: estimatedFiat) {
                VStack(spacing: 5) {
                    OathSwapPairMark {
                        OathSwapAssetLogo(asset: review.source, size: 52)
                    } destination: {
                        OathSwapAssetLogo(asset: review.destination, size: 52)
                    }
                    .padding(.bottom, 9)
                    Text(verbatim: strings.text(.wcEstimatedReceive))
                        .oathFont(.subheadline, weight: .medium).foregroundStyle(.secondary)
                    payoutAmount(receive)
                    if let estimatedFiat {
                        Text(verbatim: estimatedFiat).oathFont(.subheadline).foregroundStyle(.secondary)
                    }
                    networkLabel(review.destination)
                }
                .multilineTextAlignment(.center)
                .padding(.top, 6).padding(.bottom, 16)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("swap.review.receive")
            VStack(spacing: 0) {
                precisionControl(.pay, amount: pay, asset: review.source, canExpand: canExpand) {
                    valueRow {
                        VStack(alignment: .leading, spacing: 3) {
                            detailLabel(totalDebit == nil ? .pay : .sendTotal)
                            if review.isBridge { networkLabel(review.source) }
                        }
                    } value: {
                        rowAmount(pay, asset: review.source)
                    }.frame(minHeight: 44)
                }
                .accessibilityIdentifier("swap.review.pay")
                precisionControl(.wcSwapMinimumPayout, amount: minimum, asset: review.destination, canExpand: canExpand) {
                    valueRow { detailLabel(.wcSwapMinimumPayout) } value: {
                        rowAmount(minimum, asset: review.destination)
                    }.frame(minHeight: 44)
                }
                .accessibilityIdentifier("swap.review.minimum")
                ForEach(approvalLegs) { leg in
                    approvalDisclosure(leg)
                }
                OathHairline().padding(.vertical, 4)
                let needsRent = route?.steps.first?.quotedTerms?.requiresBridgeRentCheck(on: review.source.network) == true
                let fee = maximumFee ?? (needsRent ? nil : OathSwapReview.networkFeeUSD(route?.gasCostUSD, locale: strings.language.locale))
                    ?? strings.text(preparing ? .sendLoadingFee : .sendFeeUnavailable)
                valueRow { detailLabel(.transactionNetworkFee) } value: {
                    Text(verbatim: fee)
                        .oathFont(.subheadline, weight: .medium).monospacedDigit()
                }
                .frame(minHeight: 40)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.text(.transactionNetworkFee))
                .accessibilityValue(fee)
                .accessibilityIdentifier("swap.review.fee")
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Color(uiColor: OathSurfaceColors.networkBadge), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .padding(.horizontal, 20)
    }

    /// Approval is disclosed as part of the single action, never as a second button.
    private func approvalDisclosure(_ leg: OathSwapRouteTerms.Leg) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                networkLabel(leg.source)
                detailLabel(.wcSpender)
                Text(verbatim: leg.approvalSpender ?? "").font(.footnote.monospaced())
                    .environment(\.layoutDirection, .leftToRight)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 12)
        } label: {
            valueRow { detailLabel(.historyTokenApproval) } value: {
                // Sum the same validated atomic amounts used by OathSwapSigner.
                let limit = StellarIdentity.sum(leg.amount, leg.extraAsset)
                if let units = OathSendAmount.units(limit, decimals: leg.source.token.decimals) {
                    Text(verbatim: strings.invariant(format.number(units) + " " + leg.source.symbol))
                        .oathFont(.subheadline, weight: .medium).monospacedDigit()
                }
            }
            .frame(minHeight: 44)
        }
        .tint(OathOnboardingColors.blue)
        .accessibilityIdentifier("swap.review.approval")
    }

    private func networkLabel(_ asset: OathSwapAsset) -> some View {
        HStack(spacing: 5) {
            OathNetworkLogo(asset: asset.network.chain.logoAsset, size: 16)
            Text(verbatim: asset.network.chain.name)
                .oathFont(.footnote, weight: .medium).foregroundStyle(.secondary)
        }
    }

    private func number(_ amount: OathSwapReviewAmount?) -> String {
        guard let amount else { return "—" }
        return format.number(showsExactAmounts ? amount.exact : amount.compact)
    }

    private func amountText(_ digits: String) -> AttributedString {
        var text = AttributedString(strings.invariant(digits))
        if showsExactAmounts, digits.count > 10, let quantity = text.range(of: digits) {
            let trailingDigits = text.characters.index(quantity.lowerBound, offsetBy: 10)
            text[trailingDigits..<quantity.upperBound].foregroundColor = .secondary
        }
        return text
    }

    private func payoutAmount(_ amount: OathSwapReviewAmount?) -> some View {
        let digits = number(amount)
        func headline(size: CGFloat) -> some View {
            var text = amountText(digits)
            text.font = .system(size: size, weight: .medium)
            if let sign = digits.first, sign == "≈" || sign == "<", let prefix = text.range(of: String(sign)) {
                text[prefix].font = .system(size: size * 0.67, weight: .medium)
            }
            return HStack(alignment: .firstTextBaseline, spacing: size * 0.12) {
                Text(text)
                    .environment(\.layoutDirection, readingDirection)
                Text(verbatim: review.destination.symbol)
                    .font(.system(size: max(detailSize * 0.73, size * 0.45), weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        let size = showsExactAmounts && (amount?.isAbbreviated ?? preparing) ? detailSize : headlineSize
        return ViewThatFits(in: .horizontal) {
            headline(size: size).fixedSize()
            headline(size: detailSize).fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
    }

    private func rowAmount(_ amount: OathSwapReviewAmount?, asset: OathSwapAsset) -> some View {
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(amountText(number(amount)))
                .environment(\.layoutDirection, readingDirection)
            Text(verbatim: asset.symbol)
        }
        .oathFont(.subheadline, weight: .medium).monospacedDigit()
        .environment(\.layoutDirection, .leftToRight)
    }

    private func detailLabel(_ key: OathStringKey) -> some View {
        Text(verbatim: strings.text(key)).oathFont(.subheadline, weight: .medium).foregroundStyle(.secondary)
    }

    private func valueRow<Label: View, Value: View>(@ViewBuilder label: () -> Label,
                                                    @ViewBuilder value: () -> Value) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                label().fixedSize()
                Spacer(minLength: 0)
                value().fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label()
                value()
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func precisionControl<Content: View>(_ label: OathStringKey, amount: OathSwapReviewAmount?,
                                                asset: OathSwapAsset, canExpand: Bool, valuation: String? = nil,
                                                @ViewBuilder content: () -> Content) -> some View {
        let interactive = canExpand && amount != nil
        let amountLabel = amount == nil && preparing ? strings.text(.exploreLoading) : strings.invariant(number(amount) + " " + asset.symbol)
        let state = interactive ? strings.text(showsExactAmounts ? .transactionExpanded : .transactionCollapsed) : nil
        return Group {
            if interactive {
                OathButton(feedback: showsExactAmounts ? .collapse : .expand) { showsExactAmounts.toggle() } label: {
                    content().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                content().accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel(Text(verbatim: strings.text(label)))
        .accessibilityValue(Text(verbatim: [amountLabel, valuation, asset.network.chain.name, state].compactMap { $0 }.joined(separator: ", ")))
    }
}
