import Foundation
@testable import OathDatabase

// Remote swap enrichment is outside this isolated database/presentation check.
actor OathSwapHistoryEnrichment {
    static let shared = OathSwapHistoryEnrichment()
    func observe(walletID: String) async {}
}

// Control database acquisition so assertions inspect the actual model between
// requests. SQLite observations and queries themselves are production code.
actor OathDataEnvironment {
    static let shared = OathDataEnvironment()
    private var store: OathDatabase!
    private var shouldHold = false
    private var waiting: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { waiting != nil }
    func configure(_ store: OathDatabase) { self.store = store }
    func holdNextRead() { shouldHold = true }
    func releaseRead() { waiting?.resume(); waiting = nil }
    func database() async throws -> OathDatabase {
        if shouldHold {
            shouldHold = false
            await withCheckedContinuation { waiting = $0 }
        }
        return store
    }
}

@main struct CheckHistoryPresentation {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func waitUntil(_ ready: () async -> Bool) async throws {
            for _ in 0..<600 {
                if await ready() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            preconditionFailure("History observation did not settle")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-presentation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await OathDatabase.open(at: folder.appendingPathComponent("db.sqlite"))
        await OathDataEnvironment.shared.configure(db)
        try await db.seed(networks: ["ethereum", "polygon"].enumerated().map {
            .init(id: $1, name: $1, family: "evm", symbol: "ETH", decimals: 18,
                  derivationPath: "", logo: "", sortOrder: $0)
        }, assets: [
            .init(id: "eth", networkID: "ethereum", reference: "native", name: "Ethereum", symbol: "ETH", decimals: 18),
            .init(id: "pol", networkID: "polygon", reference: "native", name: "Polygon", symbol: "POL", decimals: 18)
        ])
        try await db.importWalletIfNeeded(.init(id: "wallet", name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1), accounts: [
            .init(id: "account", walletID: "wallet", networkID: "ethereum", address: "public-fixture", derivationPath: ""),
            .init(id: "polygon", walletID: "wallet", networkID: "polygon", address: "public-fixture", derivationPath: "")])
        try await db.importWalletIfNeeded(.init(id: "other", name: "Other", kind: "hd", vaultReference: "other", createdAt: 1), accounts: [])
        var batch = SyncBatch(cursor: .init(accountID: "account", stream: "fixture", cursor: "1", updatedAt: 100), expectedCursor: nil)
        for index in 0..<65 {
            let id = "tx-\(index)", time = Double(index + 1)
            batch.transactions.append(.init(id: id, networkID: "ethereum", hash: id, state: "confirmed", timestamp: time, updatedAt: time))
            batch.activity.append(.init(id: id, walletID: "wallet", accountID: "account", networkID: "ethereum", transactionID: id,
                assetID: "eth", direction: index.isMultiple(of: 2) ? "incoming" : "outgoing", amountAtomic: "1",
                counterparty: "public-peer", timestamp: time))
        }
        try await db.apply(batch)
        let seed = try await db.chainHistory(walletID: "wallet", currency: "USD", limit: 51, prepareReceipts: true)
        let model = OathChainActivityModel(seed: .init(walletID: "wallet", currency: "USD", localeIdentifier: "en", items: seed))
        check(model.items.count == 50 && model.hasMore && !model.loading, "Cold-start seed stays ready")
        check(model.items.allSatisfy { $0.receipt?.details.transaction.hash == $0.entry.hash }, "Every selectable row carries its indexed receipt before navigation")
        let snapshot = OathHomeHistorySnapshot(walletID: "wallet", currency: "USD", localeIdentifier: "en", items: seed)
        func open(_ list: OathChainActivityModel, wallet: String = "wallet", cached: OathHomeHistorySnapshot? = nil,
                  remember: @escaping (OathHomeHistorySnapshot) -> Void = { _ in }) -> Task<Void, Never> {
            Task {
                await list.observe(walletID: wallet, networkID: nil, accountID: nil, assetID: nil,
                    currency: "USD", query: "", filter: .init(), localeIdentifier: "en", seed: cached,
                    database: OathDataEnvironment.shared.database, remember: remember)
            }
        }

        let ethScope = OathHomeHistorySnapshot.Asset(seed[0].holding)
        let preview = snapshot.preview(for: ethScope)
        let assetModel = OathChainActivityModel(seed: preview)
        check(assetModel.items.count == 50 && !assetModel.hasCurrentPage, "Asset paints matching wallet rows immediately while querying its own scope")
        var savedAsset: OathHomeHistorySnapshot?
        let assetRead = Task {
            await assetModel.observe(walletID: "wallet", networkID: "ethereum", accountID: "account", assetID: "eth",
                currency: "USD", query: "", filter: .init(), localeIdentifier: "en", seed: preview, assetScope: ethScope,
                database: OathDataEnvironment.shared.database, remember: { savedAsset = $0 })
        }
        try await waitUntil { savedAsset != nil }
        check(savedAsset?.asset == ethScope && savedAsset?.isPreview == false && savedAsset?.items.count == 51,
              "Asset prepares the full first page and its lookahead for View All")
        assetRead.cancel(); await assetRead.value
        let full = OathChainActivityModel(seed: savedAsset)
        check(full.items == Array(seed.prefix(50)) && full.hasMore && full.hasCurrentPage, "View All has rows before its task starts")
        await OathDataEnvironment.shared.holdNextRead()
        let fullRead = Task {
            await full.observe(walletID: "wallet", networkID: "ethereum", accountID: "account", assetID: "eth",
                currency: "USD", query: "", filter: .init(), localeIdentifier: "en", seed: savedAsset,
                assetScope: ethScope, database: OathDataEnvironment.shared.database)
        }
        try await waitUntil { await OathDataEnvironment.shared.isWaiting }
        check(full.items == assetModel.items && full.hasCurrentPage, "A blocked View All refresh keeps the preview's rows and amounts")
        fullRead.cancel(); await OathDataEnvironment.shared.releaseRead(); await fullRead.value
        let polHolding = try await db.pool.read { try OathDatabase.historyHolding($0, accountID: "polygon", assetID: "pol", currency: "USD")! }
        let polScope = OathHomeHistorySnapshot.Asset(polHolding)
        check(snapshot.preview(for: polScope) == nil, "No wallet-page match is unknown until the asset query returns")
        var grouped = seed[0]
        grouped.outputHolding = polHolding
        let bridge = OathHomeHistorySnapshot(walletID: "wallet", currency: "USD", localeIdentifier: "en", items: [grouped])
        check(bridge.preview(for: polScope)?.items == [grouped], "A cached bridge is immediately visible on its received asset")
        await OathDataEnvironment.shared.holdNextRead()
        let switchAsset = Task {
            await full.observe(walletID: "wallet", networkID: "polygon", accountID: "polygon", assetID: "pol",
                currency: "USD", query: "", filter: .init(), localeIdentifier: "en", seed: savedAsset, assetScope: polScope,
                database: OathDataEnvironment.shared.database)
        }
        try await waitUntil { await OathDataEnvironment.shared.isWaiting }
        check(full.items.isEmpty && !full.hasCurrentPage, "Another asset's cached page never appears during navigation")
        await OathDataEnvironment.shared.releaseRead()
        try await waitUntil { full.hasCurrentPage }
        check(full.items.isEmpty && !full.failed, "The empty state appears after the indexed asset query finishes")
        switchAsset.cancel(); await switchAsset.value

        // The view can be mounted before the session's first page is ready.
        let warm = OathChainActivityModel(firstPageTimeout: .milliseconds(100))
        await OathDataEnvironment.shared.holdNextRead()
        let blocked = open(warm, cached: snapshot)
        try await waitUntil { await OathDataEnvironment.shared.isWaiting }
        check(warm.items == Array(seed.prefix(50)) && warm.hasCurrentPage, "Opening a mounted tab publishes saved rows before database acquisition")
        try await waitUntil { warm.failed }
        check(!warm.loading && warm.items.count == 50, "A stalled refresh keeps saved rows and enables retry")
        warm.loadMoreOrRetry()
        check(warm.limit == 50 && warm.attempt == 1, "Retry requests the same page")
        var remembered: OathHomeHistorySnapshot?
        let retry = open(warm) { remembered = $0 }
        try await waitUntil { remembered != nil }
        check(remembered == snapshot && !warm.failed && !warm.loading, "Retry recovers while the original request is still suspended")
        await OathDataEnvironment.shared.releaseRead()
        await blocked.value
        try await Task.sleep(for: .milliseconds(160))
        check(!warm.failed && warm.items == Array(seed.prefix(50)), "No old deadline or completion can undo a recovered page")
        retry.cancel(); await retry.value

        let emptySnapshot = OathHomeHistorySnapshot(walletID: "other", currency: "USD", localeIdentifier: "en", items: [])
        await OathDataEnvironment.shared.holdNextRead()
        let knownEmpty = open(warm, wallet: "other", cached: emptySnapshot)
        try await waitUntil { await OathDataEnvironment.shared.isWaiting }
        check(warm.items.isEmpty && warm.hasCurrentPage, "A known empty wallet can display its empty state during refresh")
        knownEmpty.cancel()
        try await Task.sleep(for: .milliseconds(160))
        check(!warm.failed, "Leaving a stalled tab disarms its deadline before the database resumes")
        await OathDataEnvironment.shared.releaseRead(); await knownEmpty.value

        // Saturate the production SQLite reader pool. The observer is already
        // subscribed when its first result stalls, independently of acquisition.
        let acquired = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let readers = (0..<4).map { _ in
            Task.detached {
                try await db.pool.read { _ in
                    acquired.signal()
                    precondition(release.wait(timeout: .now() + 30) == .success)
                }
            }
        }
        let allHeld = await Task.detached {
            (0..<4).allSatisfy { _ in acquired.wait(timeout: .now() + 10) == .success }
        }.value
        check(allHeld, "All four SQLite readers are occupied")
        let cold = OathChainActivityModel()
        let began = ContinuousClock.now
        let stalled = open(cold)
        while !cold.failed && began.duration(to: .now) < .seconds(9) {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(cold.failed && !cold.loading && !cold.hasCurrentPage && cold.items.isEmpty, "Cold stalled read replaces its placeholders with retry")
        check(began.duration(to: .now) >= .seconds(5), "Production deadline allows five seconds for the first page")
        cold.loadMoreOrRetry()
        stalled.cancel()
        let recovery = open(cold)
        for _ in readers { release.signal() }
        for reader in readers { try await reader.value }
        try await waitUntil { cold.hasCurrentPage }
        check(cold.items == Array(seed.prefix(50)) && !cold.failed && !cold.loading, "Retry reads the original saved transactions after contention clears")
        recovery.cancel(); await recovery.value; await stalled.value

        var requested = 0, started = 0
        func observe(wallet: String = "wallet", network: String? = nil, account: String? = nil, asset: String? = nil,
                     query: String = "", filter: HistoryFilter = .init(), currency: String = "USD") -> Task<Void, Never> {
            requested += 1
            let request = requested
            return Task {
                started = request
                await model.observe(walletID: wallet, networkID: network, accountID: account, assetID: asset,
                    currency: currency, query: query, filter: filter, localeIdentifier: "en",
                    database: OathDataEnvironment.shared.database)
            }
        }
        func settle() async throws { try await waitUntil { started == requested && !model.loading } }
        func held() async throws { try await waitUntil { await OathDataEnvironment.shared.isWaiting } }
        var incoming = HistoryFilter(); incoming.directions = [.incoming]
        var outgoing = HistoryFilter(); outgoing.directions = [.outgoing]

        await OathDataEnvironment.shared.holdNextRead()
        let filtered = observe(filter: incoming)
        try await held()
        check(model.items == Array(seed.prefix(50)) && model.loading, "Applying a filter must not clear the old page")
        await OathDataEnvironment.shared.releaseRead(); try await settle()
        check(model.items.count == 33 && model.items.allSatisfy { $0.entry.direction == "incoming" }, "Replacement is a complete filtered page")
        check(!model.hasMore, "Filtered pagination uses its own lookahead")
        filtered.cancel(); await filtered.value

        let filteredIDs = model.items.map(\.id)
        await OathDataEnvironment.shared.holdNextRead()
        let reset = observe()
        try await held()
        check(model.items.map(\.id) == filteredIDs, "Removing a filter preserves rows until replacement")
        await OathDataEnvironment.shared.releaseRead(); try await settle()
        check(model.items.count == 50 && model.hasMore, "Reset restores first page and lookahead")
        reset.cancel(); await reset.value
        model.loadMoreOrRetry()
        let more = observe(); try await settle()
        check(model.items.count == 65 && model.limit == 100 && !model.hasMore, "Load more preserves the full observed window")
        more.cancel(); await more.value

        await OathDataEnvironment.shared.holdNextRead()
        let slow = observe(filter: incoming)
        try await held()
        check(model.items.count == 65 && model.limit == 50, "A changed filter resets pagination without blanking the window")
        let latest = observe(filter: outgoing); try await settle()
        check(model.items.count == 32, "The newer filter can finish first")
        await OathDataEnvironment.shared.releaseRead(); await slow.value
        check(model.items.allSatisfy { $0.entry.direction == "outgoing" }, "Late superseded results cannot replace current results")
        latest.cancel(); await latest.value

        let previous = model.items
        await OathDataEnvironment.shared.holdNextRead()
        let search = observe(query: "tx-1")
        try await held()
        check(model.items == previous, "Search debounce must preserve its previous page")
        search.cancel(); await OathDataEnvironment.shared.releaseRead(); await search.value
        check(model.items == previous && !model.failed, "Canceled search retains rows and is not a failure")

        var invalid = HistoryFilter(); invalid.minimumAmount = "invalid"
        let failure = observe(filter: invalid); await failure.value
        check(model.items == previous && model.failed, "Query failure must preserve displayed transactions and expose retry")
        model.loadMoreOrRetry()
        check(model.attempt == 1 && model.loading, "Retry can restart a failed observation")
        var noMatch = HistoryFilter(); noMatch.assetIDs = ["missing"]
        let empty = observe(filter: noMatch); try await settle()
        check(model.items.isEmpty && !model.failed && !model.hasMore, "A true empty result replaces rows only after the query finishes")
        empty.cancel(); await empty.value
        let restored = observe(); try await settle()
        check(model.items.count == 50, "Clearing a no-match filter restores rows")
        restored.cancel(); await restored.value

        // Each identity change must clear immediately, even if database work is
        // delayed. Preserving rows is only valid inside the same history scope.
        for boundary in 0..<4 {
            let fresh = OathChainActivityModel(seed: .init(walletID: "wallet", currency: "USD", localeIdentifier: "en", items: seed))
            await OathDataEnvironment.shared.holdNextRead()
            let changed = Task {
                await fresh.observe(walletID: boundary == 0 ? "other" : "wallet", networkID: boundary == 1 ? "polygon" : nil,
                    accountID: boundary == 2 ? "polygon" : nil, assetID: boundary == 3 ? "pol" : nil,
                    currency: "USD", query: "", filter: .init(), localeIdentifier: "en",
                    database: OathDataEnvironment.shared.database)
            }
            try await held()
            check(fresh.items.isEmpty, "A new wallet/network/account/asset must never display the previous scope's rows")
            changed.cancel(); await OathDataEnvironment.shared.releaseRead(); await changed.value
        }
        print("PASS: \(checks) history presentation checks; real SQLite, filtering, paging, stale responses, cancellation, failures and scope isolation. No simulator/device used.")
    }
}
