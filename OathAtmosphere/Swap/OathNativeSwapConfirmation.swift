import OathAnkr
import OathBitcoin
import OathDatabase
import OathDiagnostics
import SwiftUI

/// Signing and receipt recovery share the same journal identity, even after a lost acknowledgement.
@MainActor enum OathSwapDirectExecution {
    enum Recovery: Error { case checkJournal }
    private static let attempts = OathSwapBroadcastGate()

    static func submit(_ preparation: OathSwapPreparation, receipt: NativeSwapReceiptDetails, session: OathWalletSession,
                       digits: [UInt8]?, reason: String, didJournal: @escaping @MainActor @Sendable () async -> Void,
                       authorize: @escaping @Sendable () async throws -> Void) async throws {
        let plan = preparation.plan
        let order = preparation.checkout.withMinimum(plan.quote.estimate.toAmountMin)
        guard plan.stage == .swap, preparation.matches(order, maximumAge: .seconds(90)) else { throw OathSwapFailure.changed }
        try await authorize()
        let db = try await session.vault.database()
        if try await db.hasNativeSwapSignature(id: plan.id) {
            await didJournal()
            return
        }
        guard attempts.claim(plan.id) else { throw Recovery.checkJournal }
        defer { attempts.release(plan.id) }
        try await db.trackNativeSwap(id: plan.id, walletID: order.sender.walletID, accountID: order.sender.id,
            network: order.sourceNetwork, source: order.source.network.id, destination: order.destination.network.id,
            tool: plan.quote.tool, stage: plan.stage.rawValue, pay: order.source.symbol, receive: order.destination.symbol,
            payReference: order.source.walletReference, receiveReference: order.destination.walletReference,
            recipientAccountID: order.recipient.id, receiptDetails: receipt)
        do {
            _ = try await OathSwapSigner.submit(plan, order: order, vault: session.vault, digits: digits, reason: reason,
                didJournal: {
                    await didJournal()
                    _ = await OathDiagnostics.attempt("record_swap_signature_time") { try await db.markNativeSwapSigned(id: plan.id) }
                }, authorize: authorize)
        } catch {
            let failure = error
            if case EVMSendError.busy = failure { throw Recovery.checkJournal }
            let unsigned: Bool
            do { unsigned = try await db.discardUnsignedSwap(id: plan.id) }
            catch {
                OathDiagnostics.record(error, component: "swap", operation: "recover_submission")
                throw Recovery.checkJournal
            }
            if unsigned { throw failure }
            await didJournal()
        }
        OathWalletConnectService.shared.resumeChainSubmissions()
    }

    static func recoverUnsigned(_ id: String, session: OathWalletSession) async throws -> Bool {
        guard attempts.claim(id) else { return false }
        defer { attempts.release(id) }
        guard OathSwapBroadcastGate.shared.claim(id) else { return false }
        defer { OathSwapBroadcastGate.shared.release(id) }
        let db = try await session.vault.database()
        return try await db.discardUnsignedSwap(id: id)
    }
}

struct OathSwapReceipt: View {
    let order: NativeSwapOrder
    let session: OathWalletSession
    var openHistory: (() -> Void)? = nil
    @Environment(\.oathSwapCatalog) private var catalog
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scene
    @State private var record: NativeSwapOrder?
    @State private var retry = 0
    @State private var unavailable = false
    @State private var refundPending = false
    @State private var waitingForIndex = false
    @State private var fees: OathSwapReceiptFeeTotal?
    @State private var loadingFees = false

    private var latest: NativeSwapOrder { record ?? order }
    private var currentWallet: Bool { session.isUnlocked && session.displayedProfile?.id.uuidString == order.walletID }
    private var sourceName: String { OathImportChain(rawValue: order.network)?.name ?? order.network }
    private var destinationName: String {
        if order.source == order.destination { return sourceName }
        if let id = order.recipientAccountID, let account = session.portfolio?.accounts.first(where: { $0.id == id }),
           let chain = OathImportChain(rawValue: account.networkID) { return chain.name }
        return OathTokenNetwork.all.first { $0.chainID == order.destination }?.chain.name ?? String(order.destination)
    }
    private var status: OathSwapReceiptStatus {
        .transaction(stage: latest.stage, outcome: latest.verifiedOutcome, chain: latest.chainState,
                     bridge: order.source != order.destination, refundPending: refundPending || latest.progress == "refunding")
    }

