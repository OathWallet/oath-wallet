import Foundation
import GRDB
import XCTest
@testable import OathDatabase

extension NativeSwapHistoryTests {
    func testRecentHiddenTransfersCannotPushABridgeOffTheFirstPage() async throws {
        let example = try XCTUnwrap(examples().first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let leg = example.source
        try await db.pool.write { sql in
            // Zero incoming transfers are hidden by the same safety rules as full History.
            for i in 1...12 {
                let id = "zero-\(i)", time = Double(100 + i)
                try TransactionRecord(id: id, networkID: leg.network, hash: id, state: "confirmed", timestamp: time, updatedAt: time).insert(sql)
                try ActivityRecord(id: id, walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: id,
                    assetID: leg.network + ":native", direction: "incoming", amountAtomic: "0", counterparty: "fixture", timestamp: time).insert(sql)
            }
        }
        let page = try await db.chainHistory(walletID: "w", currency: "USD", limit: 2, homeScope: true)
        XCTAssertEqual(page.map(\.id), ["exchange:" + route.uuidString])
    }

    func testHomeHistoryPageWithAnExistingBridgeAndLargeLedger() async throws {
        guard ProcessInfo.processInfo.environment["OATH_HOME_BENCHMARK"] == "1" else {
            throw XCTSkip("Opt-in host benchmark")
        }
        let example = try XCTUnwrap(examples().first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let leg = example.source
        try await db.pool.write { sql in
            for i in 1...5000 {
                let id = "earlier-\(i)", time = 99 - Double(i) / 100
                try TransactionRecord(id: id, networkID: leg.network, hash: id, state: "confirmed", timestamp: time, updatedAt: time).insert(sql)
                try ActivityRecord(id: id, walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: id,
                    assetID: leg.network + ":native", direction: "incoming", amountAtomic: "1", counterparty: "fixture", timestamp: time).insert(sql)
            }
        }
        var times: [Double] = []
        for _ in 0..<7 {
            let start = Date()
            let page = try await db.chainHistory(walletID: "w", currency: "USD", limit: 51, homeScope: true)
            times.append(Date().timeIntervalSince(start) * 1000)
            XCTAssertEqual(page.count, 51)
            XCTAssertEqual(page.first?.id, "exchange:" + route.uuidString)
        }
        print("HOME_BENCHMARK bridge_history rows=5000 median_ms=\(times.sorted()[3])")
        for limit in [6, 51] {
            var samples: [Double] = []
            for _ in 0..<5 {
                let start = Date()
                var observation = db.observeChainHistory(walletID: "w", networkID: leg.network, accountID: leg.account,
                    assetID: leg.network + ":native", currency: "USD", limit: limit).makeAsyncIterator()
                let page = try await observation.next()
                samples.append(Date().timeIntervalSince(start) * 1000)
                XCTAssertEqual(page?.count, limit)
            }
            print("ASSET_HISTORY first_observation limit=\(limit) median_ms=\(samples.sorted()[2])")
        }
    }

    func testSettlementWaitWakesWhenAnActiveRouteHandsOffItsSignedOrders() async throws {
        let example = try XCTUnwrap(examples().first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let initial = try await db.pendingNativeSwapOrders(walletID: "w")
        XCTAssertTrue(initial.isEmpty)
        let awakened = expectation(description: "Signed orders handed to settlement")
        let waiter = Task {
            try await db.waitForPendingNativeSwap(walletID: "w")
            if !Task.isCancelled { awakened.fulfill() }
        }
        defer { waiter.cancel() }
        try await db.setNativeSwapRouteState(id: route.uuidString, walletID: "w", state: "paused")
        await fulfillment(of: [awakened], timeout: 5)
        waiter.cancel()
        try await waiter.value
        let pending = try await db.pendingNativeSwapOrders(walletID: "w")
        XCTAssertTrue(pending.contains { $0.id == example.order })
    }

    func testActivityRetainsUnresolvedRoutesBeyondRecentHistory() async throws {
        let example = try XCTUnwrap(examples().first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        // Legacy route bookkeeping claimed completion before destination credit.
        try await db.setNativeSwapRouteState(id: route.uuidString, walletID: "w", state: "completed")
        for _ in 0..<32 {
            let recent = UUID()
            try await db.saveNativeSwapRoute(id: recent, walletID: "w", terms: Data([1]), seal: Data(repeating: 1, count: 32))
            try await db.setNativeSwapRouteState(id: recent.uuidString, walletID: "w", state: "completed")
        }
        var stream = await db.observeNativeSwapActivity(walletID: "w").makeAsyncIterator()
        let value = try await stream.next()
        let snapshot = try XCTUnwrap(value)
        XCTAssertEqual(snapshot.routes.count, 31, "Thirty recent routes plus the older unresolved operation")
        XCTAssertEqual(snapshot.routes.first(where: { $0.route.id == route.uuidString })?.actions.count, 2)
        XCTAssertTrue(snapshot.orders.isEmpty)
    }

    func testActivityGroupsApprovalsAndTracksRealCrossChainPayouts() async throws {
        for example in try examples() {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
            var activity = await db.observeNativeSwapActivity(walletID: "w").makeAsyncIterator()
            let firstValue = try await activity.next()
            let first = try XCTUnwrap(firstValue)
            XCTAssertEqual(first.routes.count, 1, example.name)
            XCTAssertEqual(first.routes.first?.route.id, route.uuidString)
            XCTAssertEqual(Set(first.routes.first?.actions.map(\.id) ?? []), [example.order, example.approval])
            XCTAssertTrue(first.orders.isEmpty, "Approval and swap journals must not duplicate their parent operation")
            XCTAssertNil(first.routes.first?.actions.first(where: { $0.stage == "swap" })?.payout)
            try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
            let updatedValue = try await activity.next()
            let updated = try XCTUnwrap(updatedValue)
            XCTAssertEqual(updated.routes.first?.actions.first(where: { $0.stage == "swap" })?.payout?.amount,
                           example.destination.amount, example.name)
            XCTAssertEqual(updated.routes.first?.actions.first(where: { $0.stage == "swap" })?.payout?.network,
                           example.destination.network, example.name)
            var otherWallet = await db.observeNativeSwapActivity(walletID: "another-wallet").makeAsyncIterator()
            let other = try await otherWallet.next()
            XCTAssertTrue(other?.routes.isEmpty == true && other?.orders.isEmpty == true, "No cross-wallet activity leakage")
        }
    }
}
