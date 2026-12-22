import Foundation

@MainActor enum CheckSwapSettlementLoop {
    struct Row: Identifiable, Sendable { let id: String }
    final class State {
        var active = true, turns = 0, checking = 0, maximum = 0
        var seen: [String: Int] = [:]
    }
    static func run() async throws {
        let state = State()
        let rows = (0..<70).map { Row(id: String(format: "%03d", $0)) }
        try await OathSwapSettlementLoop.run(active: { state.active }, page: { after in
            Array(rows.filter { after == nil || $0.id > after! }.prefix(32))
        }, refresh: { row in
            state.checking += 1; state.maximum = max(state.maximum, state.checking)
            state.seen[row.id, default: 0] += 1
            await Task.yield()
            state.checking -= 1
        }, waitForWork: { preconditionFailure("Active receipts must retain their retry interval") }, pause: { @MainActor in
            state.turns += 1
            if state.turns == 10 { state.active = false }
        })
        precondition(state.seen.count == 70 && state.seen.values.allSatisfy { $0 == 10 }, "No newest-50 limit or eight-attempt cutoff")
        precondition(state.maximum <= 4, "Bound parallel destination requests")

        let idle = State()
        try await OathSwapSettlementLoop.run(active: { idle.active }, page: { after in
            idle.turns += 1
            return idle.checking == 1 && after == nil ? [Row(id: "new")] : []
        }, refresh: { row in idle.seen[row.id] = 1 }, waitForWork: { @MainActor in
            precondition(idle.turns == 1)
            idle.checking = 1
        }, pause: { @MainActor in idle.active = false })
        precondition(idle.turns == 3 && idle.seen == ["new": 1], "Wake an idle wallet once, then process the new receipt")

        let cancelled = State()
        let task = Task { @MainActor in
            try await OathSwapSettlementLoop.run(active: { cancelled.active }, page: { _ in [Row(id: "pending")] },
                refresh: { _ in
                    cancelled.checking += 1
                    do { try await Task.sleep(for: .seconds(30)) } catch { } // Expected parent cancellation.
                    cancelled.checking -= 1
                }, waitForWork: { preconditionFailure("Cancellation during an active batch") })
        }
        while cancelled.checking == 0 { await Task.yield() }
        task.cancel()
        do { try await task.value } catch is CancellationError { }
        precondition(cancelled.checking == 0, "Foreground/wallet teardown cancels in-flight reads")
        print("Settlement worker passed: 70 receipts, 10 rounds, four concurrent reads, cancellation, no retry cutoff.")
    }
}
