import Foundation
import GRDB
import OathAnkr
import XCTest
@testable import OathDatabase

@MainActor final class NativeSwapHistoryTests: XCTestCase {
    struct Leg: Decodable, Sendable {
        let hash: String
        let chain: UInt64
        let amount, address, symbol: String
        let decimals: Int
        var network: String {
            switch chain {
            case 728126428: "tron"
            case 20000000000001: "bitcoin"
            default: EVMSendNetwork.allCases.first { $0.chainID == chain }!.rawValue
            }
        }
        var family: String { ["tron", "bitcoin"].contains(network) ? network : "evm" }
        var reference: String {
            let natives = ["0x0000000000000000000000000000000000000000", "0x3600000000000000000000000000000000000000",
                           "0x471ece3750da237f93b8e339c536989b8978a438", "t9yd14nj9j7xab4dbgeix9h8unkkhxuwbwb", "bitcoin"]
            return natives.contains(address.lowercased()) ? "native" : address.lowercased()
        }
        var ledgerDecimals: Int { reference == "native" && family == "evm" ? 18 : decimals }
        var ledgerAmount: String { get throws { try HistoryAtomicScale.amount(amount, from: decimals, to: ledgerDecimals) } }
        var account: String { "account-" + network }
        var owner: String { "owner-" + network }
        var asset: String { network + ":" + reference }
        var tx: String { network + ":" + hash }
        var assetRecord: AssetRecord {
            .init(id: asset, networkID: network, reference: reference, name: symbol, symbol: symbol, decimals: ledgerDecimals)
        }
        var payout: NativeSwapPayout {
            .init(.init(asset: .init(id: asset, networkID: network, reference: reference, name: symbol, symbol: symbol, decimals: decimals),
                        recipient: owner, hash: hash, amount: amount))
        }
    }
    struct Transfer: Decodable, Sendable {
        let name, tool: String
        let source, destination: Leg
        var order: String { "swap:" + String(source.hash.suffix(64)) }
        var approval: String { "swap:" + String(repeating: "a", count: 64) }
    }
    func examples() throws -> [Transfer] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeSwapHistory/reported-transfers.json")
        return try JSONDecoder().decode([Transfer].self, from: Data(contentsOf: url))
    }
    func fixture(_ example: Transfer, at url: URL, legacy: Bool = false) async throws -> (OathDatabase, UUID) {
        let db = try await OathDatabase.open(at: url), route = UUID()
        let legs = [example.source, example.destination]
        var assets = legs.map(\.assetRecord)
        for leg in legs where leg.reference != "native" {
            assets.append(.init(id: leg.network + ":native", networkID: leg.network, reference: "native", name: "Gas", symbol: "GAS", decimals: 18))
        }
        try await db.seed(networks: legs.enumerated().map { i, leg in
            .init(id: leg.network, name: leg.network, family: leg.family, symbol: leg.symbol,
                  decimals: leg.family == "evm" ? 18 : leg.decimals, derivationPath: "", logo: "", sortOrder: i)
        }, assets: assets)
        try await db.importWalletIfNeeded(.init(id: "w", name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1),
            accounts: legs.map { .init(id: $0.account, walletID: "w", networkID: $0.network, address: $0.owner, derivationPath: "") })
        let details = NativeSwapReceiptDetails(amount: example.source.amount, decimals: example.source.decimals, fiat: nil,
            currency: "USD", estimatedSeconds: 30, destinationAsset: .init(network: example.destination.network,
                reference: example.destination.reference, symbol: example.destination.symbol, decimals: example.destination.decimals))
        try await db.saveNativeSwapRoute(id: route, walletID: "w", terms: Data([1]), seal: Data(repeating: 1, count: 32), receiptDetails: details)
        try await db.trackNativeSwap(id: example.order, walletID: "w", accountID: example.source.account, network: example.source.network,
            source: example.source.chain, destination: example.destination.chain, tool: example.tool, stage: "swap",
            pay: example.source.symbol, receive: example.destination.symbol, payReference: legacy ? nil : example.source.reference,
            receiveReference: legacy ? nil : example.destination.reference, recipientAccountID: legacy ? nil : example.destination.account,
            routeID: route.uuidString, routeLeg: 0, routeFee: "20", receiptDetails: details)
        try await db.trackNativeSwap(id: example.approval, walletID: "w", accountID: example.source.account, network: example.source.network,
            source: example.source.chain, destination: example.destination.chain, tool: example.tool, stage: "approve",
            pay: example.source.symbol, receive: example.destination.symbol, routeID: route.uuidString, routeLeg: 0, routeFee: "10")
        try await db.pool.write { sql in
            let leg = example.source
            try TransactionRecord(id: leg.tx, networkID: leg.network, hash: leg.hash, state: "confirmed", blockHeight: 100,
                timestamp: 100, feeAtomic: "20", updatedAt: 100).insert(sql)
            try ActivityRecord(id: "debit", walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: leg.tx,
                assetID: leg.asset, direction: "outgoing", amountAtomic: leg.ledgerAmount, counterparty: "router", timestamp: 100).insert(sql)
            try ActivityRecord(id: "call", walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: leg.tx,
                assetID: leg.network + ":native", direction: "outgoing", amountAtomic: "0", counterparty: "router", timestamp: 100).insert(sql)
            try SendRecord(id: example.order, walletID: "w", accountID: leg.account, networkID: leg.network, assetID: leg.asset,
                idempotencyKey: example.order, recipient: "router", amountAtomic: leg.ledgerAmount, state: "confirmed", signedPayload: Data([1]),
                transactionID: leg.tx, createdAt: 90, updatedAt: 100).insert(sql)
            // Optimistic and indexed records represent the same source debit.
            try ActivityRecord(id: leg.account + ":" + leg.hash + ":" + leg.reference, walletID: "w", accountID: leg.account,
                networkID: leg.network, transactionID: leg.tx, assetID: leg.asset, direction: "outgoing", amountAtomic: leg.ledgerAmount,
                counterparty: "router", timestamp: 90).insert(sql)
            try TransactionRecord(id: "approve", networkID: leg.network, hash: "0x" + String(repeating: "a", count: 64), state: "confirmed",
                blockHeight: 99, timestamp: 99, feeAtomic: "10", updatedAt: 99).insert(sql)
            try ActivityRecord(id: "approve", walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: "approve",
                assetID: leg.network + ":native", direction: "outgoing", amountAtomic: "0", counterparty: "router", timestamp: 99).insert(sql)
            try SendRecord(id: example.approval, walletID: "w", accountID: leg.account, networkID: leg.network, assetID: leg.network + ":native",
                idempotencyKey: example.approval, recipient: "router", amountAtomic: "0", state: "confirmed", signedPayload: Data([1]),
                transactionID: "approve", createdAt: 89, updatedAt: 99).insert(sql)
        }
        return (db, route)
    }
    func receive(_ leg: Leg, in db: OathDatabase, hash: String? = nil, state: String = "confirmed", amount: String? = nil) async throws {
        try await db.pool.write { sql in
            let hash = hash ?? leg.hash, tx = leg.network + ":" + hash
            try TransactionRecord(id: tx, networkID: leg.network, hash: hash, state: state, blockHeight: state == "confirmed" ? 101 : nil,
                timestamp: 101, feeAtomic: "3", updatedAt: 101).insert(sql)
            try ActivityRecord(id: tx, walletID: "w", accountID: leg.account, networkID: leg.network, transactionID: tx,
                assetID: leg.asset, direction: "incoming", amountAtomic: try amount ?? leg.ledgerAmount, counterparty: "bridge", timestamp: 101).insert(sql)
        }
    }

    func testReportedTransfersJoinSourceApprovalAndExactPayoutInEveryScope() async throws {
        for example in try examples() {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
            let pending = try await db.chainHistory(walletID: "w", currency: "USD")
            XCTAssertEqual(pending.count, 1, example.name)
            XCTAssertEqual(pending.first?.entry.state, "pending")
            XCTAssertNil(pending.first?.receivedAtomic, "Never show a quote as an actual receipt")
            try await receive(example.destination, in: db)
            let unverified = try await db.chainHistory(walletID: "w", currency: "USD")
            XCTAssertEqual(unverified.count, 2, "Indexing alone cannot correlate different hashes")
            try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
            let rows = try await db.chainHistory(walletID: "w", currency: "USD")
            XCTAssertEqual(rows.count, 1, example.name)
            let item = try XCTUnwrap(rows.first)
            XCTAssertEqual(item.id, "exchange:" + route.uuidString)
            XCTAssertEqual(item.entry.direction, "bridge")
            XCTAssertEqual(item.entry.amountAtomic, try example.source.ledgerAmount)
            XCTAssertEqual(item.receivedAtomic, try example.destination.ledgerAmount)
            XCTAssertEqual(item.outputHolding?.decimals, example.destination.ledgerDecimals)
            XCTAssertEqual(item.outputTransactionHash, example.destination.hash)
            XCTAssertEqual(item.entry.state, "confirmed")
            XCTAssertEqual(item.routeOutcome, "complete")
            for leg in [example.source, example.destination] {
                let scoped = try await db.chainHistory(walletID: "w", networkID: leg.network, accountID: leg.account, assetID: leg.asset, currency: "USD")
                XCTAssertEqual(scoped.map(\.id), [item.id], example.name + " " + leg.network)
                let searched = try await db.chainHistory(walletID: "w", currency: "USD", search: leg.hash)
                XCTAssertEqual(searched.map(\.id), [item.id])
                let details = try await db.transactionDetails(accountID: leg.account, transactionID: leg.tx)
                XCTAssertEqual(details?.swap?.id, item.id)
            }
            let approval = try await db.transactionDetails(accountID: example.source.account, transactionID: "approve")
            XCTAssertEqual(approval?.transaction.feeAtomic, "10", "Keep the actual approval receipt")
            let detail = try await db.transactionDetails(accountID: example.source.account, transactionID: example.source.tx)
            XCTAssertEqual(Set(detail?.relatedTransactions.map(\.entry.transactionID) ?? []), ["approve", example.destination.tx])
            let rawApproval = try await db.transactionDetails(accountID: example.source.account, transactionID: "approve", includeSwap: false)
            XCTAssertNil(rawApproval?.swap)
            XCTAssertTrue(rawApproval?.relatedTransactions.isEmpty == true)
            let rawCount = try await db.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM activity") }
            XCTAssertEqual(rawCount, 5, "Grouping never deletes ledger records")
        }
    }

    func testVerifiedSettlementBeforeIndexerAndLegacyMigration() async throws {
        let example = try examples()[1]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger")
        let (db, _) = try await fixture(example, at: url, legacy: true)
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        let before = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(before.first?.receivedAtomic, "9960636000000000000")
        XCTAssertNil(before.first?.outputTransactionID)
        try await db.pool.write { sql in
            let original = try XCTUnwrap(String.fetchOne(sql, sql: "SELECT sql FROM sqlite_master WHERE name='indexedSwapHistoryActivity'"))
            try sql.execute(sql: "DROP VIEW walletSwapHistoryActivity; DROP VIEW nativeSwapHistoryMembers; DROP VIEW nativeSwapHistoryGroups; DROP VIEW indexedSwapHistoryActivity")
            try sql.execute(sql: original.replacingOccurrences(of: "CREATE VIEW indexedSwapHistoryActivity", with: "CREATE VIEW walletSwapHistoryActivity"))
            try sql.execute(sql: "DELETE FROM grdb_migrations WHERE identifier='v122_native_swap_history'")
            try sql.execute(sql: "DELETE FROM assets WHERE id=?", arguments: [example.destination.asset])
        }
        let upgraded = try await OathDatabase.open(at: url)
        try await receive(example.destination, in: upgraded)
        let after = try await upgraded.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.receivedAtomic, "9960636000000000000")
        XCTAssertEqual(after.first?.id, before.first?.id)
        XCTAssertEqual(after.first?.outputTransactionID, example.destination.tx)
    }

    func testConfirmedEthereumBridgeRecoversWithExactBNBTokenCredit() async throws {
        let source = Leg(hash: "0xa2d15891bad4a8160745b744406268ddfcff3b10d54315973951f78cf451ba2a",
            chain: 1, amount: "12745077213926121", address: "0x0000000000000000000000000000000000000000", symbol: "ETH", decimals: 18)
        let destination = Leg(hash: "0xacdec4be38ed04af3ea3aba2c928c5d136deb7a55b553fa5ad5b55960aea44f8",
            chain: 56, amount: "20936345858970948108", address: "0x55d398326f99059ff775485246999027b3197955", symbol: "USDT", decimals: 18)
        let example = Transfer(name: "ETH to BNB USDT", tool: "layerswap", source: source, destination: destination)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("ledger")
        let (db, _) = try await fixture(example, at: path)
        let reported = BridgePayout(asset: destination.assetRecord, recipient: destination.owner,
            hash: destination.hash, amount: "20936345858970950000")
        let pending = try await db.transactionDetails(accountID: source.account, transactionID: source.tx)
        XCTAssertEqual(pending?.state, "confirmed")
        XCTAssertEqual(pending?.swap?.routeOutcome, "pending")
        let absent = try await db.indexedBridgeCredit(reported, sourceAccountID: source.account)
        XCTAssertNil(absent)

        try await receive(destination, in: db)
        let indexed = try await db.indexedBridgeCredit(reported, sourceAccountID: source.account)
        let verified = try XCTUnwrap(indexed)
        XCTAssertEqual(verified.amount, destination.amount)
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: NativeSwapPayout(verified))
        try db.pool.close()
        let reopened = try await OathDatabase.open(at: path)
        for leg in [source, destination] {
            let details = try await reopened.transactionDetails(accountID: leg.account, transactionID: leg.tx)
            XCTAssertEqual(details?.state, "confirmed")
            XCTAssertEqual(details?.swap?.routeOutcome, "complete")
            XCTAssertEqual(details?.swap?.receivedAtomic, destination.amount)
        }
    }

    func testOnlyProvenBitcoinReplacementBelongsToBridge() async throws {
        let example = try examples().last!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, _) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let old = "7600d3df86886ca790bfa8b4440df99da2b729825d10dbd944af3e16ec85a1af"
        try await receive(example.destination, in: db)
        try await receive(example.destination, in: db, hash: old, state: "pending")
        try await receive(example.destination, in: db, hash: "unrelated", state: "pending")
        try await db.pool.write { sql in
            for hash in [old, "unrelated"] {
                try sql.execute(sql: "INSERT INTO transactionEvidence(accountID,transactionID,conflictKeys,returnsToWallet,outcome,replacementHash,outcomeAt) VALUES(?,?,X'5B5D',0,'replaced',?,102)",
                    arguments: [example.destination.account, example.destination.network + ":" + hash, hash == old ? example.destination.hash : "different"])
            }
        }
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        let rows = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter { $0.entry.state == "replaced" }.map(\.entry.hash), ["unrelated"])
        let searched = try await db.chainHistory(walletID: "w", currency: "USD", search: old)
        XCTAssertEqual(searched.count, 1)
        XCTAssertEqual(searched.first?.entry.direction, "bridge")
    }

    func testUnrelatedPayoutAndReorgNeverBecomeCompletedBridge() async throws {
        let example = try examples()[2]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, _) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        try await receive(example.destination, in: db, hash: "unrelated")
        try await receive(example.destination, in: db)
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        var rows = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.contains { $0.entry.hash == "unrelated" && $0.entry.direction == "incoming" })
        try await db.pool.write { sql in
            try sql.execute(sql: "INSERT INTO transactionEvidence(accountID,transactionID,conflictKeys,returnsToWallet,outcome,outcomeAt) VALUES(?,?,X'5B5D',0,'reorged',103)",
                arguments: [example.destination.account, example.destination.tx])
        }
        rows = try await db.chainHistory(walletID: "w", currency: "USD")
        let bridge = rows.first { $0.entry.hash == example.source.hash }
        XCTAssertEqual(bridge?.entry.state, "pending")
        XCTAssertNil(bridge?.receivedAtomic)
        XCTAssertEqual(rows.count, 3)
    }

    func testPartialAndRefundUseActualAssetAndPreserveOutcome() async throws {
        for outcome in ["partial", "refunded"] {
            let example = try examples()[0]
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
            let leg = outcome == "refunded" ? example.source : example.destination
            let hash = "0x" + String(repeating: "c", count: 64), amount = "4567"
            try await receive(leg, in: db, hash: hash, amount: amount)
            let payout = NativeSwapPayout(.init(asset: leg.assetRecord, recipient: leg.owner, hash: hash, amount: amount))
            try await db.settleNativeSwap(id: example.order, outcome: outcome == "partial" ? "complete" : outcome, payout: payout)
            try await db.setNativeSwapRouteState(id: route.uuidString, walletID: "w", state: outcome)
            let rows = try await db.chainHistory(walletID: "w", currency: "USD")
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.routeOutcome, outcome)
            XCTAssertEqual(rows.first?.entry.state, "confirmed")
            XCTAssertEqual(rows.first?.receivedAtomic, amount)
            XCTAssertEqual(rows.first?.outputHolding?.assetID, leg.asset)
            XCTAssertEqual(rows.first?.outputTransactionHash, hash)
        }
    }

    func testVerifiedReceiptCannotConsumeAnotherWalletOrMismatchedIndexedAmount() async throws {
        let example = try examples()[0]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, _) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        try await receive(example.destination, in: db, amount: "1")
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        var rows = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(rows.count, 2)
        XCTAssertNil(rows.first { $0.entry.hash == example.source.hash }?.receivedAtomic)
        try await db.importWalletIfNeeded(.init(id: "other", name: "Other", kind: "hd", vaultReference: "fixture-other", createdAt: 1),
            accounts: [.init(id: "other-base", walletID: "other", networkID: "base", address: "different-owner", derivationPath: "")])
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE nativeSwapOrders SET recipientAccountID='other-base' WHERE id=?", arguments: [example.order])
            try sql.execute(sql: "UPDATE activity SET walletID='other',accountID='other-base',amountAtomic=? WHERE transactionID=?",
                arguments: [try example.destination.ledgerAmount, example.destination.tx])
        }
        rows = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.entry.state, "pending")
        XCTAssertNil(rows.first?.receivedAtomic)
        let other = try await db.chainHistory(walletID: "other", currency: "USD")
        XCTAssertEqual(other.count, 1)
        XCTAssertEqual(other.first?.entry.direction, "incoming")
    }

    func testDestinationHomeAccountFilterAndPaginationKeepTheGroupedTransfer() async throws {
        let example = try examples()[0]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, _) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let sourcePath = "m/44'/60'/0'/0/0", destinationPath = "m/44'/60'/1'/0/0"
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE walletAccounts SET derivationPath=? WHERE id=?", arguments: [sourcePath, example.source.account])
            try sql.execute(sql: "UPDATE walletAccounts SET derivationPath=? WHERE id=?", arguments: [destinationPath, example.destination.account])
        }
        try await db.setOriginalHomeAccount(walletID: "w", family: .evm, path: sourcePath)
        try await db.setHomeAccount(walletID: "w", selection: .init(family: .evm, path: destinationPath))
        try await receive(example.destination, in: db)
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        let fast = try await db.chainHistory(walletID: "w", currency: "USD", limit: 1, homeScope: true)
        let searched = try await db.chainHistory(walletID: "w", currency: "USD", search: example.source.hash, homeScope: true)
        XCTAssertEqual(fast.count, 1)
        XCTAssertEqual(searched.map(\.id), fast.map(\.id))
        let item = try XCTUnwrap(fast.first)
        let next = try await db.chainHistory(walletID: "w", currency: "USD", before: .init(timestamp: item.entry.timestamp, id: item.id), homeScope: true)
        XCTAssertTrue(next.isEmpty, "The hidden payout and approval must not reappear on the next page")
    }

    func testSettlementAloneRefreshesHistoryAndNormalDetails() async throws {
        let example = try examples()[0]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, _) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let ready = expectation(description: "history and details are observing")
        let refreshed = expectation(description: "settlement observed in history and details")
        let waiting = Task { @MainActor in
            var history = db.observeChainHistory(walletID: "w", currency: "USD").makeAsyncIterator()
            var details = db.observeTransactionDetails(accountID: example.source.account, transactionID: example.source.tx, currency: "USD").makeAsyncIterator()
            let before = try await history.next(), beforeDetails = try await details.next()
            XCTAssertEqual(before?.first?.entry.state, "pending")
            XCTAssertEqual(beforeDetails??.swap?.routeOutcome, "pending")
            ready.fulfill()
            let after = try await history.next(), afterDetails = try await details.next()
            XCTAssertEqual(after?.count, 1)
            XCTAssertEqual(after?.first?.entry.state, "confirmed")
            XCTAssertEqual(afterDetails??.swap?.receivedAtomic, try example.destination.ledgerAmount)
            refreshed.fulfill()
        }
        await fulfillment(of: [ready], timeout: 5)
        defer { waiting.cancel() }
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        await fulfillment(of: [refreshed], timeout: 5)
    }

    func testAtomicPrecisionConversionIsExact() throws {
        XCTAssertEqual(try HistoryAtomicScale.amount("9960636", from: 6, to: 18), "9960636000000000000")
        XCTAssertEqual(try HistoryAtomicScale.amount("9960636000000000000", from: 18, to: 6), "9960636")
        XCTAssertThrowsError(try HistoryAtomicScale.amount("9960636000000000001", from: 18, to: 6))
        XCTAssertThrowsError(try HistoryAtomicScale.amount("1", from: -1, to: 18))
        let arc = try examples()[1].destination
        let proof = try BridgePayout(asset: .init(id: arc.asset, networkID: "arc", reference: "native", name: "USDC", symbol: "USDC", decimals: 6),
            recipient: arc.owner, hash: arc.hash, amount: arc.amount).ledgerUnits(isEVM: true)
        XCTAssertEqual(proof.amount, "9960636000000000000")
        XCTAssertEqual(proof.asset.decimals, 18)
    }

    func testMultiLegRouteRetainsOneIdentityAndWaitsForFinalPayout() async throws {
        let example = try examples()[0]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (db, route) = try await fixture(example, at: folder.appendingPathComponent("ledger"))
        let finalToken = AssetRecord(id: "base:usdc", networkID: "base", reference: "0x" + String(repeating: "1", count: 40), name: "USDC", symbol: "USDC", decimals: 6)
        let finalDetails = NativeSwapReceiptDetails(amount: example.source.amount, decimals: 18, fiat: nil, currency: "USD", estimatedSeconds: 30,
            destinationAsset: .init(network: "base", reference: finalToken.reference, symbol: "USDC", decimals: 6))
        try await db.seed(networks: [], assets: [finalToken])
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE nativeSwapRoutes SET receiptDetails=? WHERE id=?", arguments: [try JSONEncoder().encode(finalDetails), route.uuidString])
        }
        try await receive(example.destination, in: db)
        try await db.settleNativeSwap(id: example.order, outcome: "complete", payout: example.destination.payout)
        let intermediate = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(intermediate.count, 1)
        XCTAssertEqual(intermediate.first?.entry.state, "pending", "The first leg is not the route's final payout")
        let second = "swap:" + String(repeating: "b", count: 64), hash = "0x" + String(repeating: "b", count: 64)
        try await db.trackNativeSwap(id: second, walletID: "w", accountID: example.destination.account, network: "base", source: 8453, destination: 8453,
            tool: "uniswap", stage: "swap", pay: "ETH", receive: "USDC", payReference: "native", receiveReference: finalToken.reference,
            recipientAccountID: example.destination.account, routeID: route.uuidString, routeLeg: 1, routeFee: "30")
        try await db.pool.write { sql in
            let leg = example.destination
            try TransactionRecord(id: "last", networkID: "base", hash: hash, state: "confirmed", blockHeight: 102, timestamp: 102, feeAtomic: "30", updatedAt: 102).insert(sql)
            try ActivityRecord(id: "last-pay", walletID: "w", accountID: leg.account, networkID: "base", transactionID: "last", assetID: leg.asset,
                direction: "outgoing", amountAtomic: leg.ledgerAmount, counterparty: "router", timestamp: 102).insert(sql)
            try ActivityRecord(id: "last-credit", walletID: "w", accountID: leg.account, networkID: "base", transactionID: "last", assetID: finalToken.id,
                direction: "incoming", amountAtomic: "9900000", counterparty: "router", timestamp: 102).insert(sql)
            try SendRecord(id: second, walletID: "w", accountID: leg.account, networkID: "base", assetID: leg.asset,
                idempotencyKey: second, recipient: "router", amountAtomic: leg.ledgerAmount, state: "confirmed", signedPayload: Data([1]),
                transactionID: "last", createdAt: 101, updatedAt: 102).insert(sql)
        }
        let order = try await db.nativeSwapOrders(walletID: "w", id: second).first
        let indexed = try await db.indexedSwapPayout(for: XCTUnwrap(order))
        XCTAssertEqual(indexed?.amount, "9900000", "Settlement must still see raw same-chain execution under the route projection")
        try await db.settleNativeSwap(id: second, outcome: "complete", payout: .init(.init(asset: finalToken,
            recipient: example.destination.owner, hash: hash, amount: "9900000")))
        let completed = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(completed.count, 1)
        XCTAssertEqual(completed.first?.id, intermediate.first?.id)
        XCTAssertEqual(completed.first?.entry.state, "confirmed")
        XCTAssertEqual(completed.first?.entry.amountAtomic, example.source.amount)
        XCTAssertEqual(completed.first?.receivedAtomic, "9900000")
        XCTAssertEqual(completed.first?.outputHolding?.symbol, "USDC")
        let details = try await db.transactionDetails(accountID: example.source.account, transactionID: example.source.tx)
        XCTAssertEqual(Set(details?.relatedTransactions.map(\.entry.transactionID) ?? []), ["approve", example.destination.tx, "last"])
    }
}