    private var presentation: OathSwapReceiptPresentation {
        .init(status: unavailable && !status.isTerminal && status != .refunding ? .unavailable : status,
              details: latest.receiptDetails, payout: latest.payout, startedAt: latest.signedAt, settledAt: latest.settledAt,
              payWasSent: latest.stage == "swap" && (latest.chainState == "confirmed" || latest.payout != nil),
              payoutUnitPrice: OathSwapReceiptData.payoutPrice(latest.payout, snapshot: session.portfolio, currency: latest.receiptDetails?.currency ?? "USD"))
    }

    private var message: String? {
        if status == .failed { return failedStep.map(strings.text) ?? strings.text(.wcTransactionFailedDetail) }
        if waitingForIndex, status == .pending { return strings.text(.swapWaitingForIndex) }
        return nil
    }

    private var failedStep: OathStringKey? {
        switch latest.failureReason {
        case .outOfGas: .wcGasLimit
        case .slippage: .wcSwapMinimumPayout
        case .allowance: .historyTokenApproval
        case .balance: .wcTokenBalance
        case .expired: .permissionExpired
        case nil: nil
        }
    }

    @ViewBuilder var body: some View {
        if let routeID = order.routeID {
            OathSwapRouteProgress(id: routeID, walletID: order.walletID, sourceNetwork: order.network,
                                  session: session, openHistory: openHistory.map { callback in { _ in callback() } })
        } else {
            singleReceipt
        }
    }

    private var singleReceipt: some View {
        OathSwapReceiptSpotlight(receipt: presentation, source: sourceName, destination: destinationName, paySymbol: latest.pay,
            hidden: session.balancesHidden, message: message, fees: fees, loadingFees: loadingFees,
            openHistory: openHistory, checkStatus: { retry += 1 }, fundsURL: OathSwapReceiptData.payoutURL(latest.payout))
        .task(id: "\(order.id):\(retry):\(scene == .active)") {
            guard scene == .active, currentWallet else { return }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(order.network) { await observeReceipt() }
            }
        }
        .task(id: latest) {
            guard currentWallet else { return }
            let requested = latest
            loadingFees = true
            defer { if latest == requested { loadingFees = false } }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(requested.network) {
                    do {
                        let database = try await session.vault.database()
                        let result = try await OathSwapReceiptData.fees([requested], database: database, currency: requested.receiptDetails?.currency ?? "USD")
                        guard !Task.isCancelled, currentWallet, latest == requested else { return }
                        fees = result
                    } catch {
                        guard !Task.isCancelled else { return }
                        OathDiagnostics.record(error, component: "swap", operation: "receipt_fees")
                    }
                }
            }
        }
        .task(id: "\(order.id):\(retry):\(scene == .active)") {
            guard scene == .active, currentWallet else { return }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(order.network) { await poll() }
            }
        }
    }

    private func observeReceipt() async {
        do {
            let database = try await session.vault.database()
            for try await saved in database.observeNativeSwapOrder(walletID: order.walletID, id: order.id) {
                guard !Task.isCancelled, currentWallet else { return }
                if let saved {
                    record = saved
                    unavailable = saved.verifiedOutcome == "pending" && saved.progress == "unavailable"
                    waitingForIndex = saved.verifiedOutcome == "pending" && saved.progress == "waiting"
                    refundPending = saved.verifiedOutcome == "pending" && saved.progress == "refunding"
                }
            }
        } catch {
            guard !Task.isCancelled, currentWallet else { return }
            unavailable = true
            OathDiagnostics.record(error, component: "swap", operation: "observe_signed_receipt", context: ["chain": order.network])
        }
    }

    // Opening the receipt or tapping Check status requests one immediate read.
    // The wallet worker owns continued recovery, even after this view disappears.
    private func poll() async {
        do {
            let db = try await session.vault.database()
            guard let saved = try await db.nativeSwapOrders(walletID: order.walletID, id: order.id).first,
                  currentWallet, !Task.isCancelled, saved.verifiedOutcome == "pending" else { return }
            let progress = try await OathSwapSettlement.refresh(saved, database: db, catalog: catalog, session: session)
            guard currentWallet, !Task.isCancelled else { return }
            unavailable = progress.unavailable
            waitingForIndex = progress.waitingForIndex
            refundPending = progress.refundPending
            record = try await db.nativeSwapOrders(walletID: saved.walletID, id: saved.id).first
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, currentWallet else { return }
            unavailable = true
            OathDiagnostics.record(error, component: "swap", operation: "transfer_status", context: ["chain": order.network])
        }
    }

}

