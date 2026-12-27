import Foundation
import Observation
import OathDatabase
import OathDiagnostics

/// Decode immutable route terms away from the UI actor, once per observed route.
private actor OathSwapActivityBuilder {
    struct Metadata: Sendable { let details: NativeSwapReceiptDetails?; let count: Int }
    private var metadata: [String: Metadata] = [:]

    func build(_ snapshot: NativeSwapActivitySnapshot) async throws -> [OathSwapActivityItem] {
        let retained = Set(snapshot.routes.map { $0.route.id })
        metadata = metadata.filter { retained.contains($0.key) }
        var items = snapshot.orders.map(OathSwapActivityItem.direct)
        for receipt in snapshot.routes {
            try Task.checkCancellation()
            let route = receipt.route
            if metadata[route.id] == nil {
                do {
                    let terms = try await OathSwapRouteWorker.shared.decodeTerms(route.terms)
                    var details = route.receiptDetails
                    if details?.sourceAsset == nil || details?.destinationAsset == nil,
                       let first = terms.legs.first, let last = terms.legs.last {
                        details = .init(amount: first.amount, decimals: first.source.token.decimals, fiat: details?.fiat,
                            currency: details?.currency ?? "USD", estimatedSeconds: details?.estimatedSeconds ?? terms.estimatedSeconds,
                            sourceAsset: first.source.receiptAsset(currency: details?.currency ?? "USD", rate: nil),
                            destinationAsset: last.destination.receiptAsset(currency: details?.currency ?? "USD", rate: nil),
                            expectedReceive: details?.expectedReceive ?? last.expected, maximumFees: details?.maximumFees)
                    }
                    metadata[route.id] = .init(details: details, count: terms.legs.count)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    OathDiagnostics.record(error, component: "swap", operation: "decode_activity_route")
                    // A corrupt optional display snapshot must not hide another transfer.
                    metadata[route.id] = .init(details: route.receiptDetails, count: 0)
                }
            }
            let info = metadata[route.id]!
            items.append(.route(receipt, details: info.details, legCount: info.count))
        }
        return items.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
    }
}

@MainActor @Observable final class OathSwapActivityModel {
    struct Banner: Identifiable, Equatable { let id = UUID(); let transferID: String }
    struct Sheet: Identifiable { let id = UUID(); let transferID: String? }
    struct Retry: Identifiable { let id = UUID(); let review: OathSwapReview; let activityID: String }
    struct Recovery { let review: OathSwapReview; let notice: OathSwapNotice?; let feeAddress: OathWalletAddress? }
    private(set) var walletID: String?
    private(set) var items: [OathSwapActivityItem] = []
    private(set) var unread: Set<String> = []
    private(set) var banner: Banner?
    var sheet: Sheet?
    private(set) var retry: Retry?
    private(set) var reviewVisible = false
    private(set) var observationUnavailable = false
    // A preparation can become a direct order or a route while its receipt is open.
    // Keep that navigation destination valid until the user closes Activity.
    private var replacements: [String: String] = [:]
    @ObservationIgnored private var notices = OathSwapActivityNotices()
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var local: [String: OathSwapActivityItem] = [:]
    @ObservationIgnored private var recovery: [String: Recovery] = [:]
    @ObservationIgnored private var canPresent = false
    @ObservationIgnored private var checking: Set<String> = []

    // Only the review that just handed off can replace the editor's primary
    // action. A database snapshot (including a paused route) is history.
    private var editorTransferID: String?
    func followHandoff(_ id: String) { editorTransferID = id }
    var editorTransfer: OathSwapActivityItem? {
        guard let id = editorTransferID, let transfer = item(id),
              transfer.walletID == walletID,
              !transfer.status.isTerminal || unread.contains(id) else { return nil }
        return transfer
    }
    func preparation(matching matches: (OathSwapReview) -> Bool) -> OathSwapActivityItem? {
        items.first { item in
            guard isLocal(item.id), [.preparing, .readyForReview, .quoteChanged].contains(item.status),
                  let review = recovery[item.id]?.review else { return false }
            return matches(review)
        }
    }
    func resetEditorPresentation() {
        editorTransferID = nil
        sheet = nil
        replacements.removeAll()
    }
    var bannerItem: OathSwapActivityItem? { banner.flatMap { notice in items.first { $0.id == notice.transferID } } }

