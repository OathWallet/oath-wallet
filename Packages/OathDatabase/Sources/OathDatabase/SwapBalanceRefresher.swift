import Foundation
import OathDiagnostics

/// Durable balance work for both sides of signed swaps, independent of any sheet.
public actor SwapBalanceRefresher {
    public typealias Refresh = @Sendable (SendBalanceRefreshTarget, [SwapBalanceRefresh]) async throws -> Set<String>
    private let database: OathDatabase
    private let refresh: Refresh
    private let delays: [Duration]
    private let sleep: @Sendable (Duration) async throws -> Void
    private var enabled = false
    private var observer: Task<Void, Never>?
    private var retryTimer: Task<Void, Never>?
    private var epoch = UUID()
    private var rescan = false
    private var flights: [SendBalanceRefreshTarget: (UUID, Task<Void, Never>)] = [:]
    private var queued: [SendBalanceRefreshTarget] = []
    private var rerun: Set<SendBalanceRefreshTarget> = []
    private var cursor: SendBalanceRefreshTarget?
    private var reachedEnd = false
    private var loading: UUID?

    public init(database: OathDatabase, refresh: @escaping Refresh) {
        self.database = database; self.refresh = refresh
        delays = [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16)]
        sleep = { try await Task.sleep(for: $0) }
    }
    init(database: OathDatabase, delays: [Duration], sleep: @escaping @Sendable (Duration) async throws -> Void,
         refresh: @escaping Refresh) {
        self.database = database; self.delays = Array(delays.prefix(10)); self.sleep = sleep; self.refresh = refresh
    }

    /// Observe journal changes independently of the presenting screen. The
    /// slow retry also covers offline/indexer delays beyond the initial burst.
    public func resume() async {
        if !enabled {
            enabled = true
            let ticket = UUID(); epoch = ticket
            observer = Task {
                while enabled, epoch == ticket, !Task.isCancelled {
                    do {
                        for try await _ in database.observeSwapBalanceRefreshSignal() {
                            guard enabled, epoch == ticket, !Task.isCancelled else { return }
                            await reschedule()
                        }
                        return
                    } catch {
                        if Task.isCancelled || error is CancellationError { return }
                        OathDiagnostics.record(error, component: "swap", operation: "balance_refresh_observe")
                        do { try await Task.sleep(for: .seconds(15)) } catch { return } // Lifecycle cancellation.
                    }
                }
            }
            retryTimer = Task {
                while enabled, epoch == ticket, !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return } // Lifecycle cancellation.
                    guard enabled, epoch == ticket, !Task.isCancelled else { return }
                    await reschedule()
                }
            }
        } else {
            await reschedule()
        }
        // The observation's initial value performs the first scan. Starting a
        // second scan here would duplicate the initial retry burst.
    }
    private func reschedule() async {
        cursor = nil; reachedEnd = false
        // A new settlement must not be lost behind an older in-flight read.
        for target in flights.keys { rerun.insert(target) }
        if loading != nil { rescan = true; return }
        await fillQueue()
    }
    public func request(_ target: SendBalanceRefreshTarget) {
        guard enabled else { return } // Durable intent remains while locked.
        if flights[target] != nil { rerun.insert(target); return }
        enqueue(target); pump()
    }
    public func pause() {
        enabled = false; epoch = UUID(); observer?.cancel(); observer = nil; retryTimer?.cancel(); retryTimer = nil
        rescan = false; queued.removeAll(); rerun.removeAll(); loading = nil
        let tasks = flights.values.map(\.1)
        flights.removeAll()
        for task in tasks { task.cancel() }
    }
    private func enqueue(_ target: SendBalanceRefreshTarget) {
        guard !queued.contains(target), flights[target] == nil, queued.count < 64 else { return }
        queued.append(target)
    }
    private func fillQueue() async {
        guard enabled, !reachedEnd, loading == nil, queued.count < 64 else { return }
        let ticket = UUID(); loading = ticket
        defer {
            if loading == ticket {
                loading = nil
                if rescan, enabled {
                    rescan = false
                    Task { await self.reschedule() }
                }
            }
        }
        do {
            let targets = try await database.pendingSwapBalanceRefreshTargets(after: cursor, limit: 64 - queued.count)
            guard enabled, loading == ticket else { return }
            if let last = targets.last { cursor = last } else { reachedEnd = true }
            for target in targets { enqueue(target) }
            pump()
        } catch { OathDiagnostics.record(error, component: "swap", operation: "balance_refresh_resume") }
    }
    private func pump() {
        while enabled, flights.count < 4, !queued.isEmpty {
            let target = queued.removeFirst(), id = UUID()
            let task = Task {
                await OathDiagnostics.$chain.withValue(target.networkID) {
                    await OathDiagnostics.$operationID.withValue(id) { await self.run(target) }
                }
                await self.finished(target, id: id)
            }
            flights[target] = (id, task)
        }
    }
    private func run(_ target: SendBalanceRefreshTarget) async {
        for (attempt, delay) in delays.enumerated() {
            do {
                try Task.checkCancellation()
                if delay > .zero { try await sleep(delay) }
                try Task.checkCancellation()
                let sends = try await database.pendingSwapBalanceRefreshes(target)
                if sends.isEmpty { return }
                let observed = try await refresh(target, sends)
                try Task.checkCancellation()
                // A buggy adapter cannot acknowledge another wallet's work.
                let validIDs = observed.intersection(Set(sends.map(\.id)))
                try await database.completeSwapBalanceRefreshes(sends.filter { validIDs.contains($0.id) })
                if try await database.pendingSwapBalanceRefreshes(target).isEmpty { return }
                // Indexer propagation is expected. Keep the job pending and
                // retry even if the RPC succeeded with stale pre-send data.
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                OathDiagnostics.record(error, component: "swap", operation: "balance_refresh",
                    context: ["chain": target.networkID, "stage": "balance", "attempt": String(attempt + 1)])
            }
        }
    }
    private func finished(_ target: SendBalanceRefreshTarget, id: UUID) async {
        guard flights[target]?.0 == id else { return }
        flights[target] = nil
        if enabled, rerun.remove(target) != nil { enqueue(target) }
        pump()
        // Completed targets make room for more durable targets without keeping
        // an unbounded queue or immediately restarting an exhausted burst.
        if enabled { await fillQueue() }
    }
}
