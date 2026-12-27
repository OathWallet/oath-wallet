import OathDatabase
import OathDiagnostics
import SwiftUI

struct OathSwapRouteProgress: View {
    let id, walletID, sourceNetwork: String
    let session: OathWalletSession
    let openHistory: ((NativeSwapOrder) -> Void)?
    var initialTerms: OathSwapRouteTerms? = nil
    var initialReceipt: OathSwapReceiptPresentation? = nil
    var reviewFresh: ((OathSwapReview) -> Void)? = nil
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.scenePhase) private var scene
    @Environment(\.oathSwapCatalog) private var catalog
    @State private var terms: OathSwapRouteTerms?
    @State private var record: NativeSwapRouteRecord?
    @State private var rows: [NativeSwapOrder] = []
    @State private var unavailable = false
    @State private var feeDeposit: OathWalletAddress?
    @State private var retry = 0
    @State private var fees: OathSwapReceiptFeeTotal?
    @State private var loadingFees = false

    private var legs: [OathSwapRouteTerms.Leg] { (terms ?? initialTerms)?.legs ?? [] }
    private var currentWallet: Bool { session.isUnlocked && session.displayedProfile?.id.uuidString == walletID }

    private var currentLeg: OathSwapRouteTerms.Leg? {
        legs.enumerated().first { pair in
            !rows.contains { $0.routeLeg == pair.offset && $0.stage == "swap" && $0.verifiedOutcome == "complete" }
        }?.element
    }

    private var status: OathSwapReceiptStatus {
        let latest = rows.last.map { row in
            OathSwapReceiptStatus.transaction(stage: row.stage, outcome: row.verifiedOutcome, chain: row.chainState,
                                              bridge: row.source != row.destination, refundPending: row.progress == "refunding")
        }
        let legs = (terms ?? initialTerms)?.legs ?? []
        let bridge = legs.first?.source.network.id != legs.last?.destination.network.id
        let finalPaid = rows.last.map { $0.stage == "swap" && $0.routeLeg == legs.indices.last && $0.verifiedOutcome == "complete" } ?? false
        let status = OathSwapReceiptStatus.route(state: record?.state, reason: record?.reason, latest: latest, bridge: bridge, finalPaid: finalPaid)
        if !status.isTerminal, status != .refunding, unavailable || record?.reason == "provider" || rows.last?.progress == "unavailable" { return .unavailable }
        return status
    }

    private var payout: NativeSwapPayout? {
        if [.confirmed, .delivered, .partial, .refunded].contains(status) { return rows.last?.payout }
        if [.paused, .failed].contains(status) { return OathSwapReceiptPresentation.availablePayout(in: rows) }
        return nil
    }

    private var settledAt: TimeInterval? {
        // A destination payout can arrive after execution was paused. The
        // receipt's completion time must describe that later verified credit.
        if [.confirmed, .delivered, .partial, .refunded].contains(status), let last = rows.last, last.payout != nil {
            return last.settledAt ?? record?.settledAt
        }
        return record?.settledAt ?? rows.last?.settledAt
    }

    private var details: NativeSwapReceiptDetails? {
        if let saved = record?.receiptDetails ?? initialReceipt?.details { return saved }
        // Older routes retain exact signed terms, but no historical fiat or timing snapshot.
        guard let first = legs.first, let last = legs.last else { return nil }
        return .init(amount: first.amount, decimals: first.source.token.decimals, fiat: nil,
            currency: session.portfolio?.currency ?? "USD", estimatedSeconds: (terms ?? initialTerms)?.estimatedSeconds,
            sourceAsset: .init(network: first.source.network.chain.id, reference: first.source.walletReference, symbol: first.source.symbol, decimals: first.source.token.decimals),
            destinationAsset: .init(network: last.destination.network.chain.id, reference: last.destination.walletReference, symbol: last.destination.symbol, decimals: last.destination.token.decimals),
            expectedReceive: last.expected)
    }

    private var feeAddress: OathWalletAddress? {
        guard record?.reason == "gas", let leg = currentLeg, let snapshot = session.portfolio,
              snapshot.wallet.id == walletID, let account = snapshot.accounts.first(where: { $0.id == leg.senderID }) else { return nil }
        return OathReceiveAsset.feeAddress(for: account, address: account.address, in: snapshot)
    }

    private var message: String? {
        if status == .feeRequired, let leg = currentLeg {
            return strings.format(.sendNativeFeeShort, leg.source.network.nativeToken.symbol, leg.source.network.chain.name)
        }
        if let detail { return strings.text(detail) }
        return nil
    }

    private var detail: OathStringKey? {
        switch record?.reason {
        case "expired": .permissionExpired
        case "terms": status == .quoteChanged ? nil : .wcQuoteUpdated
        case "fee_limit": .sendFeeCapTooLow
        case "unsupported", "route": .swapNoRoute
        case "account": .swapRecipientUnsupported
        case "price": .swapMinimumUnavailable
        case "provider": nil
        case "funds": .sendInsufficient
        default: nil
        }
    }

    var body: some View {
        // Use the observed activity snapshot while the per-route reader subscribes.
        // Reopening a completed transfer must never flash a new preparation.
        let snapshot = record == nil && !unavailable ? initialReceipt : nil
        let presentation = snapshot ?? OathSwapReceiptPresentation(status: status, details: details, payout: payout,
            startedAt: record?.createdAt, settledAt: settledAt,
            payWasSent: rows.contains { $0.routeLeg == 0 && $0.stage == "swap" && ($0.chainState == "confirmed" || $0.payout != nil) },
            payoutUnitPrice: OathSwapReceiptData.payoutPrice(payout, snapshot: session.portfolio, currency: details?.currency ?? "USD"))
        let source = legs.first?.source.network.chain.name ?? details?.sourceAsset.flatMap { OathImportChain(rawValue: $0.network)?.name } ?? ""
        let destination = legs.last?.destination.network.chain.name ?? details?.destinationAsset.flatMap { OathImportChain(rawValue: $0.network)?.name } ?? ""
        OathSwapReceiptSpotlight(receipt: presentation, source: source, destination: destination,
            paySymbol: legs.first?.source.symbol ?? details?.sourceAsset?.symbol ?? "",
            hidden: session.balancesHidden, message: message, fees: fees, loadingFees: loadingFees,
            openHistory: historyAction, checkStatus: { retry += 1 },
            receiveFee: feeAddress.map { address in { feeDeposit = address } }, feeSymbol: currentLeg?.source.network.nativeToken.symbol,
            review: freshReviewAction, fundsURL: OathSwapReceiptData.payoutURL(payout))
        .sheet(item: $feeDeposit) { address in
            OathReceiveSheet(address: address, session: session, usesExactAddress: true).oathLanguage(strings.language)
        }
        .task(id: "\(id):\(retry):\(scene == .active)") {
            guard scene == .active else { return }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(sourceNetwork) { await observeReceipt() }
            }
        }
        .task(id: rows) {
            guard currentWallet else { return }
            let requested = rows
            loadingFees = true
            defer { if rows == requested { loadingFees = false } }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                await OathDiagnostics.withChain(sourceNetwork) {
                    do {
                        let db = try await session.vault.database()
                        let result = try await OathSwapReceiptData.fees(requested, database: db, currency: details?.currency ?? "USD")
                        guard currentWallet, !Task.isCancelled, rows == requested else { return }
                        fees = result
                    } catch {
                        guard !Task.isCancelled else { return }
                        OathDiagnostics.record(error, component: "swap", operation: "route_receipt_fees")
                    }
                }
            }
        }
    }

    private var freshReviewAction: (() -> Void)? {
        // Recover only the input to a new quote. Signed approvals, intermediate
        // legs, pending payments and different account selections are excluded.
        guard let reviewFresh, currentWallet, !session.changingWallet, !session.resetting,
              status == .quoteChanged, rows.isEmpty, record?.id == id,
              let terms, terms.id.uuidString == id, terms.walletID == walletID,
              let first = terms.legs.first, let last = terms.legs.last,
              let inventory = session.swapScreen.inventory, inventory.request.scope.wallet == walletID,
              inventory.request.scope.selection == session.selectedHomeAccount,
              let sender = inventory.value.sender(for: first.source),
              sender.id == first.senderID, sender.address == first.sender,
              let recipient = inventory.value.recipient(for: last.destination, senderID: sender.id),
              recipient.id == last.recipientID, recipient.address == last.recipient,
              let owner = inventory.value.quoteSender(for: first.source),
              owner == (first.quoteSender ?? first.sender) else { return nil }
        return {
            reviewFresh(.init(source: first.source, destination: last.destination, atomic: first.amount,
                              accounts: .init(sender: owner, recipient: recipient.address)))
        }
    }

    private var historyAction: (() -> Void)? {
        guard let openHistory, let first = rows.first else { return nil }
        return { openHistory(first) }
    }

    private func observeReceipt() async {
        while !Task.isCancelled, session.isUnlocked, session.displayedProfile?.id.uuidString == walletID {
            do {
                let db = try await session.vault.database()
                if retry > 0, let pending = rows.last, pending.verifiedOutcome == "pending" {
                    _ = try await OathSwapSettlement.refresh(pending, database: db, catalog: catalog, session: session)
                }
                for try await snapshot in db.observeNativeRouteReceipt(walletID: walletID, routeID: id) {
                    guard !Task.isCancelled, session.isUnlocked, session.displayedProfile?.id.uuidString == walletID else { return }
                    guard let snapshot else { unavailable = true; continue }
                    if terms?.id.uuidString != id {
                        let decoded = try await OathSwapRouteWorker.shared.decodeTerms(snapshot.route.terms)
                        guard !Task.isCancelled, currentWallet else { return }
                        terms = decoded
                    }
                    rows = snapshot.actions
                    record = snapshot.route
                    unavailable = false
                    // A paused signing flow can still receive its already-sent
                    // payout. Keep observing the ledger until this view closes.
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !unavailable { OathDiagnostics.record(error, component: "swap", operation: "read_route_receipt") }
                unavailable = true
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return } // Dismissal or scene change.
        }
    }
}