    func setWallet(_ id: String?) {
        guard walletID != id else { return }
        walletID = id; items = []; local = [:]; recovery = [:]; pending = []
        notices = .init(); unread = []; banner = nil; retry = nil
        resetEditorPresentation()
        preparedReviews.removeAll()
        reviewVisible = false; observationUnavailable = false
    }
    func setAvailable(_ available: Bool) {
        canPresent = available
        if !available, let banner { pending.insert(banner.transferID, at: 0); self.banner = nil }
        presentNext()
    }
    func reviewOpened(walletID: String) { setWallet(walletID); reviewVisible = true; setAvailable(canPresent) }
    func reviewClosed() {
        reviewVisible = false
        if sheet == nil { replacements.removeAll() }
        presentNext()
    }

    /// Local preparation starts at authenticated handoff. A durable observation supersedes
    /// local progress even when the journal and its callback arrive out of order.
    func handoff(_ item: OathSwapActivityItem, review: OathSwapReview, notice: OathSwapNotice?, feeAddress: OathWalletAddress? = nil) {
        guard item.walletID == walletID else { return }
        let previous = local[item.id]
        if previous == nil, items.contains(where: { $0.id == item.id }) { return }
        recovery[item.id] = .init(review: review, notice: notice, feeAddress: feeAddress)
        local[item.id] = item
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        notices.submitted(item)
        unread = notices.unread
        trimRecovery()
        if previous == nil { enqueue(item.id) }
        else if previous?.status != item.status, item.status.isTerminal || item.needsAttention { enqueue(item.id, restart: true) }
    }

    struct PreparedReview {
        let selection: OathReviewedSwap
        let review: OathSwapReview
        let sessionGeneration, foregroundVisit: UUID
    }
    @ObservationIgnored private var preparedReviews: [String: PreparedReview] = [:]

    func offerReview(_ prepared: PreparedReview, for id: String) {
        guard prepared.selection.order.sender.walletID == walletID else { return }
        preparedReviews[id] = prepared
        if preparedReviews.count > 12, let oldest = preparedReviews.min(by: {
            $0.value.selection.first.created < $1.value.selection.first.created
        })?.key { removePreparation(oldest) }
    }
    func removePreparation(_ id: String, replacingWith transferID: String? = nil) {
        guard local.removeValue(forKey: id) != nil else { return }
        if editorTransferID == id { editorTransferID = transferID }
        if let transferID, sheet != nil || reviewVisible { replacements[id] = transferID }
        items.removeAll { $0.id == id }
        recovery.removeValue(forKey: id)
        preparedReviews.removeValue(forKey: id)
        pending.removeAll { $0 == id }
        notices.acknowledge(id); unread = notices.unread
        if banner?.transferID == id { banner = nil; presentNext() }
    }
    func takePreparedReview(_ id: String?) -> PreparedReview? {
        guard let id else { return nil }
        let prepared = preparedReviews[id]
        if prepared != nil || local[id]?.status == .readyForReview || local[id]?.status == .quoteChanged || local[id]?.status == .feeRequired {
            removePreparation(id)
        }
        return prepared
    }

    func recovery(for id: String) -> Recovery? { recovery[id] }
    func isLocal(_ id: String) -> Bool { local[id] != nil }
    func item(_ id: String) -> OathSwapActivityItem? {
        let current = replacements[id] ?? id
        return items.first { $0.id == current }
    }

    func openList() { banner = nil; sheet = .init(transferID: nil) }
    func openDetails(_ id: String) { banner = nil; sheet = .init(transferID: id) }
    func openBanner(_ id: UUID) {
        // Expiry, a status update or a wallet switch can replace a banner mid-touch.
        guard let banner, banner.id == id else { return }
        openDetails(banner.transferID)
    }
    func acknowledge(_ id: String) {
        // The live sheet already showed this update. Keep other transfers' notices.
        pending.removeAll { $0 == id }
        notices.acknowledge(id)
        unread = notices.unread
        if editorTransferID == id, let item = item(id), !item.isRunning { editorTransferID = nil }
    }
    func sheetClosed() { sheet = nil; replacements.removeAll(); presentNext() }
    @discardableResult
    func requestReview(_ id: String, fresh: OathSwapReview? = nil) -> Bool {
        guard let item = item(id), item.id == id, item.walletID == walletID else { return false }
        if let fresh {
            // Check again after dismissal. Never reuse a preparation or a
            // signature from a stored route, even if the journal changed late.
            guard item.routeID == id, !isLocal(id), item.status == .quoteChanged,
                  item.orders.isEmpty, preparedReviews[id] == nil else { return false }
            retry = .init(review: fresh, activityID: id)
        } else {
            guard isLocal(id), let recovery = recovery[id] else { return false }
            retry = .init(review: recovery.review, activityID: id)
        }
        return true
    }
    func takeRetry() -> Retry? {
        defer { retry = nil }
        guard let retry, let current = item(retry.activityID), current.id == retry.activityID,
              current.walletID == walletID else { return nil }
        // Tab activation may be delayed. Drop the request if a signed
        // transaction turned up between dismissing Activity and opening Swap.
        guard isLocal(current.id) || (current.status == .quoteChanged && current.orders.isEmpty) else { return nil }
        return retry
    }