@MainActor enum OathSwapSettlement {
    struct Progress: Sendable {
        var unavailable = false, waitingForIndex = false, refundPending = false
    }
    private static let reads = OathSwapReadFlights<String, Progress>()

    /// Owned by the unlocked wallet scene, not a presentation. Resume persisted
    /// work on foreground/unlock; iOS suspension never becomes a terminal result.
    static func observe(walletID: String, session: OathWalletSession, catalog: OathLiFiCatalog) async {
        let active: @MainActor @Sendable () -> Bool = {
            session.isUnlocked && session.displayedProfile?.id.uuidString == walletID
        }
        while !Task.isCancelled, active() {
            do {
                let db = try await session.vault.database()
                try await OathSwapSettlementLoop.run(active: active, page: { after in
                    try await db.pendingNativeSwapOrders(walletID: walletID, afterID: after)
                }, refresh: { order in
                    await OathDiagnostics.$operationID.withValue(UUID()) {
                        await OathDiagnostics.withChain(order.network) {
                            do { _ = try await refresh(order, database: db, catalog: catalog, session: session) }
                            catch {
                                guard !Task.isCancelled, !(error is CancellationError), active() else { return }
                                OathDiagnostics.record(error, component: "swap", operation: "receipt_recovery")
                                _ = await OathDiagnostics.attempt("receipt_recovery_progress") {
                                    try await db.setNativeSwapProgress(id: order.id, progress: "unavailable")
                                }
                            }
                        }
                    }
                }, waitForWork: { try await db.waitForPendingNativeSwap(walletID: walletID) })
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), active() else { return }
                OathDiagnostics.record(error, component: "swap", operation: "observe_settlement")
            }
            do { try await Task.sleep(for: .seconds(12)) } catch { return } // Scene or wallet teardown.
        }
    }

    static func refresh(_ order: NativeSwapOrder, database db: OathDatabase, catalog: OathLiFiCatalog,
                        session: OathWalletSession) async throws -> Progress {
        try await reads.read(order.walletID + ":" + order.id) {
            try await refreshOnce(order, database: db, catalog: catalog, session: session)
        }
    }

    private static func refreshOnce(_ order: NativeSwapOrder, database db: OathDatabase, catalog: OathLiFiCatalog,
                                    session: OathWalletSession) async throws -> Progress {
        try Task.checkCancellation()
        guard session.isUnlocked, session.displayedProfile?.id.uuidString == order.walletID else { throw CancellationError() }
        guard var saved = try await db.nativeSwapOrders(walletID: order.walletID, id: order.id).first else { throw CancellationError() }
        guard saved.verifiedOutcome == "pending" else { return .init() }
        var waitingForIndex = false, refundPending = false, unavailable = false
        if saved.network == "tron", saved.tool != OathThorchainSwap.tool, ["signed", "submitted", "unknown"].contains(saved.chainState) {
            let client = try OathTokenRPCConfiguration.bundled().makeTronSendClient()
            let state = try await client.swapStatus(hash: saved.hash)
            if state != .unknown {
                try await db.settleTronSwap(id: saved.id, outcome: state)
                guard let updated = try await db.nativeSwapOrders(walletID: saved.walletID, id: saved.id).first else { throw CancellationError() }
                saved = updated
            }
        }
        if ["failed", "cancelled", "canceled", "expired", "replaced"].contains(saved.chainState) {
            try await db.settleNativeSwap(id: saved.id, outcome: "failed")
        } else if saved.stage != "swap" {
            if saved.chainState == "confirmed" { try await db.settleNativeSwap(id: saved.id, outcome: "complete") }
        } else if saved.tool == OathThorchainSwap.tool {
            // A THORChain deposit and its outbound are separate transactions even on one chain.
            if saved.chainState == "confirmed" {
                guard let snapshot = session.portfolio, snapshot.wallet.id == saved.walletID else { return .init(waitingForIndex: true) }
                let result = try await OathThorchainSwap.payout(saved, database: db, accounts: snapshot.accounts,
                    client: ThorchainClient()) { credit, network in
                    try await confirmedCredit(credit, network: network, database: db,
                                              sourceAccountID: saved.accountID, completedDelivery: true)
                }
                try Task.checkCancellation()
                guard session.isUnlocked, session.displayedProfile?.id.uuidString == saved.walletID else { throw CancellationError() }
                if let payout = result.payout {
                    try await db.settleNativeSwap(id: saved.id, outcome: result.refund ? "refunded" : "complete", payout: payout)
                } else {
                    waitingForIndex = true
                    refundPending = result.refund
                }
            }
        } else if let payout = try await db.indexedSwapPayout(for: saved) {
            try await db.settleNativeSwap(id: saved.id, outcome: "complete", payout: payout)
        } else if saved.tool.hasPrefix("uniswap-") {
            // Uniswap AMM transactions settle on-chain. LI.FI cannot report their status.
            // Receipts can prove a payout before the indexer, including wrapped
            // native deposits which do not always emit an ERC-20 Transfer.
            if saved.chainState == "confirmed", let payout = try await uniswapPayout(saved, session: session) {
                try Task.checkCancellation()
                guard session.displayedProfile?.id.uuidString == order.walletID, session.isUnlocked else { throw CancellationError() }
                try await db.settleNativeSwap(id: saved.id, outcome: "complete", payout: payout)
            } else { waitingForIndex = saved.chainState == "confirmed" }
        } else {
            let report = try await catalog.status(hash: saved.hash, source: saved.source, destination: saved.destination, tool: saved.tool)
            let state = try report.outcome(hash: saved.hash, source: saved.source, destination: saved.destination,
                caseInsensitive: saved.hash.hasPrefix("0x") || ["bitcoin", "stellar", "tron"].contains(saved.network))
            try Task.checkCancellation()
            guard session.displayedProfile?.id.uuidString == order.walletID, session.isUnlocked else { throw CancellationError() }
            waitingForIndex = report.status == "NOT_FOUND"
            refundPending = ["REFUND_IN_PROGRESS", "NOT_PROCESSABLE_REFUND_NEEDED", "REFUNDED"].contains(report.substatus ?? "") && state == .pending
            unavailable = report.status == "INVALID" || (state == .pending &&
                ["CHAIN_NOT_AVAILABLE", "BRIDGE_NOT_AVAILABLE", "UNKNOWN_ERROR"].contains(report.substatus ?? ""))
            if state == .failed {
                try await db.settleNativeSwap(id: saved.id, outcome: state.rawValue,
                    failureReason: report.substatus.flatMap(NativeSwapFailureReason.init(rawValue:)))
            }
            else if state != .pending || report.canVerifyDestination(hash: saved.hash, source: saved.source, destination: saved.destination,
                caseInsensitive: saved.hash.hasPrefix("0x") || ["bitcoin", "stellar", "tron"].contains(saved.network)) {
                if let payout = try await verifiedPayout(report, outcome: state, database: db, order: order, catalog: catalog, session: session) {
                    let differs = saved.receiveReference.map { $0 != payout.reference } ?? false
                    let delivered: OathLiFiTransferStatus.Outcome = state == .pending ? .complete : state
                    let settled = delivered == .complete && differs ? OathLiFiTransferStatus.Outcome.partial : delivered
                    try Task.checkCancellation()
                    guard session.isUnlocked, session.displayedProfile?.id.uuidString == order.walletID else { throw CancellationError() }
                    try await db.settleNativeSwap(id: saved.id, outcome: settled.rawValue, payout: payout)
                } else {
                    waitingForIndex = true
                    refundPending = state == .refunded
                }
            }
        }
        try await db.setNativeSwapProgress(id: saved.id,
            progress: refundPending ? "refunding" : unavailable ? "unavailable" : waitingForIndex ? "waiting" : nil)
        return .init(unavailable: unavailable, waitingForIndex: waitingForIndex, refundPending: refundPending)
    }

    private static func uniswapPayout(_ order: NativeSwapOrder, session: OathWalletSession) async throws -> NativeSwapPayout? {
        guard order.source == order.destination, let network = EVMSendNetwork.allCases.first(where: { $0.chainID == order.source }),
              let asset = order.receiptDetails?.destinationAsset, asset.network == order.network,
              asset.reference == order.receiveReference, let snapshot = session.portfolio, snapshot.wallet.id == order.walletID,
              let sender = snapshot.accounts.first(where: { $0.id == order.accountID && $0.walletID == order.walletID && $0.networkID == order.network }),
              let recipient = snapshot.accounts.first(where: { $0.id == (order.recipientAccountID ?? order.accountID) && $0.walletID == order.walletID && $0.networkID == order.network }) else { return nil }
        return try await OathDiagnostics.withChain(order.network) {
            try await OathDiagnostics.$operationID.withValue(UUID()) {
                let client = try await OathEVMSendService.shared.connection(network)
                guard let raw = try await client.confirmedUniswapPayout(hash: order.hash, sender: sender.address, recipient: recipient.address,
                    reference: asset.reference, wrapped: OathUniswapDeployments.address("WrappedNative", chain: order.source),
                    kind: String(order.tool.dropFirst(8))) else { return nil }
                let amount = asset.reference == "native" ? try OathSwapBudget.scale(raw, from: 18, to: asset.decimals) : raw
                let record = AssetRecord(id: asset.network + ":" + asset.reference, networkID: asset.network,
                    reference: asset.reference, name: asset.symbol, symbol: asset.symbol, decimals: asset.decimals)
                return NativeSwapPayout(BridgePayout(asset: record, recipient: recipient.address, hash: order.hash, amount: amount))
            }
        }
    }

    /// Match the executed credit to an address owned by this wallet. A quote or a source
    /// confirmation alone provides no evidence of the amount received on the other chain.
    private static func verifiedPayout(_ report: OathLiFiTransferStatus, outcome: OathLiFiTransferStatus.Outcome,
                                database: OathDatabase, order: NativeSwapOrder, catalog: OathLiFiCatalog,
                                session: OathWalletSession) async throws -> NativeSwapPayout? {
        guard let leg = report.receiving, let chainID = leg.chainId, let token = leg.token, token.usable,
              token.chainId == chainID, let reportedHash = leg.txHash, let amount = leg.amount,
              OathSendAmount.units(amount, decimals: token.decimals) != nil, !amount.allSatisfy({ $0 == "0" }) else { return nil }
        let networks = try await catalog.networks()
        guard let network = networks.first(where: { $0.id == chainID }),
              let snapshot = session.portfolio, snapshot.wallet.id == order.walletID else { return nil }
        let hash = OathSwapSettlementIdentity.hash(reportedHash, network: network.chain.id, evm: network.chain.isEVM)
        guard network.chain.transactionExplorerURL(hash: hash) != nil else { return nil }
        let refundOnSource = outcome == .refunded && chainID == order.source
        let accountID = refundOnSource ? order.accountID : order.recipientAccountID
        let accounts = snapshot.accounts.filter { $0.walletID == order.walletID && $0.networkID == network.chain.id }
        let account = accounts.first { account in
            if let accountID { return account.id == accountID }
            guard let address = report.toAddress else { return account.id == order.accountID }
            return network.addressKey(account.address) == network.addressKey(address)
        }
        guard let account else { return nil }
        if !refundOnSource, let address = report.toAddress, network.addressKey(address) != network.addressKey(account.address) { return nil }
        let reference = network.isNative(token.address) ? "native" : try TokenDiscoveryNetworks.canonical(token.address, network: network.chain.id)
        let asset = AssetRecord(id: network.chain.id + ":" + reference, networkID: network.chain.id, reference: reference,
            name: token.name, symbol: token.symbol, decimals: token.decimals)
        let payout = BridgePayout(asset: asset, recipient: network.addressKey(account.address), hash: network.chain.isEVM ? hash.lowercased() : hash, amount: amount)
        // The API expresses Arc's native USDC in 6 decimals; the EVM ledger and
        // native value/trace use 18. Keep provider units for route continuation,
        // and use ledger units only when verifying the actual chain credit.
        let evidence = try payout.ledgerUnits(isEVM: network.chain.isEVM)
        guard let actual = try await confirmedCredit(evidence, network: network, database: database, sourceAccountID: order.accountID,
            completedDelivery: outcome == .complete && order.source != order.destination),
              outcome != .pending || actual.amount == evidence.amount else { return nil }
        return try NativeSwapPayout(actual.scaled(to: asset.decimals))
    }

    static func confirmedCredit(_ payout: BridgePayout, network: OathSwapNetwork,
                                database: OathDatabase, sourceAccountID: String, completedDelivery: Bool) async throws -> BridgePayout? {
        if let indexed = try await database.indexedBridgeCredit(payout, sourceAccountID: sourceAccountID) { return indexed }
        return try await OathDiagnostics.withChain(network.chain.id) {
            if network.chain.isEVM {
                guard let chain = EVMSendNetwork(rawValue: network.chain.id), chain.chainID == network.id else { throw OathSwapFailure.unsupported }
                let client = try OathTokenRPCConfiguration.bundled().makeEVMSendClient(network: chain)
                guard let credit = try await client.confirmedBridgeCredit(hash: payout.hash, reference: payout.asset.reference,
                    recipient: payout.recipient, amount: payout.amount, decimals: payout.asset.decimals) else { return nil }
                return BridgePayout(asset: payout.asset, recipient: payout.recipient, hash: payout.hash,
                                    amount: credit.amount, blockHash: credit.blockHash)
            }
            guard let amount = try await confirmedNonEVMCredit(payout, network: network, completedDelivery: completedDelivery) else { return nil }
            return BridgePayout(asset: payout.asset, recipient: payout.recipient, hash: payout.hash, amount: amount)
        }
    }

    private static func confirmedNonEVMCredit(_ payout: BridgePayout, network: OathSwapNetwork, completedDelivery: Bool) async throws -> String? {
        let configuration = OathTokenRPCConfiguration.bundled()
        switch network.chain {
        case .xrpl:
            guard payout.asset.reference == "native", payout.asset.decimals == 6 else { return nil }
            return try await OathDiagnostics.$operationID.withValue(UUID()) {
                let client = try configuration.makeXrplSendClient()
                return try await client.confirmedSwapCredit(hash: payout.hash, recipient: payout.recipient,
                                                            amount: payout.amount) ? payout.amount : nil
            }
        case .bitcoincash, .litecoin, .dogecoin:
            guard payout.asset.reference == "native", payout.asset.decimals == 8,
                  let chain = UTXONetwork(rawValue: network.chain.id) else { return nil }
            return try await OathDiagnostics.$operationID.withValue(UUID()) {
                try await BitcoinSendStatus.confirmedSwapCredit(network: chain, hash: payout.hash,
                    recipient: payout.recipient, amount: payout.amount) ? payout.amount : nil
            }
        case .tron:
            return try await configuration.makeTronSendClient().confirmedSwapCredit(hash: payout.hash,
                recipient: payout.recipient, reference: payout.asset.reference, amount: payout.amount, decimals: payout.asset.decimals, completedDelivery: completedDelivery)
        case .solana:
            do {
                let rows = try await configuration.makeSolanaReceiptClient().transactions(signatures: [payout.hash], owner: payout.recipient)
                guard let row = rows.first else { return nil }
                return try SwapPayoutEvidence.solanaCredit(row, hash: payout.hash, reference: payout.asset.reference, decimals: payout.asset.decimals, amount: payout.amount)
            } catch SolanaError.missingTransaction {
                // diagnostics: swap-receipt-not-finalized. A null finalized receipt
                // is expected while the receiving transaction is still confirming.
                return nil
            }
        case .sui:
            return try await configuration.makeSuiSendClient().confirmedSwapCredit(hash: payout.hash,
                recipient: payout.recipient, reference: payout.asset.reference, amount: payout.amount, decimals: payout.asset.decimals)
        case .stellar:
            return try await configuration.makeStellarSendClient().confirmedSwapCredit(hash: payout.hash,
                recipient: payout.recipient, reference: payout.asset.reference, amount: payout.amount, decimals: payout.asset.decimals)
        case .bitcoin:
            guard payout.asset.reference == "native", payout.asset.decimals == 8 else { return nil }
            return try await BitcoinConnectClient().confirmedSwapPayout(hash: payout.hash, recipient: payout.recipient, amount: payout.amount) ? payout.amount : nil
        default: return nil
        }
    }
}

struct OathSwapReceiptRow: View {
    let title: OathStringKey
    let value: String
    var secondary: String? = nil
    var loading = false
    @Environment(\.oathLocalizer) private var strings

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(strings.text(title)).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                values(alignment: .trailing).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(strings.text(title)).foregroundStyle(.secondary)
                values(alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .oathFont(.subheadline, weight: .medium).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func values(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(verbatim: strings.invariant(value)).monospacedDigit()
            if let secondary { Text(verbatim: secondary).oathFont(.footnote, weight: .medium).foregroundStyle(.secondary) }
        }
        .oathLoadingPlaceholder(loading)
    }
}
