import Foundation
import GRDB

public struct NativeSwapRouteRecord: FetchableRecord, Decodable, Equatable, Sendable {
    public let id, walletID, state: String
    public let terms, seal: Data
    public let reason: String?
    public let receiptDetails: NativeSwapReceiptDetails?
    public let createdAt: TimeInterval
    public let settledAt: TimeInterval?
}

public struct NativeSwapRouteReceipt: Equatable, Sendable {
    public let route: NativeSwapRouteRecord
    public let actions: [NativeSwapOrder]
    public init(route: NativeSwapRouteRecord, actions: [NativeSwapOrder]) {
        self.route = route; self.actions = actions
    }
}

extension OathDatabase {
    public func saveNativeSwapRoute(id: UUID, walletID: String, terms: Data, seal: Data,
                                    receiptDetails: NativeSwapReceiptDetails? = nil) async throws {
        guard !terms.isEmpty, terms.count <= 2_000_000, seal.count == 32 else { throw StoreError.invalidValue("route terms") }
        try await storageWrite { db in
            if let existing = try NativeSwapRouteRecord.fetchOne(db, sql: "SELECT * FROM nativeSwapRoutes WHERE id=?", arguments: [id.uuidString]) {
                guard existing.walletID == walletID, existing.terms == terms, existing.seal == seal else { throw StoreError.invalidValue("route identity") }
                return
            }
            try db.execute(sql: "INSERT INTO nativeSwapRoutes(id,walletID,terms,seal,createdAt,receiptDetails) VALUES(?,?,?,?,?,?)",
                           arguments: [id.uuidString, walletID, terms, seal, Date.now.timeIntervalSince1970,
                                       try receiptDetails.map { try JSONEncoder().encode($0) }])
        }
    }

    public func nativeSwapRoute(id: String, walletID: String) async throws -> NativeSwapRouteRecord? {
        try await pool.read { db in
            try NativeSwapRouteRecord.fetchOne(db, sql: "SELECT * FROM nativeSwapRoutes WHERE id=? AND walletID=?", arguments: [id, walletID])
        }
    }

    public func observeActiveSwapRoutes(walletID: String) -> AsyncThrowingStream<[String], Error> {
        stream(observing: ["nativeSwapRoutes"]) { db in
            try String.fetchAll(db, sql: "SELECT id FROM nativeSwapRoutes WHERE walletID=? AND state='active' ORDER BY createdAt", arguments: [walletID])
        }
    }

    /// Funding and provider delays can clear while the original authorization is still valid.
    public func setNativeSwapRouteWaiting(id: String, walletID: String, reason: String?) async throws {
        guard reason == nil || ["funds", "gas", "provider", "price", "fee_limit", "route"].contains(reason) else { throw StoreError.invalidValue("route wait") }
        try await storageWrite { db in
            try db.execute(sql: "UPDATE nativeSwapRoutes SET reason=? WHERE id=? AND walletID=? AND state='active' AND reason IS NOT ?",
                           arguments: [reason, id, walletID, reason])
        }
    }

    public func setNativeSwapRouteState(id: String, walletID: String, state: String, reason: String? = nil) async throws {
        guard ["completed", "paused", "failed", "refunded", "partial"].contains(state), (reason?.utf8.count ?? 0) <= 64
        else { throw StoreError.invalidValue("route outcome") }
        try await storageWrite { db in
            try db.execute(sql: "UPDATE nativeSwapRoutes SET state=?,reason=?,settledAt=COALESCE(settledAt,?) WHERE id=? AND walletID=? AND state='active'",
                           arguments: [state, reason, Date.now.timeIntervalSince1970, id, walletID])
        }
    }
}