    func checkUncertain(_ id: String, session: OathWalletSession) {
        guard let item = local[id], item.status == .unavailable,
              checking.insert(id).inserted else { return }
        Task {
            defer { checking.remove(id) }
            await OathDiagnostics.$operationID.withValue(UUID()) {
                do {
                    if let routeID = item.routeID {
                        let db = try await session.vault.database()
                        // This callback runs only after route authorization returned.
                        // A readable absent mandate proves no route was authorized.
                        guard try await db.nativeSwapRoute(id: routeID, walletID: item.walletID) == nil else { return }
                    } else {
                        guard try await OathSwapDirectExecution.recoverUnsigned(id, session: session) else { return }
                    }
                    guard walletID == item.walletID, local[id]?.status == .unavailable,
                          let retry = recovery[id] else { return }
                    let stopped = OathSwapActivityItem(id: id, walletID: item.walletID, routeID: nil,
                        source: item.source, destination: item.destination,
                        receipt: .init(status: .notSubmitted, details: item.receipt.details, payout: nil,
                            startedAt: nil, settledAt: Date.now.timeIntervalSince1970, payWasSent: false),
                        orders: [], createdAt: item.createdAt)
                    handoff(stopped, review: retry.review, notice: nil)
                } catch is CancellationError { }
                catch { OathDiagnostics.record(error, component: "swap", operation: "recover_activity_journal") }
            }
        }
    }

    func dismissBanner(_ id: UUID) {
        guard banner?.id == id else { return }
        banner = nil
        presentNext()
    }
    private func enqueue(_ id: String, restart: Bool = false) {
        if banner?.transferID == id {
            // A completion arriving near the end of the initial banner still
            // receives its own full reading time.
            if restart { banner = .init(transferID: id) }
            return
        }
        guard !pending.contains(id) else { return }
        pending.append(id)
        if pending.count > 16 { pending.removeFirst(pending.count - 16) }
        presentNext()
    }
    private func presentNext() {
        guard canPresent, !reviewVisible, sheet == nil, banner == nil else { return }
        while !pending.isEmpty {
            let id = pending.removeFirst()
            if item(id) != nil { banner = .init(transferID: id); return }
        }
    }

    private func trimRecovery() {
        let recent = Set(local.values.filter { $0.status.isTerminal }.sorted { $0.createdAt > $1.createdAt }.prefix(30).map(\.id))
        let removed = Set(local.values.filter { $0.status.isTerminal && !recent.contains($0.id) }.map(\.id))
        local = local.filter { !removed.contains($0.key) }
        if !removed.isEmpty { items.removeAll { removed.contains($0.id) } }
        let retained = Set(items.map(\.id))
        recovery = recovery.filter { retained.contains($0.key) }
    }

    func applySnapshot(_ saved: [OathSwapActivityItem]) {
        let savedIDs = Set(saved.map(\.id))
        local = local.filter { !savedIDs.contains($0.key) }
        let merged = (saved + local.values).sorted { $0.createdAt > $1.createdAt }
        let announcements = notices.accept(merged)
        if items != merged { items = merged }
        trimRecovery()
        unread = notices.unread
        observationUnavailable = false
        for id in announcements { enqueue(id, restart: true) }
    }

    func observe(walletID: String, session: OathWalletSession) async {
        setWallet(walletID)
        let builder = OathSwapActivityBuilder()
        await OathDiagnostics.$operationID.withValue(UUID()) {
            while !Task.isCancelled, self.walletID == walletID, session.isUnlocked {
                do {
                    let db = try await session.vault.database()
                    for try await snapshot in db.observeNativeSwapActivity(walletID: walletID) {
                        let saved = try await builder.build(snapshot)
                        guard !Task.isCancelled, self.walletID == walletID, session.isUnlocked else { return }
                        applySnapshot(saved)
                        for item in local.values where item.status == .unavailable { checkUncertain(item.id, session: session) }
                    }
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, self.walletID == walletID else { return }
                    observationUnavailable = true
                    OathDiagnostics.record(error, component: "swap", operation: "observe_activity")
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return } // Expected owner teardown.
            }
        }
    }
}
