import SwiftUI
import LocalAuthentication
import OathDatabase
import OathBitcoin
import OathAnkr
import OathDiagnostics

struct OathSendReviewPage: View {
    @Bindable var model: OathSendModel
    let session: OathWalletSession
    @Bindable var bitcoin: OathBitcoinSendModel
    @Bindable var sui: OathSuiSendModel
    @Bindable var xrpl: OathXrplSendModel
    @Bindable var stellar: OathStellarSendModel
    @Bindable var tron: OathTronSendModel
    @Bindable var ton: OathTonSendModel
    @Bindable var solana: OathSolanaSendModel
    @Bindable var aptos: OathAptosSendModel
    @Bindable var thorchain: OathThorchainSendModel
    @Bindable var evm: OathEVMSendModel
    @Bindable var arc: OathArcSendModel
    @Bindable var polkadot: OathPolkadotSendModel
    @Bindable var near: OathNearSendModel
    let onClose: @MainActor () -> Void
    @Binding var sheetHeight: CGFloat?
    @Environment(\.timeZone) private var timeZone
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var accountHelp: SendAccountGuidance?
    @State private var pendingAccountAction: SendAccountGuidance.Action?
    @State private var showsAddress = false
    @State private var biometricSymbol: String?
    @State private var showsMessage = false
    @State private var showsAddContact = false
    @State private var savedRecipient: Bool?
    @State private var contactLookupFailed = false
    @State private var contactLookupRetry = UUID()
    @ScaledMetric(relativeTo: .largeTitle) private var receiptAmountSize: CGFloat = 51
    @State private var reviewHeight: CGFloat?
    @State private var receiptHeight: CGFloat?
    @State private var showsTokenAmountFirst = false
    @State private var receiptState: SendSubmissionState?
    @State private var receiptHash: String?
    @State private var receiptObservationFailed = false
    @State private var receiptRetry = UUID()
    @State private var receiptFeedbackStates = Set<String>()
    @State private var feeReceiveAddress: OathWalletAddress?
    @State private var recoveringFeeIntent: [String]?

    private struct FeeRecoveryObservation: Equatable {
        let intent: [String]
        let busy: Bool
        let needsRefresh: Bool
        let hasQuote: Bool
        let failure: OathStringKey
    }

    // Keep the retry bound to the frozen transfer, not a balance/price snapshot.
    // These identifiers stay local and are never attached to diagnostics.
    private var feeIntent: [String] {
        [model.walletID, model.holding?.id ?? "", model.holding?.address ?? "",
         model.address, model.reviewAtomic ?? "", model.memo,
         String(model.maximumAmount != nil)] + model.solanaReferences
    }
    private var feeRecoveryObservation: FeeRecoveryObservation {
        .init(intent: feeIntent, busy: busy, needsRefresh: needsRefresh, hasQuote: hasQuote,
              failure: reviewFailureKey)
    }
    private var feeRecoveryAllowed: Bool {
        session.isUnlocked && !session.resetting && !session.changingWallet && scenePhase == .active
            && session.displayedProfile?.id.uuidString == model.walletID
            && model.path.last == .review && !model.reviewNeedsUpdate && submission == nil && !passcode
    }
    private var feeRecoveryTaskID: [String]? {
        guard feeRecoveryAllowed, recoveringFeeIntent == feeIntent, feeReceiveAddress == nil else { return nil }
        return feeIntent
    }
    private var feeFundingAddress: OathWalletAddress? {
        guard let holding = model.holding, let snapshot = model.snapshot,
              snapshot.wallet.id == model.walletID else { return nil }
        return OathReceiveAsset.feeAddress(for: holding, in: snapshot)
    }
    private var showsFeeFunding: Bool {
        (needsRefresh && reviewFailureKey == .sendNativeFeeRequired)
            || (busy && recoveringFeeIntent == feeIntent)
    }
    private func refreshFeeFunding() {
        guard feeRecoveryAllowed, recoveringFeeIntent == feeIntent, !busy, !hasQuote else { return }
        prepare()
    }

