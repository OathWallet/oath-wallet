import Foundation

/// Bounded read-only recovery for every page of persisted receipts. A transient
/// provider miss never removes an order. Cancelling the owner cancels its reads.
enum OathSwapSettlementLoop {
    @MainActor static func run<Row: Identifiable & Sendable>(
        active: @escaping @MainActor @Sendable () -> Bool,
        page: @escaping @MainActor @Sendable (String?) async throws -> [Row],
        refresh: @escaping @MainActor @Sendable (Row) async -> Void,
        waitForWork: @escaping @Sendable () async throws -> Void,
        pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(12)) }
    ) async throws where Row.ID == String {
        while !Task.isCancelled, active() {
            var after: String?
            repeat {
                try Task.checkCancellation()
                let rows = try await page(after)
                guard active(), !Task.isCancelled else { return }
                guard !rows.isEmpty else { break }
                for start in stride(from: 0, to: rows.count, by: 4) {
                    guard active(), !Task.isCancelled else { return }
                    await withTaskGroup(of: Void.self) { group in
                        for row in rows[start..<min(start + 4, rows.count)] {
                            group.addTask { [row, active, refresh] in
                                guard await active(), !Task.isCancelled else { return }
                                await refresh(row)
                            }
                        }
                    }
                }
                after = rows.last?.id
            } while active() && !Task.isCancelled
            if after == nil { try await waitForWork() }
            else { try await pause() }
        }
    }
}
