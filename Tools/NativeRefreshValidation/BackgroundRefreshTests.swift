import XCTest
import OathDiagnostics
@testable import RefreshActionCore

@MainActor private final class RefreshGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var start: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation {
            continuation = $0
            start?.resume(); start = nil
        }
    }
    func waitUntilStarted() async {
        if continuation != nil { return }
        await withCheckedContinuation { start = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
}

private actor BackgroundReports: DiagnosticTransport {
    var events = [DiagnosticEvent]()
    func upload(_ events: [DiagnosticEvent]) async throws { self.events += events }
}

@MainActor final class BackgroundRefreshTests: XCTestCase {
    func testHomeAndAssetRefreshIntervalsEndWhileAProviderIsStillRunning() async throws {
        for duration in [Duration.seconds(2), .milliseconds(1_500)] {
            let refresh = BackgroundRefresh(), provider = RefreshGate()
            let start = ContinuousClock.now
            let pending = try await refresh.present(for: duration, action: { await provider.wait() }, onCompletion: { _ in })
            XCTAssertGreaterThanOrEqual(start.duration(to: .now), duration)
            XCTAssertNil(pending)

            await provider.waitUntilStarted()
            provider.resume()
            for _ in 0..<100 where refresh.outcome == nil { await Task.yield() }
            XCTAssertEqual(refresh.outcome, .succeeded)
        }
    }

    func testProductionTimerRunsForTwoAndAHalfSeconds() async throws {
        let refresh = BackgroundRefresh()
        let clock = ContinuousClock(), start = ContinuousClock.now
        let result = try await refresh.present(action: {}, onCompletion: { _ in })
        XCTAssertGreaterThanOrEqual(start.duration(to: clock.now), .milliseconds(2_500))
        XCTAssertEqual(result, .succeeded)
    }

    func testSlowWorkOutlivesPresentationAndFurtherPullsReuseIt() async throws {
        let refresh = BackgroundRefresh(), provider = RefreshGate(), timer = RefreshGate()
        var starts = 0, completions = [RefreshAction.Outcome](), workWasCancelled = false
        let action: @MainActor @Sendable () async throws -> Void = {
            starts += 1
            await provider.wait()
            workWasCancelled = Task.isCancelled
        }
        let first = Task {
            try await refresh.present(action: action, onCompletion: { completions.append($0) }, wait: {
                XCTAssertEqual($0, .milliseconds(2_500))
                await timer.wait()
            })
        }
        await provider.waitUntilStarted(); await timer.waitUntilStarted()
        XCTAssertEqual(starts, 1)
        timer.resume()
        let pending = try await first.value
        XCTAssertNil(pending, "A slow provider must not keep the presentation open")
        XCTAssertTrue(completions.isEmpty)

        let secondTimer = RefreshGate()
        let second = Task {
            try await refresh.present(action: action, onCompletion: { _ in XCTFail("Duplicate work") }, wait: { _ in
                await secondTimer.wait()
            })
        }
        await secondTimer.waitUntilStarted()
        XCTAssertEqual(starts, 1, "Repeated pulls reuse in-flight work")
        provider.resume()
        for _ in 0..<100 where completions.isEmpty { await Task.yield() }
        XCTAssertEqual(completions, [.succeeded])
        XCTAssertFalse(workWasCancelled, "Ending the first presentation must preserve provider work")
        secondTimer.resume()
        let result = try await second.value
        XCTAssertEqual(result, .succeeded)
    }

    func testFastWorkKeepsTheFullPresentationIntervalAndCanRefreshAgain() async throws {
        let refresh = BackgroundRefresh(), timer = RefreshGate()
        var completions = 0, presentations = 0
        let task = Task {
            let result = try await refresh.present(action: {}, onCompletion: { _ in completions += 1 }, wait: {
                XCTAssertEqual($0, .milliseconds(2_500))
                await timer.wait()
            })
            presentations += 1
            return result
        }
        await timer.waitUntilStarted()
        for _ in 0..<100 where completions == 0 { await Task.yield() }
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(presentations, 0, "Fast work cannot dismiss before the presentation timer")
        timer.resume()
        let result = try await task.value
        XCTAssertEqual(result, .succeeded)
        _ = try await refresh.present(action: {}, onCompletion: { _ in completions += 1 }, wait: { _ in
            for _ in 0..<100 where completions == 1 { await Task.yield() }
        })
        XCTAssertEqual(completions, 2, "A completed provider can start fresh work on the next pull")
    }

    func testCancellationInvalidatesOldWorkAndAllowsNewOwner() async throws {
        let refresh = BackgroundRefresh(), provider = RefreshGate()
        var obsoleteCompletions = 0, wasCancelled = false
        _ = try await refresh.present(action: {
            await provider.wait()
            wasCancelled = Task.isCancelled
            throw NSError(domain: "RefreshFixture.Obsolete", code: 1)
        }, onCompletion: { _ in obsoleteCompletions += 1 }, wait: { _ in await provider.waitUntilStarted() })
        refresh.cancel()
        let replacement = try await refresh.present(action: {}, onCompletion: { _ in }, wait: { _ in
            for _ in 0..<100 where refresh.outcome == nil { await Task.yield() }
        })
        XCTAssertEqual(replacement, .succeeded)
        provider.resume()
        for _ in 0..<100 where !wasCancelled { await Task.yield() }
        XCTAssertTrue(wasCancelled)
        XCTAssertEqual(obsoleteCompletions, 0)
        XCTAssertEqual(refresh.outcome, .succeeded, "Late obsolete callbacks cannot replace the current result")

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await refresh.present(action: { XCTFail("Cancelled presentation started work") },
                onCompletion: { _ in }, wait: { _ in XCTFail("Cancelled presentation started its timer") })
        }
        do { _ = try await cancelled.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
    }

    func testFailureAfterPresentationStillReportsThroughSharedDiagnostics() async throws {
        let reports = BackgroundReports()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        OathDiagnostics.configure(file: file, transport: reports)
        let refresh = BackgroundRefresh(), provider = RefreshGate()
        var completed: RefreshAction.Outcome?, operationID: UUID?
        let result = try await refresh.present(action: {
            operationID = OathDiagnostics.operationID
            await provider.wait()
            throw NSError(domain: "RefreshFixture.Background", code: 71)
        }, onCompletion: { completed = $0 }, wait: { _ in await provider.waitUntilStarted() })
        XCTAssertNil(result)
        provider.resume()
        for _ in 0..<100 where completed == nil { await Task.yield() }
        XCTAssertEqual(completed, .failed)
        for _ in 0..<100 {
            if await reports.events.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let events = await reports.events
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.error.code, 71)
        XCTAssertEqual(events.first?.operationID, operationID)
        XCTAssertEqual(events.first?.component, "OathNativeRefresh")
    }

    func testTimedCheckAcknowledgesRequestWithoutCompletingProvider() async throws {
        let refresh = BackgroundRefresh(), provider = RefreshGate()
        var cycle = RefreshCycle()
        XCTAssertTrue(cycle.begin())
        var completed = false
        let outcome = try await refresh.present(action: { await provider.wait() },
            onCompletion: { _ in completed = true }, wait: { _ in await provider.waitUntilStarted() })
        XCTAssertNil(outcome)
        cycle.acknowledge()
        XCTAssertEqual(cycle.phase, .acknowledged)
        XCTAssertFalse(completed)
        XCTAssertFalse(cycle.begin(), "The check cannot start overlapping work")
        cycle.returnToRest()
        cycle.pull(distance: 0, isDragging: false)
        XCTAssertEqual(cycle.phase, .idle)
        provider.resume()
        for _ in 0..<100 where !completed { await Task.yield() }
        XCTAssertTrue(completed, "Provider must still publish after the timed check disappears")
        XCTAssertEqual(refresh.outcome, .succeeded)
    }

    func testTimedReturnNeverClaimsSuccessOrRearmsBeforeRest() {
        var cycle = RefreshCycle()
        XCTAssertTrue(cycle.begin())
        cycle.finishPresentation()
        XCTAssertEqual(cycle.phase, .refreshing)
        XCTAssertTrue(cycle.isReturning)
        XCTAssertFalse(cycle.begin())
        cycle.pull(distance: 40, isDragging: false)
        XCTAssertTrue(cycle.isReturning)
        cycle.pull(distance: 0, isDragging: false)
        XCTAssertEqual(cycle.phase, .idle)
        XCTAssertTrue(cycle.begin())
    }
}
