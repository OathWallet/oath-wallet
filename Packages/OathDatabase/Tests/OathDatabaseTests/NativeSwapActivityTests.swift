import Foundation
import XCTest
@testable import OathDatabase

extension NativeSwapHistoryTests {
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