    private var feeFundingNotice: some View {
        Group {
            if let chain = model.chain {
                OathReceiveNetworkNotice(key: .sendNativeFeeShort, symbol: chain.ticker, chain: chain,
                                         isError: true, inlineLink: feeFundingLink(for: chain))
                    .multilineTextAlignment(.leading)
                    .tint(.primary)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.absoluteString == "oath-receive://network-fee", feeRecoveryAllowed,
                              feeFundingAddress != nil else { return .discarded }
                        presentFeeFunding()
                        return .handled
                    })
                    .accessibilityActions {
                        if feeFundingAddress != nil {
                            Button(strings.format(.sendReceiveFeeAsset, strings.invariant(chain.ticker), strings.invariant(chain.name))) {
                                presentFeeFunding()
                            }
                        }
                    }
                    .accessibilityIdentifier("send.receiveFeeAsset")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func feeFundingLink(for chain: OathImportChain) -> AttributedString? {
        guard feeFundingAddress != nil else { return nil }
        var link = AttributedString(strings.format(.sendReceiveFeeAsset, strings.invariant(chain.ticker), strings.invariant(chain.name)))
        link.link = URL(string: "oath-receive://network-fee")
        link.foregroundColor = .primary
        link.underlineStyle = Text.LineStyle(pattern: .dot, color: .gray.opacity(0.65))
        return link
    }

    private func presentFeeFunding() {
        guard feeRecoveryAllowed, let address = feeFundingAddress else { return }
        OathHaptics.shared.play(.navigate)
        feeReceiveAddress = address
    }

    private var receiptOutcome: SendSubmissionState.Outcome {
        if receiptHash == submission?.txid, let receiptState {
            return receiptState.presentationOutcome(broadcastAcknowledged: submission?.accepted == true)
        }
        return submission?.accepted == true ? .submitted : .checking
    }
    private var receiptTitle: OathStringKey {
        switch receiptOutcome {
        case .checking: .sendChecking
        case .submitted: .sendSubmitted
        case .confirmed: .wcTransactionConfirmed
        case .failed: .wcTransactionFailed
        case .cancelled: .wcTransactionCancelled
        case .replaced: .wcTransactionReplaced
        case .expired: .permissionExpired
        case .awaitingConfirmation: .assetReorged
        }
    }
    private var receiptDetail: OathStringKey? {
        switch receiptOutcome {
        case .checking: .sendCheckingDetail
        case .confirmed: .wcTransactionConfirmedDetail
        case .failed: .wcTransactionFailedDetail
        case .cancelled: .wcTransactionCancelledDetail
        case .awaitingConfirmation: .wcTransactionPendingDetail
        // The existing replacement prose is nonce-specific. UTXO replacements
        // have no nonce, so show the actual replacement link instead.
        case .submitted, .replaced, .expired: nil
        }
    }
    private var showsRecipientReceipt: Bool {
        receiptOutcome == .submitted || receiptOutcome == .confirmed
    }
    private var receiptStatus: OathStringKey {
        switch receiptOutcome {
        case .submitted, .awaitingConfirmation: .assetReorged
        case .confirmed: .assetConfirmed
        case .failed: .assetFailed
        case .cancelled: .assetCanceled
        case .replaced: .assetReplaced
        case .checking: .sendChecking
        case .expired: .permissionExpired
        }
    }
    private var receiptObservationID: String? {
        guard let submission, scenePhase == .active, session.isUnlocked else { return nil }
        return model.walletID + ":" + (model.chain?.rawValue ?? "") + ":" + submission.txid + ":" + receiptRetry.uuidString
    }

    private func observeReceipt(_ sent: OathBitcoinSubmission) async {
        guard let network = model.chain?.rawValue else { return }
        if receiptHash != sent.txid { receiptState = nil; receiptHash = sent.txid }
        receiptObservationFailed = false
        await OathDiagnostics.$chain.withValue(network) {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                while !Task.isCancelled, session.isUnlocked {
                    do {
                        let db = try await session.vault.database()
                        for try await progress in db.observeSendSubmission(walletID: model.walletID, networkID: network, hash: sent.txid) {
                            guard !Task.isCancelled, session.isUnlocked, submission?.txid == sent.txid else { return }
                            guard let progress else { return } // Removed wallet/reset; no invented outcome.
                            receiptState = progress
                            receiptObservationFailed = false
                            // Keep observing even a final state: a reorg can return
                            // the journal to pending and restart its existing worker.
                        }
                    } catch {
                        if error is CancellationError || Task.isCancelled { return }
                        OathDiagnostics.record(error, component: "send", operation: "observe_receipt", context: ["chain": network])
                        receiptObservationFailed = true
                    }
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return } // Observation/lifecycle cancellation, not a transaction failure.
                }
            }
        }
    }

    private var accountGuidance: SendAccountGuidance? {
        if needsRefresh {
            if model.supportsXrplSend { return xrpl.accountGuidance }
            if model.supportsStellarSend { return stellar.accountGuidance }
            if model.supportsTronSend { return tron.accountGuidance }
            if model.supportsPolkadotSend { return polkadot.accountGuidance }
            if model.supportsNearSend { return near.accountGuidance }
            if model.supportsSolanaSend { return solana.accountGuidance }
            return nil
        }
        // Priced account requirements have one row beside fees, not a second
        // general reserve warning that also appears for activated recipients.
        if model.supportsTronSend, let plan = tron.quote?.plan,
           plan.isContract, plan.recipientNeedsActivation == true {
            return .init(.tronTokenActivation, isBlocking: false)
        }
        return nil
    }

    private var accountCost: SendAccountCost? {
        guard !needsRefresh, !model.reviewNeedsUpdate else { return nil }
        if model.supportsXrplSend { return xrpl.quote?.plan.accountCost }
        if model.supportsStellarSend { return stellar.quote?.plan.accountCost }
        if model.supportsTronSend { return tron.quote?.plan.accountCost }
        if model.supportsSolanaSend { return solana.quote?.plan.accountCost }
        if model.supportsNearSend { return near.quote?.plan.accountCost }
        return nil
    }

    private func accountCostValue(_ cost: SendAccountCost) -> String {
        if cost.kind == .nearStorage { return nearMoney(cost.atomic) }
        let price: Decimal?
        switch cost.kind {
        case .xrpReserve: price = xrpl.gasPrice
        case .stellarReserve: price = stellar.gasPrice
        case .tronCreation: price = tron.gasPrice
        case .solanaReserve, .solanaTokenDeposit: price = solana.gasPrice
        case .nearStorage: price = near.gasPrice
        }
        guard let amount = UInt64(cost.atomic) else { return "—" }
        return suiMoney(amount, decimals: cost.decimals, symbol: cost.symbol, price: price)
    }

    private func accountCostRow(_ cost: SendAccountCost) -> some View {
        OathButton(feedback: .navigate) { accountHelp = cost.guidance } label: {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    accountCostLabel(cost)
                    Spacer(minLength: 0)
                    Text(accountCostValue(cost)).foregroundStyle(.primary).multilineTextAlignment(.trailing)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    accountCostLabel(cost)
                    Text(accountCostValue(cost)).foregroundStyle(.primary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.oathFont(.body).contentShape(Rectangle())
        }.buttonStyle(.plain).oathNeutralControl()
            .accessibilityHint(strings.text(.accountLearnMore))
            .accessibilityIdentifier("send.accountCost")
    }

    private func accountCostLabel(_ cost: SendAccountCost) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(strings.text(cost.titleKey))
                Image(systemName: "info.circle").accessibilityHidden(true)
            }.foregroundStyle(.secondary)
            if cost.inclusion == .payment {
                Text(strings.text(.accountCostIncluded)).oathFont(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func accountNotice(_ guidance: SendAccountGuidance) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(guidance.summary(strings: strings)).oathFont(.footnote)
                .foregroundStyle(guidance.isBlocking ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            OathButton(strings.text(.accountLearnMore), feedback: .navigate) { accountHelp = guidance }
                .buttonStyle(.borderless)
                .oathFont(.footnote, weight: .medium).oathNeutralControl()
                .accessibilityIdentifier("send.accountHelp.open")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func performAccountAction(_ action: SendAccountGuidance.Action) {
        guard session.isUnlocked, !session.resetting, !busy, submission == nil else { return }
        switch action {
        case .editAmount: model.path = [.recipient, .amount]
        case .editRecipient: model.path = [.recipient]
        case .refresh: prepare()
        }
    }

    private var reviewFailure: OathSendFailure? {
        if model.supportsEVMSend { return evm.failureMessage }
        if model.supportsArcSend { return arc.failureMessage }
        if model.supportsTonSend { return ton.failureMessage }
        if model.supportsSolanaSend { return solana.failureMessage }
        if model.supportsAptosSend { return aptos.failureMessage }
        if model.supportsThorchainSend { return thorchain.failureMessage }
        if model.supportsPolkadotSend { return polkadot.failureMessage }
        if model.supportsNearSend { return near.failureMessage }
        if model.supportsTronSend { return tron.failureMessage }
        if model.supportsStellarSend { return stellar.failureMessage }
        if model.supportsXrplSend { return xrpl.failureMessage }
        if model.supportsSuiSend { return sui.failureMessage }
        return bitcoin.failureMessage
    }

    private var reviewFailureKey: OathStringKey {
        if model.supportsBitcoinSend, bitcoin.needsMessageChange { return .sendMessageDoesNotFit }
        return reviewFailure?.key ?? (needsAmountChange ? .sendAdjustAmount : .sendPreparationFailed)
    }

    private var reviewFailureMessage: String {
        let key = reviewFailureKey
        if key == .sendNativeFeeRequired {
            return strings.format(key, strings.invariant(model.chain?.ticker ?? ""))
        }
        let message = strings.text(key)
        guard let code = reviewFailure?.code else { return message }
        return message + " (" + strings.invariant(code) + ")"
    }

    private var busy: Bool { model.supportsEVMSend ? evm.busy : model.supportsArcSend ? arc.busy : model.supportsTonSend ? ton.busy : model.supportsSolanaSend ? solana.busy : model.supportsAptosSend ? aptos.busy : model.supportsThorchainSend ? thorchain.busy : model.supportsPolkadotSend ? polkadot.busy : model.supportsNearSend ? near.busy : model.supportsTronSend ? tron.busy : model.supportsStellarSend ? stellar.busy : model.supportsXrplSend ? xrpl.busy : model.supportsSuiSend ? sui.busy : bitcoin.busy }
    private var needsRefresh: Bool { model.supportsEVMSend ? evm.needsRefresh : model.supportsArcSend ? arc.needsRefresh : model.supportsTonSend ? ton.needsRefresh : model.supportsSolanaSend ? solana.needsRefresh : model.supportsAptosSend ? aptos.needsRefresh : model.supportsThorchainSend ? thorchain.needsRefresh : model.supportsPolkadotSend ? polkadot.needsRefresh : model.supportsNearSend ? near.needsRefresh : model.supportsTronSend ? tron.needsRefresh : model.supportsStellarSend ? stellar.needsRefresh : model.supportsXrplSend ? xrpl.needsRefresh : model.supportsSuiSend ? sui.needsRefresh : bitcoin.needsRefresh }
    private var needsAmountChange: Bool { model.supportsEVMSend ? evm.needsAmountChange : model.supportsArcSend ? arc.needsAmountChange : model.supportsTonSend ? ton.needsAmountChange : model.supportsSolanaSend ? solana.needsAmountChange : model.supportsAptosSend ? aptos.needsAmountChange : model.supportsThorchainSend ? thorchain.needsAmountChange : model.supportsPolkadotSend ? polkadot.needsAmountChange : model.supportsNearSend ? near.needsAmountChange : model.supportsTronSend ? tron.needsAmountChange : model.supportsStellarSend ? stellar.needsAmountChange : model.supportsXrplSend ? xrpl.needsAmountChange : model.supportsSuiSend ? sui.needsAmountChange : bitcoin.needsAmountChange }
    private var passcode: Bool { model.supportsEVMSend ? evm.passcode : model.supportsArcSend ? arc.passcode : model.supportsTonSend ? ton.passcode : model.supportsSolanaSend ? solana.passcode : model.supportsAptosSend ? aptos.passcode : model.supportsThorchainSend ? thorchain.passcode : model.supportsPolkadotSend ? polkadot.passcode : model.supportsNearSend ? near.passcode : model.supportsTronSend ? tron.passcode : model.supportsStellarSend ? stellar.passcode : model.supportsXrplSend ? xrpl.passcode : model.supportsSuiSend ? sui.passcode : bitcoin.passcode }
    private var submission: OathBitcoinSubmission? { model.supportsEVMSend ? evm.submission : model.supportsArcSend ? arc.submission : model.supportsTonSend ? ton.submission : model.supportsSolanaSend ? solana.submission : model.supportsAptosSend ? aptos.submission : model.supportsThorchainSend ? thorchain.submission : model.supportsPolkadotSend ? polkadot.submission : model.supportsNearSend ? near.submission : model.supportsTronSend ? tron.submission : model.supportsStellarSend ? stellar.submission : model.supportsXrplSend ? xrpl.submission : model.supportsSuiSend ? sui.submission : bitcoin.submission }
    private var hasQuote: Bool { model.supportsEVMSend ? evm.quote != nil : model.supportsArcSend ? arc.quote != nil : model.supportsTonSend ? ton.quote != nil : model.supportsSolanaSend ? solana.quote != nil : model.supportsAptosSend ? aptos.quote != nil : model.supportsThorchainSend ? thorchain.quote != nil : model.supportsPolkadotSend ? polkadot.quote != nil : model.supportsNearSend ? near.quote != nil : model.supportsTronSend ? tron.quote != nil : model.supportsStellarSend ? stellar.quote != nil : model.supportsXrplSend ? xrpl.quote != nil : model.supportsSuiSend ? sui.quote != nil : bitcoin.quote != nil }
    private var noticeBinding: Binding<OathStringKey?> { model.supportsEVMSend ? $evm.notice : model.supportsArcSend ? $arc.notice : model.supportsTonSend ? $ton.notice : model.supportsSolanaSend ? $solana.notice : model.supportsAptosSend ? $aptos.notice : model.supportsThorchainSend ? $thorchain.notice : model.supportsPolkadotSend ? $polkadot.notice : model.supportsNearSend ? $near.notice : model.supportsTronSend ? $tron.notice : model.supportsStellarSend ? $stellar.notice : model.supportsXrplSend ? $xrpl.notice : model.supportsSuiSend ? $sui.notice : $bitcoin.notice }
    private func send(digits: [UInt8]? = nil) {
        if model.supportsEVMSend { evm.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsArcSend { arc.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsTonSend { ton.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsSolanaSend { solana.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsThorchainSend { thorchain.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsAptosSend { aptos.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsPolkadotSend { polkadot.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsNearSend { near.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsTronSend { tron.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsStellarSend { stellar.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsXrplSend { xrpl.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else if model.supportsSuiSend { sui.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
        else { bitcoin.send(session:session,digits:digits,reason:strings.text(.sendAuthorize)) }
    }
    private func prepare() {
        if model.supportsEVMSend { evm.prepare(model:model,session:session) }
        else if model.supportsArcSend { arc.prepare(model:model,session:session) }
        else if model.supportsTonSend { ton.prepare(model:model,session:session) }
        else if model.supportsSolanaSend { solana.prepare(model:model,session:session) }
        else if model.supportsThorchainSend { thorchain.prepare(model:model,session:session) }
        else if model.supportsAptosSend { aptos.prepare(model:model,session:session) }
        else if model.supportsPolkadotSend { polkadot.prepare(model:model,session:session) }
        else if model.supportsNearSend { near.prepare(model:model,session:session) }
        else if model.supportsTronSend { tron.prepare(model:model,session:session) }
        else if model.supportsStellarSend { stellar.prepare(model:model,session:session) }
        else if model.supportsXrplSend { xrpl.prepare(model:model,session:session) }
        else if model.supportsSuiSend { sui.prepare(model:model,session:session) }
        else { bitcoin.prepare(model:model,session:session,forceRefresh:true) }
    }
    private func suiMoney(_ atomic: UInt64, decimals: Int, symbol: String, price: Decimal?) -> String {
        let units = OathSendAmount.units(String(atomic),decimals:decimals) ?? "0"
        if let price, price > 0, let value = Decimal(string:units,locale:Locale(identifier:"en_US_POSIX")) {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((value*price))
        }
        return strings.invariant(units+" "+symbol)
    }
    private func suiAssetMoney(_ atomic: UInt64) -> String {
        suiMoney(atomic,decimals:model.holding?.decimals ?? 9,symbol:model.holding?.symbol ?? "SUI",price:model.reviewPrice)
    }
    private var reviewAmounts: SendReviewAmounts? {
        func amounts(_ amount: String, reference: String, fee: String, nativeDecimals: Int, nativeSymbol: String,
                     debit: String? = nil, cost: String? = nil) -> SendReviewAmounts {
            .init(amount: amount, assetDebit: debit, decimals: model.holding?.decimals ?? nativeDecimals,
                  symbol: model.holding?.symbol ?? nativeSymbol, native: reference == "native", fee: fee,
                  nativeCost: cost, nativeDecimals: nativeDecimals, nativeSymbol: nativeSymbol)
        }
        if model.supportsEVMSend { return evm.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.fee), nativeDecimals: 18, nativeSymbol: p.network.symbol) } }
        if model.supportsArcSend { return arc.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.fee), nativeDecimals: 18, nativeSymbol: "USDC") } }
        if model.supportsTonSend { return ton.quote.map { let p = $0.plan; return amounts(String(p.amount), reference: p.reference, fee: String(p.fee), nativeDecimals: 9, nativeSymbol: "GRAM") } }
        if model.supportsSolanaSend { return solana.quote.map { let p = $0.plan; return amounts(String(p.amount), reference: p.reference, fee: String(p.transactionFee), nativeDecimals: 9, nativeSymbol: "SOL", cost: String(p.fee)) } }
        if model.supportsThorchainSend { return thorchain.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.fee), nativeDecimals: 8, nativeSymbol: "RUNE") } }
        if model.supportsAptosSend { return aptos.quote.map { let p = $0.plan; return amounts(String(p.amount), reference: p.reference, fee: String(p.fee), nativeDecimals: 8, nativeSymbol: "APT") } }
        if model.supportsPolkadotSend { return polkadot.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: p.fee, nativeDecimals: 10, nativeSymbol: "DOT") } }
        if model.supportsNearSend { return near.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: p.fee, nativeDecimals: 24, nativeSymbol: "NEAR", cost: p.reference == "native" ? p.fee : p.nativeDebit) } }
        if model.supportsTronSend { return tron.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.feeExcludingAccountCreation), nativeDecimals: 6, nativeSymbol: "TRX", cost: String(p.fee)) } }
        if model.supportsStellarSend { return stellar.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.fee), nativeDecimals: 7, nativeSymbol: "XLM") } }
        if model.supportsXrplSend { return xrpl.quote.map { let p = $0.plan; return amounts(p.amount, reference: p.reference, fee: String(p.fee), nativeDecimals: 6, nativeSymbol: "XRP", debit: p.assetDebit) } }
        if model.supportsSuiSend { return sui.quote.map { let p = $0.plan; return amounts(String(p.amount), reference: p.reference, fee: String(p.estimatedFee), nativeDecimals: 9, nativeSymbol: "SUI") } }
        return bitcoin.quote.map { let p = $0.plan; return amounts(String(p.recipientAmount), reference: "native", fee: String(p.fee), nativeDecimals: 8, nativeSymbol: model.holding?.symbol ?? "BTC") }
    }
    private var nativeFeePrice: Decimal? {
        if model.supportsEVMSend { return evm.gasPrice }
        if model.supportsArcSend { return arc.gasPrice }
        if model.supportsTonSend { return ton.gasPrice }
        if model.supportsSolanaSend { return solana.gasPrice }
        if model.supportsThorchainSend { return thorchain.gasPrice }
        if model.supportsAptosSend { return aptos.gasPrice }
        if model.supportsPolkadotSend { return polkadot.gasPrice }
        if model.supportsNearSend { return near.gasPrice }
        if model.supportsTronSend { return tron.gasPrice }
        if model.supportsStellarSend { return stellar.gasPrice }
        if model.supportsXrplSend { return xrpl.gasPrice }
        if model.supportsSuiSend { return sui.gasPrice }
        return model.reviewPrice
    }
    private var feeValue: String? {
        guard let amount = reviewAmounts?.fee else { return nil }
        if let value = amount.value(price: nativeFeePrice) {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money(value)
        }
        return strings.invariant(amount.units + " " + amount.symbol)
    }
    private var totalValue: String? {
        guard let amounts = reviewAmounts else { return nil }
        if let value = amounts.totalValue(assetPrice: model.reviewPrice, nativePrice: nativeFeePrice) {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money(value)
        }
        return amounts.totals.map { strings.invariant($0.units + " " + $0.symbol) }.joined(separator: " + ")
    }

    private func xrplAssetMoney(_ atomic: String) -> String {
        let units = OathSendAmount.units(atomic,decimals:model.holding?.decimals ?? 6) ?? "—"
        if let price = model.reviewPrice, let value = Decimal(string:units,locale:Locale(identifier:"en_US_POSIX")), !(value*price).isNaN {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((value*price))
        }
        return strings.invariant(units+" "+(model.holding?.symbol ?? "XRP"))
    }









    private func nearMoney(_ atomic:String) -> String {
        let units=OathSendAmount.units(atomic,decimals:24) ?? "—"
        if let price=near.gasPrice,let value=Decimal(string:units,locale:Locale(identifier:"en_US_POSIX")),!(value*price).isNaN {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((value*price))
        }
        return strings.invariant(units+" NEAR")
    }

    private func polkadotMoney(_ atomic:String) -> String {
        let units=OathSendAmount.units(atomic,decimals:10) ?? "—"
        if let price=polkadot.gasPrice,let value=Decimal(string:units,locale:Locale(identifier:"en_US_POSIX")),!(value*price).isNaN {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((value*price))
        }
        return strings.invariant(units+" DOT")
    }

    private var canSend: Bool {
        model.supportsSend && session.isUnlocked && !session.resetting && hasQuote &&
            !busy && !needsRefresh && !model.reviewNeedsUpdate && !passcode && submission == nil
    }
    private var isSubmitting: Bool { busy && hasQuote }
    private var isQuotePending: Bool {
        model.supportsSend && !hasQuote &&
            (busy || (!needsRefresh && !model.reviewNeedsUpdate))
    }
    private var sendIcon: String? {
        session.security.biometricsEnabled && !session.biometricRepairNeeded ? biometricSymbol : nil
    }
    private var recipientAddress: String { (model.supportsEVMSend ? evm.quote?.plan.recipient : model.supportsArcSend ? arc.quote?.plan.recipient : model.supportsTonSend ? ton.quote?.plan.recipient : model.supportsSolanaSend ? solana.quote?.plan.recipient : model.supportsAptosSend ? aptos.quote?.plan.recipient : model.supportsThorchainSend ? thorchain.quote?.plan.recipient : model.supportsPolkadotSend ? polkadot.quote?.plan.recipient : model.supportsNearSend ? near.quote?.plan.recipient : model.supportsTronSend ? tron.quote?.plan.recipient : model.supportsStellarSend ? stellar.quote?.plan.recipient : model.supportsXrplSend ? xrpl.quote?.plan.recipient : model.supportsSuiSend ? sui.quote?.plan.recipient : bitcoin.quote?.plan.recipient) ?? model.address }

    private var units: String? {
        if let amounts = reviewAmounts { return amounts.sent.units }
        guard let raw = model.reviewAtomic, let holding = model.holding else { return nil }
        return OathSendAmount.units(raw, decimals: holding.decimals)
    }
    private var native: String { strings.invariant((units ?? "—") + " " + (model.holding?.symbol ?? "")) }
    private var fiat: String? {
        guard let units, let value = Decimal(string: units, locale: Locale(identifier: "en_US_POSIX")),
              let price = model.reviewPrice, !(value * price).isNaN else { return nil }
        return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((value * price))
    }

    private var confirmTitle: OathStringKey { model.xrplAccountClosure != nil ? .xrplCloseConfirm : .sendConfirmAndSend }

    var body: some View {
        ZStack {
            if let submission {
                result(submission)
            } else if passcode {
                OathSecretPasscodePage(session: session, busy: busy, notice: noticeBinding,
                    title: confirmTitle, identifier: "send.passcode") { digits in
                    send(digits: digits)
                }
            } else {
                review
            }
        }
        .animation(reduceMotion ? nil : .default, value: submission != nil)
        .background {
            if passcode && submission == nil {
                Color.clear.onAppear { sheetHeight = nil }
            } else {
                // Keep the reviewed height until the first receipt layout is ready.
                OathNavigationSheetDetentAnchor(contentHeight: submission == nil ? reviewHeight : receiptHeight ?? reviewHeight,
                                               reduceMotion: reduceMotion, onMeasuredHeight: { sheetHeight = $0 })
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .navigationTitle(strings.text(submission == nil ? .sendReview : receiptTitle))
        .task(id: receiptObservationID) {
            guard receiptObservationID != nil, let submission else { return }
            await observeReceipt(submission)
        }
        .onChange(of: feeRecoveryObservation, initial: true) { _, state in
            if state.intent != recoveringFeeIntent { recoveringFeeIntent = nil }
            if !state.busy {
                if state.needsRefresh && state.failure == .sendNativeFeeRequired {
                    recoveringFeeIntent = state.intent
                } else if state.hasQuote || (state.needsRefresh && !OathSendFailure.canRetryFeeCheck(after: state.failure)) {
                    recoveringFeeIntent = nil
                }
            }
        }
        .task(id: feeRecoveryTaskID) {
            guard let intent = feeRecoveryTaskID else { return }
            await OathDiagnostics.$chain.withValue(model.chain?.id) {
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    await SendFeeFundingRecovery.run(state: {
                        guard feeRecoveryTaskID == intent, !hasQuote else { return .stopped }
                        return busy ? .preparing : .waiting
                    }, refresh: { refreshFeeFunding() })
                }
            }
        }
        .sheet(item: $feeReceiveAddress, onDismiss: { refreshFeeFunding() }) { address in
            OathReceiveSheet(address: address, session: session, allowsAddressChoice: false)
                .oathLanguage(strings.language)
        }
        .onChange(of: feeRecoveryAllowed) { _, allowed in
            if !allowed { feeReceiveAddress = nil }
        }
        .toolbar {
            if submission != nil {
                OathToolbarAction(title: .done, kind: .navigation,
                                  isEnabled: true, isWorking: false,
                                  identifier: "send.result.done", action: onClose)
            } else if !passcode {
                OathToolbarAction(title: confirmTitle, icon: sendIcon, kind: .transaction,
                                      progressLabel: isQuotePending ? .sendLoadingFee : .sendSending,
                                      isEnabled: canSend, isWorking: isQuotePending || isSubmitting,
                                      identifier: "send.submit") {
                    send()
                }
            }
        }
        .task {
            // Capability probing does not prompt for authentication. Unavailable
            // or locked-out biometrics are expected; submit owns passcode fallback.
            let context = LAContext()
            _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            switch context.biometryType {
            case .faceID: biometricSymbol = "faceid"
            case .touchID: biometricSymbol = "touchid"
            default: biometricSymbol = nil
            }
            context.invalidate()
        }
        .sheet(item: $accountHelp, onDismiss: {
            let action = pendingAccountAction
            pendingAccountAction = nil
            if let action { performAccountAction(action) }
        }) { guidance in
            OathSendAccountHelp(guidance: guidance) { action in
                pendingAccountAction = action
                accountHelp = nil
            }.oathLanguage(strings.language)
        }
        .onChange(of: session.isUnlocked) { _, unlocked in
            if !unlocked { pendingAccountAction = nil; accountHelp = nil }
        }
        .sheet(isPresented: $showsAddress) {
            OathWalletSheet(title: .contactAddress) {
                OathAddressText(address: recipientAddress, identifier: "send.recipient.fullAddress")
                    .padding(.vertical, 16)
            }.oathLanguage(strings.language)
        }
        .sheet(isPresented: $showsAddContact) {
            if let networkID = model.holding?.networkID {
                OathSendContactSheet(networkID: networkID, address: recipientAddress,
                                     memo: recipientContactMemo, memoType: recipientContactMemoType,
                                     isAllowed: session.isUnlocked && !session.resetting) {
                    contactLookupRetry = UUID()
                    showsAddContact = false
                }
            }
        }
        .sheet(isPresented: $showsMessage) {
            NavigationStack {
                ScrollView {
                    Text(String(decoding: model.reviewOptions.message, as: UTF8.self))
                        .oathFont(.body).textSelection(.enabled).padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle(strings.text(.sendOnChainMessage)).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { OathDoneButton { showsMessage = false } } }
            }.oathNativeLocalization()
        }
        .navigationBarBackButtonHidden(isSubmitting || submission != nil)
    }

    private var review: some View {
        ScrollView {
            VStack(spacing: 28) {
                hero
                VStack(spacing: 20) {
                    detail(.transactionFrom, value: session.walletName(model.snapshot?.wallet, strings: strings))
                    recipient
                    detail(.tokenNetwork, value: model.chain?.name ?? "")
                    if let note = model.paymentNote {
                        Text(note).oathFont(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let memo = model.memoKind, !model.memo.isEmpty { detail(model.supportsStellarSend ? model.stellarMemoLabel : memo, value: model.memo) }
                    if model.supportsBitcoinSend {
                        if let chain = model.chain.flatMap({ UTXONetwork(rawValue: $0.rawValue) }), BitcoinSendOptions.supportsRBF(chain) {
                            detail(.sendRBF, value: strings.text(model.reviewOptions.replaceable ? .sendOptionOn : .sendOptionOff))
                        }
                        if !model.reviewOptions.message.isEmpty {
                            OathButton(feedback: .navigate) { showsMessage = true } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(strings.text(.sendOnChainMessage)).foregroundStyle(.secondary)
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.footnote)
                                    }
                                    Text(String(decoding: model.reviewOptions.message, as: UTF8.self))
                                        .lineLimit(3).multilineTextAlignment(.leading)
                                }.oathFont(.body).frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).oathNeutralControl()
                        }
                    }
                    OathHairline()
                    feeDetail(.transactionNetworkFee, value: feeValue)
                    if let cost = accountCost { accountCostRow(cost) }
                    if model.supportsSolanaSend, let storage = solana.quote?.plan.multisig?.storageRent {
                        feeDetail(.multisigSolanaStorage, value: suiMoney(storage, decimals: 9, symbol: "SOL", price: solana.gasPrice))
                        Text(strings.text(.multisigSolanaTransferFeeDetail)).oathFont(.footnote).foregroundStyle(.secondary)
                    }
                    feeDetail(.sendTotal, value: totalValue)
                    if model.supportsTonSend, let plan = ton.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(String(plan.remaining)))
                        if plan.amount < plan.requestedAmount { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }

                    if model.supportsSolanaSend, let plan = solana.quote?.plan {
                        if plan.receivedAmount<plan.amount { detail(.solanaRecipientReceives,value:xrplAssetMoney(String(plan.receivedAmount))) }
                        detail(.sendRemaining, value: xrplAssetMoney(String(plan.remaining)))
                        if plan.amount < plan.requestedAmount { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsEVMSend, let plan=evm.quote?.plan {
                        detail(.sendRemaining,value:xrplAssetMoney(plan.remaining))
                        if EVMSendAmount.less(plan.amount,plan.requestedAmount) { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsArcSend, let plan = arc.quote?.plan {
                        detail(.sendRemaining,value:xrplAssetMoney(plan.remaining))
                        Text(strings.text(.arcFeeMaximum)).oathFont(.footnote).foregroundStyle(.secondary)
                        if ArcSendAmount.less(plan.amount,plan.requestedAmount) { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsAptosSend, let plan = aptos.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(String(plan.remaining)))
                        if plan.amount < plan.requestedAmount { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsThorchainSend, let plan = thorchain.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(String(plan.remaining)))
                        if ThorchainSendAmount.less(plan.amount,plan.requestedAmount) { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsPolkadotSend, let plan = polkadot.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(plan.remaining))
                        if let minimum = plan.minimumNativeBalance {
                            Text(strings.format(.receiveAccountReserve, strings.invariant("Polkadot"), strings.invariant((OathSendAmount.units(minimum,decimals:10) ?? "—")+" DOT"))).oathFont(.footnote).foregroundStyle(.secondary)
                        }
                        if EVMSendAmount.less(plan.amount,plan.requestedAmount) { Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsNearSend, let plan = near.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(plan.remaining))
                        if plan.storageDeposit == "0" { Text(strings.text(.nearFeeNotice)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsTronSend, let plan = tron.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(plan.remaining))
                    }
                    if model.supportsStellarSend, let plan = stellar.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(plan.remaining))
                        if plan.kind == .contract { Text(strings.text(.stellarFeeMaximum)).oathFont(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.supportsXrplSend, let plan = xrpl.quote?.plan {
                        detail(.sendRemaining, value: xrplAssetMoney(plan.remaining))
                        if plan.tokenFee != "0" { detail(.xrplTokenFee, value: xrplAssetMoney(plan.tokenFee)) }
                        if plan.closesAccount {
                            Text(strings.text(.xrplCloseWarning)).oathFont(.footnote).foregroundStyle(.red)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if model.supportsSuiSend, let plan = sui.quote?.plan {
                        detail(.sendRemaining, value: suiAssetMoney(plan.remaining))
                        if plan.deductedFromAmount > 0 {
                            Text(strings.text(.suiGasReserved)).oathFont(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if model.supportsBitcoinSend, let plan = bitcoin.quote?.plan {
                        detail(.sendRemaining, value: money(plan.remainingBalance))
                        if plan.deductedFromAmount > 0 {
                            Text(strings.text(.sendFeeAdjusted)).oathFont(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !busy, let guidance = accountGuidance, !guidance.isBlocking {
                    accountNotice(guidance)
                }
                if model.reviewNeedsUpdate {
                    Label(strings.text(.sendReviewChanged), systemImage: "exclamationmark.circle")
                        .oathFont(.footnote).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 16) {
                    if model.supportsSend {
                        if showsFeeFunding {
                            feeFundingNotice
                        } else if !busy && needsRefresh {
                            if let guidance = accountGuidance {
                                accountNotice(guidance)
                                OathActionButton(title: strings.text(guidance.actionTitle), appearance: .secondary) {
                                    performAccountAction(guidance.action)
                                }
                                if guidance.action == .editRecipient {
                                    OathButton(strings.text(.sendRefreshQuote)) { prepare() }
                                        .buttonStyle(.borderless).oathNeutralControl()
                                }
                            } else {
                                Text(reviewFailureMessage).oathFont(.footnote).foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                OathActionButton(title: strings.text((thorchain.needsRecipientChange || aptos.needsRecipientChange || xrpl.needsRecipientChange) ? .sendChangeAddress : needsAmountChange ? .sendEditAmount : .tryAgain), appearance: .secondary) {
                                    if thorchain.needsRecipientChange || aptos.needsRecipientChange || xrpl.needsRecipientChange { model.path = [.recipient] }
                                    else if needsAmountChange { model.path = [.recipient, .amount] }
                                    else { prepare() }
                                }
                            }
                        }
                    } else {
                        Text(strings.text(.sendNotAvailable)).oathFont(.footnote).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.oathActionArea(existingInset: 20)

            }.padding(.horizontal, 20).padding(.vertical, 28)
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height.isFinite, height > 0 { reviewHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .oathInteractionBlocked(isSubmitting)
        .accessibilityIdentifier("send.review")
    }

    private func money(_ sats: Int64) -> String {
        let amount = Decimal(sats) / 100_000_000
        if let price = model.reviewPrice {
            return OathAssetAmountFormat(locale: strings.language.locale, selectedCurrencyCode: model.reviewCurrency ?? model.currency).money((amount * price))
        }
        return strings.invariant((OathSendAmount.units(String(sats), decimals: 8) ?? "—") + (model.chain == .dogecoin ? " DOGE" : model.chain == .litecoin ? " LTC" : model.chain == .bitcoincash ? " BCH" : " BTC"))
    }

    private func result(_ submission: OathBitcoinSubmission) -> some View {
        let journal = receiptHash == submission.txid ? receiptState : nil
        return ScrollView {
            VStack(spacing: 0) {
                receiptHero
                OathHairline()
                VStack(spacing: 0) {
                    receiptRecipient
                    OathSendReviewDetail(title: strings.text(.sendSubmittedAt)) {
                        Text(verbatim: journal?.submittedAt?.formatted(Date.FormatStyle(
                            date: .abbreviated, time: .shortened, locale: strings.language.locale, timeZone: timeZone
                        )) ?? "—")
                        .monospacedDigit().accessibilityIdentifier("send.result.submittedAt")
                    }.frame(minHeight: 44)
                    OathSendReviewDetail(title: strings.text(.transactionStatus)) {
                        HStack(spacing: 6) {
                            resultSymbol(outcome: receiptOutcome).accessibilityHidden(true)
                            Text(strings.text(receiptStatus))
                        }
                    }.frame(minHeight: 44)
                }.padding(.vertical, 4)
                OathHairline()
                VStack(spacing: 12) {
                    if !showsRecipientReceipt, let receiptDetail {
                        Text(strings.text(receiptDetail)).oathFont(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    if receiptOutcome == .failed {
                        OathButton(feedback: .navigate) {
                            openURL(OathSupportLinks.contact)
                        } label: {
                            OathActionLabel(title: strings.text(.sendContactSupport))
                        }
                        .oathActionStyle(.secondary)
                        .accessibilityIdentifier("send.result.contactSupport")
                    }
                    if showsRecipientReceipt, contactLookupFailed {
                        Text(strings.text(.contactsLoadFailed)).oathFont(.footnote).foregroundStyle(.red)
                        OathButton(strings.text(.tryAgain)) { contactLookupRetry = UUID() }
                            .buttonStyle(.borderless).oathNeutralControl()
                    }
                    if receiptObservationFailed {
                        Text(strings.text(.refreshFailed)).oathFont(.footnote).foregroundStyle(.secondary)
                        OathButton(strings.text(.tryAgain)) { receiptRetry = UUID() }
                            .buttonStyle(.borderless).oathNeutralControl()
                    }
                    if let replacement = journal?.replacementHash ?? submission.replacementHash,
                       [.cancelled, .replaced].contains(receiptOutcome),
                       let url = model.chain?.transactionExplorerURL(hash: replacement) {
                        OathBottomAction(title: strings.text(.transactionReplacement), identifier: "send.result.replacement",
                                         appearance: .secondary) { openURL(url) }
                    }
                    if let url = model.chain?.transactionExplorerURL(hash: submission.txid) {
                        OathActionButton(title: strings.text(.transactionViewExplorer), icon: "arrow.up.right",
                                         appearance: .secondary) { openURL(url) }
                            .accessibilityIdentifier("send.result.explorer")
                    }
                }.padding(.top, 16)
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            .frame(maxWidth: 600).frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height.isFinite, height > 0 { receiptHeight = height }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Keep address-book observation alive across submitted -> confirmed so
        // an unsaved address does not briefly lose its dotted link.
        .task(id: "\(submission.txid)-\(showsRecipientReceipt)-\(contactLookupRetry)") {
            if showsRecipientReceipt { await observeRecipientContact() }
        }
        .task(id: "\(submission.txid)-\(receiptOutcome)-\(scenePhase == .active)") {
            let outcome = receiptOutcome
            guard scenePhase == .active, outcome != .checking, outcome != .awaitingConfirmation else { return }
            let key = submission.txid + ":" + outcome.rawValue
            guard !receiptFeedbackStates.contains(key) else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            receiptFeedbackStates.insert(key)
            OathHaptics.shared.play(outcome == .submitted || outcome == .confirmed ? .success : .warning)
        }
        .accessibilityIdentifier("send.result")
    }

    private var receiptHero: some View {
        VStack(spacing: 9) {
            if let holding = model.holding {
                OathSendLogo(holding: holding, size: 51, showsChainBadge: false)
            }
            if let fiatAmount = fiat {
                OathButton(feedback: .selection) { showsTokenAmountFirst.toggle() } label: {
                    VStack(spacing: 3) {
                        receiptAmount(showsTokenAmountFirst ? native : fiatAmount, token: showsTokenAmountFirst)
                        HStack(spacing: 5) {
                            Text(verbatim: showsTokenAmountFirst ? fiatAmount : native)
                            Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
                        }.oathFont(.subheadline).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(strings.text(.sendSwitchUnit))
                .accessibilityIdentifier("send.result.switchUnit")
            } else {
                receiptAmount(native, token: true)
            }
            if let chain = model.chain {
                Text(verbatim: chain.name).oathFont(.footnote).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 12).padding(.bottom, 20)
    }

    private var receiptRecipient: some View {
        let recipient = recipientAddress
        // CashAddr's network prefix stays in the transfer; omit it only from
        // this receipt's visible and spoken address before shortening it.
        let cashPrefix = "bitcoincash:"
        let address = model.chain == .bitcoincash && recipient.lowercased().hasPrefix(cashPrefix)
            ? String(recipient.dropFirst(cashPrefix.count)) : recipient
        let compactAddress = address.count > 24 ? String(address.prefix(12)) + "…" + String(address.suffix(8)) : address
        return OathSendReviewDetail(title: strings.text(.sendRecipient)) {
            let canAdd = showsRecipientReceipt && savedRecipient == false
            OathButton(feedback: .navigate) {
                if canAdd { presentContactEditor() } else { showsAddress = true }
            } label: {
                Text(verbatim: strings.invariant(compactAddress))
                    .underline(pattern: .dot, color: .gray.opacity(0.65))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.invariant(address))
            .accessibilityHint(strings.text(canAdd ? .addContact : .sendShowAddress))
            .accessibilityIdentifier("send.result.message")
        }
    }

    private func receiptAmount(_ value: String, token: Bool) -> some View {
        Text(verbatim: value)
            .oathFont(.largeTitle, weight: .semibold, size: token ? receiptAmountSize * 0.68 : receiptAmountSize)
            .monospacedDigit().lineLimit(2).minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func resultSymbol(outcome: SendSubmissionState.Outcome) -> some View {
        let symbol: String = switch outcome {
        case .submitted: "clock"
        case .confirmed: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        case .cancelled: "xmark.circle"
        case .expired: "clock.badge.exclamationmark"
        case .replaced: "arrow.triangle.2.circlepath"
        case .checking, .awaitingConfirmation: "clock.arrow.circlepath"
        }
        let color: Color = switch outcome {
        case .submitted, .confirmed, .checking, .awaitingConfirmation: OathOnboardingColors.blue
        case .failed: .red
        case .cancelled, .replaced, .expired: .orange
        }
        // Keep one Image identity across states so SF Symbols can animate status changes.
        return Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(color)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace.downUp.wholeSymbol, options: .nonRepeating))
            .symbolEffectsRemoved(reduceMotion)
    }

    private func presentContactEditor() {
        guard savedRecipient == false, session.isUnlocked, !session.resetting else { return }
        showsAddContact = true
    }

    private var recipientContactMemo: String {
        if model.supportsXrplSend {
            if let plan = xrpl.quote?.plan { return plan.destinationTag.map { String($0) } ?? "" }
            return model.memo
        }
        if model.supportsStellarSend { return stellar.quote?.plan.memo.value ?? model.memo }
        return ""
    }

    private var recipientContactMemoType: String? {
        model.supportsStellarSend ? (stellar.quote?.plan.memo.type ?? model.stellarMemoType).rawValue : nil
    }

    private func observeRecipientContact() async {
        #if DEBUG && targetEnvironment(simulator)
        if OathSendResultVisualFixture.enabled { savedRecipient = true; return }
        #endif
        savedRecipient = nil; contactLookupFailed = false
        guard let networkID = model.holding?.networkID else { return }
        await OathDiagnostics.$chain.withValue(networkID) {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                do {
                    let database = try await OathDataEnvironment.shared.database()
                    for try await saved in database.observeContactAddress(networkID: networkID, address: recipientAddress,
                        memo: recipientContactMemo, memoType: recipientContactMemoType) {
                        try Task.checkCancellation()
                        savedRecipient = saved
                    }
                } catch is CancellationError { }
                catch {
                    OathDiagnostics.record(error, component: "contacts", operation: "observe_sent_recipient")
                    if !Task.isCancelled { savedRecipient = nil; contactLookupFailed = true }
                }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 14) {
            if let holding = model.holding { OathSendLogo(holding: holding, size: 40) }
            Text(strings.text(.sendYoureSending)).oathFont(.body).foregroundStyle(.secondary)
            Text(fiat ?? native).oathFont(.largeTitle, weight: .medium, size: 46)
                .lineLimit(2).minimumScaleFactor(0.5).multilineTextAlignment(.center)
            Text(fiat == nil ? strings.text(.assetPriceUnavailable) : native)
                .oathFont(.title3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private var recipient: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            Text(strings.text(.transactionTo)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            OathButton(feedback: .navigate) { showsAddress = true } label: {
                Text(recipientAddress)
                    .underline(pattern: .dot, color: .gray.opacity(0.65))
                    .lineLimit(1).truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.primary)
                .accessibilityLabel(strings.text(.transactionTo))
                .accessibilityValue(recipientAddress)
                .accessibilityHint(strings.text(.sendShowAddress))
                .accessibilityIdentifier("send.recipient.showAddress")
        }.oathFont(.body)
    }

    @ViewBuilder private func feeDetail(_ key: OathStringKey, value: String?) -> some View {
        if isQuotePending {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text(strings.text(key)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                OathSendFeePlaceholder()
            }.oathFont(.body)
        } else {
            detail(key, value: value ?? "—")
        }
    }

    private func detail(_ key: OathStringKey, value: String) -> some View {
        OathSendReviewDetail(title: strings.text(key)) { Text(value) }
    }
}

/// Shared review rows keep labels, values and larger-text wrapping consistent
/// across transfers and swap requests. The containing list owns row spacing.
struct OathSendReviewDetail<Value: View>: View {
    let title: String
    let value: Value
    let fitsSingleLine: Bool

    init(title: String, fitsSingleLine: Bool = false, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
        self.fitsSingleLine = fitsSingleLine
    }

    var body: some View {
        Group {
            if fitsSingleLine {
                horizontal
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                ViewThatFits(in: .horizontal) {
                    horizontal.fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).foregroundStyle(.secondary)
                        value.multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.oathFont(.body)
    }

    private var horizontal: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            value.multilineTextAlignment(.trailing)
        }
    }
}

/// A native SwiftUI placeholder exists only while a quote is pending. Motion
/// pauses with the scene and respects Reduce Motion; a failed quote never keeps
/// animating indefinitely instead of offering the existing retry action.
private struct OathSendFeePlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.oathLocalizer) private var strings
    @ScaledMetric(relativeTo: .body) private var height = 20.0

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(uiColor: .tertiarySystemFill))
            .overlay {
                if !reduceMotion && scenePhase == .active {
                    GeometryReader { geometry in
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.08), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geometry.size.width * 0.6)
                            .phaseAnimator([false, true]) { content, across in
                                content.offset(x: (layoutDirection == .rightToLeft ? -1 : 1) *
                                    (across ? geometry.size.width : -geometry.size.width * 0.6))
                            } animation: { across in
                                .linear(duration: across ? 1.2 : 0)
                            }
                    }
                }
            }
            .frame(width: 110, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(strings.text(.sendLoadingFee))
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Renders the production receipt with synthetic journal states. No transfer is prepared or sent.
struct OathSendResultVisualFixture: View {
    static var state: String { UserDefaults.standard.string(forKey: "oath.sendResultFixture") ?? "" }
    static var enabled: Bool { ["transitions", "review", "submitted", "confirmed", "failed", "canceled", "replaced", "expired"].contains(state) }
    static let hash = "0x" + String(repeating: "1", count: 64)
    let session: OathWalletSession
    @State private var presented = false
    @State private var sheetHeight: CGFloat?
    @State private var draft = OathSendModel.resultVisualFixture()
    @State private var transfer = OathEVMSendModel()

    var body: some View {
        Color(uiColor: OathSurfaceColors.canvas).ignoresSafeArea()
            .preferredColorScheme(.light)
            .task { presented = true }
            .sheet(isPresented: $presented) {
                NavigationStack(path: $draft.path) {
                    if Self.state == "transitions" {
                        OathSendAmountPage(model: draft, session: session) { false }
                            .navigationTitle("Amount").navigationBarTitleDisplayMode(.inline)
                            .navigationDestination(for: OathSendModel.Step.self) { _ in fixturePage }
                    } else {
                        fixturePage
                    }
                }
                .modifier(OathSendSheetSizing(height: sheetHeight))
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: OathSurfaceColors.canvas))
                .oathLanguage(.english)
                .task {
                    guard Self.state == "transitions" else { return }
                    do {
                        try await Task.sleep(for: .seconds(2))
                        draft.path.append(.review)
                        try await Task.sleep(for: .seconds(2))
                        transfer.completeVisualFixture(hash: Self.hash)
                    } catch is CancellationError {
                        return // Dismissing the simulator fixture cancels its clock.
                    } catch {
                        OathDiagnostics.record(error, component: "send", operation: "visual_fixture_clock")
                    }
                }
            }
    }

    private var fixturePage: some View {
        OathSendReviewPage.visualFixture(session: session, state: Self.state, onClose: { presented = false },
                                         sheetHeight: $sheetHeight, draft: draft, transfer: transfer)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private extension OathSendReviewPage {
    static func visualFixture(session: OathWalletSession, state: String, onClose: @escaping @MainActor () -> Void,
                              sheetHeight: Binding<CGFloat?>, draft: OathSendModel, transfer: OathEVMSendModel) -> Self {
        let hash = OathSendResultVisualFixture.hash
        let replacement = "0x" + String(repeating: "2", count: 64)
        let progress: SendSubmissionState = switch state {
        case "confirmed": .init(state: "confirmed", accepted: true)
        case "failed": .init(state: "failed", accepted: true, failureCode: "execution_failed")
        case "canceled": .init(state: "cancelled", accepted: true, replacementHash: replacement)
        case "replaced": .init(state: "failed", accepted: true, failureCode: "replaced", replacementHash: replacement)
        case "expired": .init(state: "failed", accepted: true, failureCode: "expired")
        default: .init(state: "broadcast", accepted: true)
        }
        var page = Self(model: draft, session: session,
                        bitcoin: .init(), sui: .init(), xrpl: .init(), stellar: .init(), tron: .init(),
                        ton: .init(), solana: .init(), aptos: .init(), thorchain: .init(),
                        evm: ["review", "transitions"].contains(state) ? transfer : .resultVisualFixture(hash: hash), arc: .init(), polkadot: .init(),
                        near: .init(), onClose: onClose, sheetHeight: sheetHeight)
        page._receiptHash = State(initialValue: hash)
        page._receiptState = State(initialValue: .init(state: progress.state, accepted: progress.accepted,
                                                      failureCode: progress.failureCode, replacementHash: progress.replacementHash,
                                                      submittedAt: Date(timeIntervalSince1970: 1_796_063_520)))
        page._savedRecipient = State(initialValue: true)
        return page
    }
}
#endif
