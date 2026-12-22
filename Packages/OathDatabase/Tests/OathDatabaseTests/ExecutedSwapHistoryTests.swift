import Foundation
import GRDB
import OathAnkr
import XCTest
@testable import OathDatabase

@MainActor final class ExecutedSwapHistoryTests: XCTestCase {
    private struct Chain: Sendable {
        let network, family: String
        let chainID: UInt64
        var account: String { "account-" + network }
        var address: String { "owner-" + network }
        var tx: String { "tx-" + network }
        var hash: String {
            let suffix = String(chainID, radix: 16)
            let digits = String(repeating: "0", count: 64 - suffix.count) + suffix
            return family == "evm" ? "0x" + digits : digits
        }
        var order: String { "swap:" + String(hash.suffix(64)) }
        var input: String { network + "-native" }
        var output: String { network + "-token" }
        var outputReference: String {
            family == "evm" ? "0x55d398326f99059ff775485246999027b3197955" : "FixtureToken"
        }
    }
    private let bnb = Chain(network: "bnb", family: "evm", chainID: 56)

    private func shippingChains() throws -> [Chain] {
        struct Catalog: Decodable {
            struct Network: Decodable { let chainType: String; let id: UInt64 }
            let chains: [Network]
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../OathApp/Resources/LiFiSwapDefaults.json")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url)).chains.map { chain in
            if chain.chainType == "EVM" {
                let evm = try XCTUnwrap(EVMSendNetwork.allCases.first { $0.chainID == chain.id })
                return Chain(network: evm.rawValue, family: "evm", chainID: chain.id)
            }
            let networks = ["SVM": "solana", "STL": "stellar", "MVM": "sui", "TVM": "tron", "UTXO": "bitcoin"]
            let network = try XCTUnwrap(networks[chain.chainType], "Cover the new signing journal for \(chain.chainType)")
            return Chain(network: network, family: network, chainID: chain.id)
        }
    }

    private func makeWallet(_ chains: [Chain], at url: URL) async throws -> OathDatabase {
        let db = try await OathDatabase.open(at: url)
        try await db.seed(networks: chains.enumerated().map { index, c in
            .init(id: c.network, name: c.network, family: c.family, symbol: "COIN", decimals: 18,
                  derivationPath: "", logo: "", sortOrder: index)
        }, assets: chains.flatMap { c in [
            .init(id: c.input, networkID: c.network, reference: "native", name: "Native", symbol: "COIN", decimals: 18),
            .init(id: c.output, networkID: c.network, reference: c.outputReference, name: "Tether", symbol: "USDT", decimals: 18)
        ] })
        try await db.importWalletIfNeeded(.init(id: "w", name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1),
            accounts: chains.map { .init(id: $0.account, walletID: "w", networkID: $0.network, address: $0.address, derivationPath: "") })
        return db
    }

    private func execute(_ c: Chain, db: OathDatabase, legacy: Bool = false, crossChain: Bool = false, routeID: String? = nil, routeLeg: Int? = nil,
                         receipt: NativeSwapReceiptDetails? = nil, destination: Chain? = nil) async throws {
        try await db.trackNativeSwap(id: c.order, walletID: "w", accountID: c.account, network: c.network,
            source: c.chainID, destination: destination?.chainID ?? (crossChain ? 1 : c.chainID), tool: "fixture", stage: "swap", pay: "COIN", receive: "USDT",
            payReference: legacy ? nil : "native", receiveReference: legacy ? nil : c.outputReference,
            recipientAccountID: legacy ? nil : (destination?.account ?? c.account), routeID: routeID, routeLeg: routeLeg, routeFee: routeID == nil ? nil : "17", receiptDetails: receipt)
        try await db.pool.write { sql in
            try TransactionRecord(id: c.tx, networkID: c.network, hash: c.hash, state: "confirmed", blockHeight: 100,
                timestamp: 100, feeAtomic: "4000", updatedAt: 100).insert(sql)
            func movement(_ suffix: String, _ asset: String, _ direction: String, _ amount: String) throws {
                let id = c.network + suffix
                try ActivityRecord(id: id, walletID: "w", accountID: c.account, networkID: c.network, transactionID: c.tx,
                    assetID: asset, direction: direction, amountAtomic: amount, counterparty: "router", timestamp: 100).insert(sql)
                if c.network == "solana" {
                    try sql.execute(sql: "INSERT INTO solanaActivity(activityID,owner) VALUES(?,?)", arguments: [id,c.address])
                }
            }
            try movement("-pay", c.input, "outgoing", "9105753614445282")
            try movement("-refund", c.input, "incoming", "1")
            if c.network != "bitcoin", !crossChain {
                try movement("-receive1", c.output, "incoming", "4990252815796224890")
                try movement("-receive2", c.output, "incoming", "7")
            }
            switch c.family {
            case "evm":
                try SendRecord(id: c.order, walletID: "w", accountID: c.account, networkID: c.network, assetID: c.input,
                    idempotencyKey: c.order, recipient: "router", amountAtomic: "9105753614445282", state: "confirmed",
                    signedPayload: Data([1]), transactionID: c.tx, createdAt: 90, updatedAt: 100).insert(sql)
                // The optimistic send and the indexed native transfer represent the same money.
                try ActivityRecord(id: c.account + ":" + c.hash + ":native", walletID: "w", accountID: c.account,
                    networkID: c.network, transactionID: c.tx, assetID: c.input, direction: "outgoing",
                    amountAtomic: "9105753614445282", counterparty: "router", timestamp: 90).insert(sql)
            case "solana":
                try sql.execute(sql: """
                    INSERT INTO walletConnectSolanaSubmissions(id,walletID,accountID,chain,owner,fingerprint,signature,unsigned,signed,minimumSlot,createdAt,state)
                    VALUES(?,'w',?,?,?,'fixture',?,X'01',X'01',0,90,'submitted')
                    """, arguments: [c.order,c.account,c.network,c.address,c.hash])
            case "sui", "stellar":
                let table = c.family == "sui" ? "walletConnectSuiSubmissions" : "walletConnectStellarSubmissions"
                try sql.execute(sql: """
                    INSERT INTO \(table)(id,walletID,accountID,chain,owner,fingerprint,hash,planData,signedData,createdAt,state)
                    VALUES(?,'w',?,?,?,'fixture',?,X'01',X'01',90,'submitted')
                    """, arguments: [c.order,c.account,c.network,c.address,c.hash])
            case "tron":
                try sql.execute(sql: "INSERT INTO nativeSwapTronSubmissions(id,hash,signed,state) VALUES(?,?,X'01','submitted')",
                                arguments: [c.order,c.hash])
            case "bitcoin":
                try sql.execute(sql: """
                    INSERT INTO walletConnectBitcoinSubmissions(id,walletID,accountID,chain,fingerprint,hash,planData,signedData,createdAt,state)
                    VALUES(?,'w',?,?,'fixture',?,X'01',X'01',90,'submitted')
                    """, arguments: [c.order,c.account,c.network,c.hash])
            default: XCTFail("Missing signing journal for \(c.family)")
            }
        }
    }

    func testEveryShippingSwapChainUsesConfirmedMovementsFromItsSigningJournal() async throws {
        let chains = try shippingChains()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet(chains, at: folder.appendingPathComponent("ledger"))
        for c in chains { try await execute(c, db: db, crossChain: c.network == "bitcoin") }
        let rows = try await db.chainHistory(walletID: "w", currency: "USD", limit: 100)
        for c in chains {
            let indexed = rows.filter { $0.entry.networkID == c.network }
            let orders = try await db.nativeSwapOrders(walletID: "w", id: c.order)
            let order = try XCTUnwrap(orders.first)
            let payout = try await db.indexedSwapPayout(for: order)
            if c.network == "bitcoin" {
                // The wallet supports native BTC only. Change on a bridge's source transaction is not a token swap.
                XCTAssertFalse(indexed.isEmpty)
                XCTAssertFalse(indexed.contains { $0.entry.direction == "swap" })
                XCTAssertNil(payout, "A confirmed bridge source cannot establish delivery")
                continue
            }
            XCTAssertEqual(indexed.count, 1, c.network)
            let swap = try XCTUnwrap(indexed.first, c.network)
            XCTAssertEqual(swap.entry.direction, "swap", c.network)
            XCTAssertEqual(swap.entry.amountAtomic, "9105753614445281", c.network)
            XCTAssertEqual(swap.receivedAtomic, "4990252815796224897", c.network)
            XCTAssertEqual(swap.entry.hash, c.hash)
            XCTAssertEqual(swap.outputHolding?.assetID, c.output)
            XCTAssertEqual(payout?.amount, swap.receivedAtomic, c.network)
            XCTAssertEqual(payout?.network, c.network)
            let linked = try await db.nativeSwapOrder(for: swap.entry, walletID: "w")
            XCTAssertEqual(linked?.id, order.id)
        }
    }

    func testEveryShippingNetworkAsSourceAndDestinationUsesTheSameVerifiedProjection() async throws {
        let chains = try shippingChains()
        XCTAssertGreaterThanOrEqual(chains.count, 30)
        for (index, source) in chains.enumerated() {
            let destination = chains[(index + 1) % chains.count]
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let db = try await makeWallet([source, destination], at: folder.appendingPathComponent("ledger"))
            try await execute(source, db: db, crossChain: true, destination: destination)
            try await db.pool.write { sql in
                try TransactionRecord(id: destination.tx, networkID: destination.network, hash: destination.hash, state: "confirmed",
                    blockHeight: 102, timestamp: 102, updatedAt: 102).insert(sql)
                try ActivityRecord(id: "payout", walletID: "w", accountID: destination.account, networkID: destination.network,
                    transactionID: destination.tx, assetID: destination.input, direction: "incoming", amountAtomic: "1234",
                    counterparty: "bridge", timestamp: 102).insert(sql)
                if destination.network == "solana" {
                    try sql.execute(sql: "INSERT INTO solanaActivity(activityID,owner) VALUES('payout',?)", arguments: [destination.address])
                }
            }
            let payout = NativeSwapPayout(.init(asset: .init(id: destination.input, networkID: destination.network, reference: "native",
                name: "Coin", symbol: "COIN", decimals: 18), recipient: destination.address, hash: destination.hash, amount: "1234"))
            try await db.settleNativeSwap(id: source.order, outcome: "complete", payout: payout)
            for chain in [source, destination] {
                let rows = try await db.chainHistory(walletID: "w", networkID: chain.network, accountID: chain.account,
                    assetID: chain.input, currency: "USD", prepareReceipts: true)
                let receipt = try XCTUnwrap(rows.first?.receipt?.details)
                XCTAssertEqual(receipt.swap?.outputTransactionHash, destination.hash)
                XCTAssertEqual(receipt.swap?.receivedAtomic, "1234")
                let payoutMember = try XCTUnwrap(receipt.relatedTransactions.first { $0.entry.hash == destination.hash })
                XCTAssertEqual(payoutMember.receipt?.details.transaction.hash, destination.hash)
                XCTAssertNil(payoutMember.receipt?.details.swap)
                XCTAssertEqual(rows.count, 1, source.network + " -> " + destination.network)
                XCTAssertEqual(rows.first?.entry.direction, "bridge")
                XCTAssertEqual(rows.first?.entry.state, "confirmed")
                XCTAssertEqual(rows.first?.entry.amountAtomic, "9105753614445281")
                XCTAssertEqual(rows.first?.receivedAtomic, "1234")
                XCTAssertEqual(rows.first?.outputHolding?.networkID, destination.network)
                XCTAssertEqual(rows.first?.outputTransactionHash, destination.hash)
            }
        }
    }

    func testRecoveryPagesOldSignedReceiptsAndResumesAfterReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger"), c = bnb
        let db = try await makeWallet([c], at: url)
        try await execute(c, db: db)
        func recoveryID(_ index: Int) -> String { "swap:" + String(format: "%064x", 1000 + index) }
        for index in 0..<70 {
            let id = recoveryID(index)
            try await db.trackNativeSwap(id: id, walletID: "w", accountID: c.account, network: c.network,
                source: 56, destination: 1, tool: "near", stage: "swap", pay: "COIN", receive: "USDT")
            try await db.pool.write { sql in
                try SendRecord(id: id, walletID: "w", accountID: c.account, networkID: c.network, assetID: c.input,
                    idempotencyKey: id, recipient: "router", amountAtomic: "1", state: "confirmed", signedPayload: Data([1]),
                    transactionID: c.tx, createdAt: 90, updatedAt: 100).insert(sql)
                if index == 0 { try sql.execute(sql: "UPDATE nativeSwapOrders SET outcome='complete' WHERE id=?", arguments: [id]) }
            }
        }
        let reopened = try await OathDatabase.open(at: url)
        var found: [NativeSwapOrder] = [], after: String?
        while true {
            let page = try await reopened.pendingNativeSwapOrders(walletID: "w", afterID: after)
            guard !page.isEmpty else { break }
            XCTAssertLessThanOrEqual(page.count, 32)
            found += page; after = page.last?.id
        }
        XCTAssertEqual(found.count, 71)
        XCTAssertEqual(Set(found.map(\.id)).count, 71)
        XCTAssertTrue(found.allSatisfy { $0.verifiedOutcome == "pending" })
        try await reopened.settleNativeSwap(id: recoveryID(1), outcome: "failed")
        let first = try await reopened.pendingNativeSwapOrders(walletID: "w")
        XCTAssertFalse(first.contains { $0.id == recoveryID(1) })
        let otherWallet = try await reopened.pendingNativeSwapOrders(walletID: "other")
        XCTAssertTrue(otherWallet.isEmpty)
    }

    func testIndexedPayoutNetsSplitCreditsInsteadOfRequiringOneMatchingRow() async throws {
        let c = bnb, folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet([c], at: folder.appendingPathComponent("ledger"))
        try await execute(c, db: db)
        let asset = AssetRecord(id: c.output, networkID: c.network, reference: c.outputReference, name: "Tether", symbol: "USDT", decimals: 18)
        let payout = BridgePayout(asset: asset, recipient: c.address, hash: c.hash, amount: "4990252815796224897")
        let confirmed = try await db.hasIndexedBridgePayout(payout, sourceAccountID: c.account)
        XCTAssertTrue(confirmed)
        let wrongAmount = BridgePayout(asset: asset, recipient: c.address, hash: c.hash, amount: "4990252815796224890")
        let rejected = try await db.hasIndexedBridgePayout(wrongAmount, sourceAccountID: c.account)
        XCTAssertFalse(rejected)
    }

    func testApprovedRouteSurvivesRelaunchAndCannotReplayACommittedStage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger"), route = UUID(), c = bnb
        let db = try await makeWallet([c], at: url)
        let terms = Data("reviewed route".utf8), seal = Data(repeating: 9, count: 32)
        let details = NativeSwapReceiptDetails(amount: "9105753614445282", decimals: 18,
                                               fiat: Decimal(string: "4.82"), currency: "EUR", estimatedSeconds: 71)
        try await db.saveNativeSwapRoute(id: route, walletID: "w", terms: terms, seal: seal, receiptDetails: details)
        try await db.saveNativeSwapRoute(id: route, walletID: "w", terms: terms, seal: seal)
        do {
            try await db.saveNativeSwapRoute(id: route, walletID: "w", terms: Data("replacement".utf8), seal: seal)
            XCTFail("Immutable consent was replaced")
        } catch StoreError.invalidValue { }
        try await execute(c, db: db, legacy: false, routeID: route.uuidString, routeLeg: 0)
        let restored = try await OathDatabase.open(at: url)
        let results = try await restored.nativeRouteOrders(walletID: "w", routeID: route.uuidString)
        let activeRecovery = try await restored.pendingNativeSwapOrders(walletID: "w")
        XCTAssertTrue(activeRecovery.isEmpty, "The active route already owns its settlement reads")
        XCTAssertEqual(results.map(\.id), [c.order])
        XCTAssertEqual(results.first?.routeFee, "17")
        XCTAssertEqual(results.first?.routeLeg, 0)
        let saved = try await restored.nativeSwapRoute(id: route.uuidString, walletID: "w")
        XCTAssertEqual(saved?.terms, terms)
        XCTAssertEqual(saved?.seal, seal)
        var receipt = restored.observeNativeRouteReceipt(walletID: "w", routeID: route.uuidString).makeAsyncIterator()
        let opened = try await receipt.next()
        XCTAssertEqual(opened??.route.receiptDetails, details)
        XCTAssertEqual(opened??.actions, results)
        try await restored.setNativeSwapRouteWaiting(id: route.uuidString, walletID: "w", reason: "gas")
        let waiting = try await receipt.next()
        XCTAssertEqual(waiting??.route.state, "active")
        XCTAssertEqual(waiting??.route.reason, "gas")
        try await restored.setNativeSwapRouteWaiting(id: route.uuidString, walletID: "w", reason: nil)
        let funded = try await receipt.next()
        XCTAssertNil(funded??.route.reason)
        let hidden = try await restored.nativeRouteOrders(walletID: "other", routeID: route.uuidString)
        XCTAssertTrue(hidden.isEmpty)
        do {
            try await restored.trackNativeSwap(id: "swap:" + String(repeating: "9", count: 64), walletID: "w", accountID: c.account,
                network: c.network, source: 56, destination: 56, tool: "provider", stage: "swap", pay: "BNB", receive: "USDT",
                routeID: route.uuidString, routeLeg: 0, routeFee: "17")
            XCTFail("The database admitted a second action for a committed route stage")
        } catch is DatabaseError { }
        try await restored.setNativeSwapRouteState(id: route.uuidString, walletID: "w", state: "paused", reason: "terms")
        try await restored.setNativeSwapRouteState(id: route.uuidString, walletID: "w", state: "completed")
        let paused = try await restored.nativeSwapRoute(id: route.uuidString, walletID: "w")
        XCTAssertEqual(paused?.state, "paused")
        let pausedRecovery = try await restored.pendingNativeSwapOrders(walletID: "w")
        XCTAssertEqual(pausedRecovery.map(\.id), [c.order], "Pausing signatures must not abandon a transaction already sent")
        try await restored.setNativeSwapRouteWaiting(id: route.uuidString, walletID: "w", reason: "gas")
        let stillPaused = try await restored.nativeSwapRoute(id: route.uuidString, walletID: "w")
        XCTAssertEqual(stillPaused?.reason, "terms")
        var active = restored.observeActiveSwapRoutes(walletID: "w").makeAsyncIterator()
        let ids = try await active.next()
        XCTAssertEqual(ids, [])
    }

    func testSignedEVMSwapRequiresAcknowledgementBeforeShowingSubmitted() async throws {
        let c = bnb
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger")
        let db = try await makeWallet([c], at: url)
        let details = NativeSwapReceiptDetails(amount: "9105753614445282", decimals: 18,
                                               fiat: Decimal(string: "18.07"), currency: "ILS", estimatedSeconds: 33)
        try await execute(c, db: db, legacy: false, receipt: details)
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE transactions SET state='pending' WHERE id=?", arguments: [c.tx])
            try sql.execute(sql: "UPDATE sends SET state='broadcast' WHERE id=?", arguments: [c.order])
            try sql.execute(sql: "INSERT INTO evmSendPlans(sendID,plan) VALUES (?,X'00')", arguments: [c.order])
        }
        let restored = try await OathDatabase.open(at: url)
        var updates = restored.observeNativeSwapOrder(walletID: "w", id: c.order).makeAsyncIterator()
        let first = try await updates.next()
        XCTAssertEqual(first??.chainState, "signed")
        XCTAssertEqual(first??.receiptDetails, details)
        try await restored.pool.write { sql in
            try sql.execute(sql: "UPDATE evmSendPlans SET submittedAt=123 WHERE sendID=?", arguments: [c.order])
        }
        let accepted = try await updates.next()
        XCTAssertEqual(accepted??.chainState, "submitted")
        try await restored.pool.write { sql in
            try sql.execute(sql: "UPDATE transactions SET state='confirmed' WHERE id=?", arguments: [c.tx])
        }
        let confirmed = try await updates.next()
        XCTAssertEqual(confirmed??.chainState, "confirmed")
        XCTAssertEqual(confirmed??.hash, first??.hash)
        XCTAssertEqual(confirmed??.verifiedOutcome, "pending")
    }

    func testReceiptLookupUsesTheSameOrderAsHistoryAcrossAllSigningJournals() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chains = try shippingChains()
        let db = try await makeWallet(chains, at: folder.appendingPathComponent("ledger"))
        for chain in chains { try await execute(chain, db: db, crossChain: chain.network == "bitcoin") }
        let orders = try await db.nativeSwapOrders(walletID: "w")
        for order in orders {
            let selected = try await db.nativeSwapOrders(walletID: "w", id: order.id)
            XCTAssertEqual(selected, [order])
            var destination = db.observeNativeSwapTransaction(walletID: "w", id: order.id, currency: "USD").makeAsyncIterator()
            let loaded = try await destination.next()
            let item = try XCTUnwrap(loaded ?? nil, order.network)
            XCTAssertEqual(item.entry.transactionID, order.transactionID, order.network)
            XCTAssertEqual(item.entry.hash, order.hash, order.network)
            XCTAssertEqual(item.entry.accountID, order.accountID, order.network)
            let details = try await db.transactionDetails(accountID: item.entry.accountID,
                transactionID: item.entry.transactionID, currency: "USD", assetID: item.entry.assetID)
            XCTAssertEqual(item.receipt?.details, details, order.network)
            XCTAssertEqual(details?.transaction.hash, order.hash, order.network)
            XCTAssertEqual(details?.state, "confirmed", order.network)
            if order.source == order.destination {
                XCTAssertEqual(item.entry.direction, "swap", order.network)
                XCTAssertEqual(item.receivedAtomic, "4990252815796224897", order.network)
                XCTAssertEqual(details?.swap?.entry, item.entry, order.network)
            }
        }
        let foreign = try await db.nativeSwapOrders(walletID: "another-wallet", id: bnb.order)
        XCTAssertTrue(foreign.isEmpty)
        var foreignDestination = db.observeNativeSwapTransaction(walletID: "another-wallet", id: bnb.order, currency: "USD").makeAsyncIterator()
        let foreignItem = try await foreignDestination.next()
        XCTAssertNil(foreignItem ?? nil, "A history link must not resolve another wallet's transaction")
        guard let path = ProcessInfo.processInfo.environment["OATH_SWAP_LOOKUP_BENCHMARK"] else { return }
        let clock = ContinuousClock()
        func elapsed(_ start: ContinuousClock.Instant) -> Double {
            let d = start.duration(to: clock.now).components
            return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
        }
        var samples: [[String: Double]] = []
        for i in 0..<20 {
            var row: [String: Double] = [:]
            for optimized in (i.isMultiple(of: 2) ? [false, true] : [true, false]) {
                let start = clock.now
                let result: [NativeSwapOrder]
                if optimized {
                    result = try await db.nativeSwapOrders(walletID: "w", id: bnb.order)
                } else {
                    // The production query from the frozen baseline, against the same populated database.
                    let id = bnb.order
                    result = try await db.pool.read { connection in
                        try NativeSwapOrder.fetchAll(connection, sql: """
                            SELECT * FROM signedNativeSwapOrders WHERE walletID=? AND (? IS NULL OR id=?)
                            ORDER BY createdAt DESC LIMIT 50
                            """, arguments: ["w", id, id])
                    }
                }
                row[optimized ? "lookupAfter" : "lookupBefore"] = elapsed(start)
                XCTAssertEqual(result.map(\.hash), [bnb.hash])
            }
            let start = clock.now
            let history = try await db.chainHistory(walletID: "w", currency: "USD", limit: 100)
            row["historyRead"] = elapsed(start)
            XCTAssertEqual(history.filter { $0.entry.hash == bnb.hash && $0.entry.direction == "swap" }.count, 1)
            samples.append(row)
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    func testReceiptSnapshotProgressAndObservedTimingAcrossEveryShippingJournal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger")
        let chains = try shippingChains()
        let db = try await makeWallet(chains, at: url)
        for chain in chains {
            let source = NativeSwapReceiptAsset(network: chain.network, reference: "native", symbol: "COIN", decimals: 18, unitPrice: 500)
            let destination = NativeSwapReceiptAsset(network: chain.network, reference: chain.outputReference, symbol: "USDT", decimals: 18, unitPrice: 1)
            let details = NativeSwapReceiptDetails(amount: "9105753614445282", decimals: 18, fiat: 5, currency: "EUR", estimatedSeconds: 45,
                sourceAsset: source, destinationAsset: destination, expectedReceive: "5000000000000000000",
                maximumFees: [.init(asset: source, amount: "5000")])
            try await execute(chain, db: db, receipt: details)
            try await db.markNativeSwapSigned(id: chain.order)
            try await db.setNativeSwapProgress(id: chain.order, progress: "refunding")
            let initialRows = try await db.nativeSwapOrders(walletID: "w", id: chain.order)
            let before = try XCTUnwrap(initialRows.first)
            XCTAssertEqual(before.progress, "refunding", chain.network)
            XCTAssertEqual(before.verifiedOutcome, "pending", chain.network)
            XCTAssertEqual(before.transactionID, chain.tx, chain.network)
            XCTAssertNil(before.settledAt)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(before.signedAt), before.createdAt)
            XCTAssertEqual(before.receiptDetails, details, chain.network)
            let asset = AssetRecord(id: chain.output, networkID: chain.network, reference: chain.outputReference,
                name: "Tether", symbol: "USDT", decimals: 18)
            let payout = NativeSwapPayout(BridgePayout(asset: asset, recipient: chain.address, hash: chain.hash, amount: "4990252815796224897"))
            try await db.settleNativeSwap(id: chain.order, outcome: "refunded", payout: payout)
            let settledRows = try await db.nativeSwapOrders(walletID: "w", id: chain.order)
            let after = try XCTUnwrap(settledRows.first)
            XCTAssertEqual(after.payout, payout, chain.network)
            XCTAssertEqual(after.verifiedOutcome, "refunded", chain.network)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(after.settledAt), after.createdAt)
            XCTAssertNil(after.progress)
            try await db.setNativeSwapProgress(id: chain.order, progress: "waiting")
            try await db.markNativeSwapSigned(id: chain.order)
            try await db.settleNativeSwap(id: chain.order, outcome: "complete", payout: payout)
            let finalRows = try await db.nativeSwapOrders(walletID: "w", id: chain.order)
            let stable = try XCTUnwrap(finalRows.first)
            XCTAssertEqual(stable, after, "Refresh must not change final evidence or timing on " + chain.network)
        }
        let restored = try await OathDatabase.open(at: url)
        let receipts = try await restored.nativeSwapOrders(walletID: "w")
        XCTAssertEqual(receipts.count, chains.count)
        XCTAssertTrue(receipts.allSatisfy { $0.settledAt != nil && $0.receiptDetails?.sourceAsset != nil && $0.payout != nil })
    }

    func testSignatureClockCannotStartBeforeTheJournalExists() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet([bnb], at: folder.appendingPathComponent("ledger"))
        let c = bnb
        try await db.trackNativeSwap(id: c.order, walletID: "w", accountID: c.account, network: c.network,
            source: c.chainID, destination: c.chainID, tool: "fixture", stage: "swap", pay: "COIN", receive: "USDT")
        try await db.markNativeSwapSigned(id: c.order)
        let before = try await db.pool.read { sql in
            try Double.fetchOne(sql, sql: "SELECT signedAt FROM nativeSwapOrders WHERE id=?", arguments: [c.order])
        }
        XCTAssertNil(before, "Authentication or unsigned review time must not count as network execution")
        var destination = db.observeNativeSwapTransaction(walletID: "w", id: c.order, currency: "USD").makeAsyncIterator()
        let unsigned = try await destination.next()
        XCTAssertNil(unsigned ?? nil, "An unsigned review is not a History transaction")
        try await execute(c, db: db)
        let signed = try await destination.next()
        XCTAssertEqual(signed??.entry.hash, c.hash)
        try await db.markNativeSwapSigned(id: c.order)
        let rows = try await db.nativeSwapOrders(walletID: "w", id: c.order)
        XCTAssertNotNil(rows.first?.signedAt)
    }

    func testHistoryDestinationWaitsForIndexedActivityAndTracksRealTransactionState() async throws {
        let c = Chain(network: "solana", family: "solana", chainID: 1_151_111_081_099_710)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet([c], at: folder.appendingPathComponent("ledger"))
        try await execute(c, db: db)
        // The signed journal exists before either indexed activity or a transaction row.
        try await db.pool.write { sql in
            try sql.execute(sql: "DELETE FROM transactions WHERE id=?", arguments: [c.tx])
        }
        var updates = db.observeNativeSwapTransaction(walletID: "w", id: c.order, currency: "USD").makeAsyncIterator()
        var receipts = db.observeNativeSwapHistoryReceipt(walletID: "w", id: c.order, currency: "USD").makeAsyncIterator()
        let firstReceipt = try await receipts.next()
        let journal = try XCTUnwrap(firstReceipt ?? nil)
        XCTAssertEqual(journal.order.hash, c.hash)
        XCTAssertNil(journal.indexed)
        let unindexed = try await updates.next()
        XCTAssertNil(unindexed ?? nil, "Do not substitute a receipt estimate for an indexed amount")
        try await db.pool.write { sql in
            try TransactionRecord(id: c.tx, networkID: c.network, hash: c.hash, state: "pending",
                timestamp: 100, updatedAt: 100).insert(sql)
            try ActivityRecord(id: "indexed-pay", walletID: "w", accountID: c.account, networkID: c.network,
                transactionID: c.tx, assetID: c.input, direction: "outgoing", amountAtomic: "123",
                counterparty: "router", timestamp: 100).insert(sql)
            try sql.execute(sql: "INSERT INTO solanaActivity(activityID,owner) VALUES('indexed-pay',?)", arguments: [c.address])
        }
        let indexed = try await updates.next()
        XCTAssertEqual(indexed??.entry.hash, c.hash)
        XCTAssertEqual(indexed??.entry.amountAtomic, "123")
        XCTAssertEqual(indexed??.entry.state, "pending")
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE transactions SET state='failed' WHERE id=?", arguments: [c.tx])
        }
        let failed = try await updates.next()
        XCTAssertEqual(failed??.entry.state, "failed")
        XCTAssertEqual(failed??.entry.hash, c.hash)
    }

    func testExistingWalletReopenAssetFiltersDetailsAndUnrelatedPayments() async throws {
        let c = bnb
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger")
        let db = try await makeWallet([c], at: url)
        try await execute(c, db: db, legacy: true)
        try await db.pool.write { sql in
            try TransactionRecord(id: "other", networkID: c.network, hash: "another-hash", state: "confirmed",
                                  timestamp: 100, updatedAt: 100).insert(sql)
            try ActivityRecord(id: "unrelated", walletID: "w", accountID: c.account, networkID: c.network, transactionID: "other",
                assetID: c.output, direction: "incoming", amountAtomic: "4990252815796224897", counterparty: "router", timestamp: 100).insert(sql)
        }
        try db.pool.close()
        let reopened = try await OathDatabase.open(at: url)
        let rows = try await reopened.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.entry.transactionID == "other" }?.entry.direction, "incoming")
        let swap = try XCTUnwrap(rows.first { $0.entry.transactionID == c.tx })
        var filter = HistoryFilter()
        filter.directions = [.swap]
        for asset in [c.input, c.output] {
            let page = try await reopened.chainHistory(walletID: "w", assetID: asset, currency: "USD", limit: 1, filter: filter)
            XCTAssertEqual(page.map(\.id), [swap.id])
        }
        let details = try await reopened.transactionDetails(accountID: c.account, transactionID: c.tx)
        XCTAssertEqual(details?.swap?.receivedAtomic, swap.receivedAtomic)
        XCTAssertEqual(details?.totalAmount?.components.map(\.amount.rawValue), ["9105753614449281"])
    }

    func testUpgradePreservesSignedTronJournalAndMovesForeignKeyToCurrentAccounts() throws {
        var config = Configuration()
        config.prepareDatabase { db in
            db.add(function: HistorySafety.metadataFunction)
            db.add(function: ReceiveQRImage.function)
            db.add(function: HistoryNetAmount.function)
            db.add(function: HistoryAtomicScale.function)
        }
        let queue = try DatabaseQueue(configuration: config)
        try Schema.migrator.migrate(queue, upTo: "v115_solana_bridge_history")
        try queue.write { db in
            try NetworkRecord(id: "tron", name: "Tron", family: "tron", symbol: "TRX", decimals: 6,
                              derivationPath: "", logo: "", sortOrder: 0).insert(db)
            try WalletRecord(id: "w", name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1).insert(db)
            try AccountRecord(id: "owner", walletID: "w", networkID: "tron", address: "fixture", derivationPath: "").insert(db)
            try db.execute(sql: """
                INSERT INTO nativeSwapOrders VALUES('order','w','owner','tron',728126428,728126428,'fixture','swap','TRX','USDT',1,'complete');
                INSERT INTO nativeSwapTronSubmissions VALUES('order','signed-hash',X'F1','submitted');
                """)
        }
        try Schema.migrator.migrate(queue)
        try queue.read { db in
            let old = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM signedNativeSwapOrders WHERE id='order'"))
            XCTAssertEqual(old["hash"] as String, "signed-hash")
            XCTAssertEqual(old["outcome"] as String, "complete")
            XCTAssertNil(old["receiveReference"] as String?)
            XCTAssertEqual(try Data.fetchOne(db, sql: "SELECT signed FROM nativeSwapTronSubmissions WHERE id='order'"), Data([0xf1]))
            let parents = try Set(String.fetchAll(db, sql: "SELECT \"table\" FROM pragma_foreign_key_list('nativeSwapOrders')"))
            XCTAssertEqual(parents, ["wallets","walletAccounts","nativeSwapRoutes"])
            XCTAssertNil(old["routeID"] as String?)
            try db.checkForeignKeys()
        }
    }

    func testSeparateReceivingAccountMustBelongToTheSameWalletAndOrder() async throws {
        let c = bnb
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet([c], at: folder.appendingPathComponent("ledger"))
        try await execute(c, db: db)
        try await db.pool.write { sql in
            try AccountRecord(id: "recipient", walletID: "w", networkID: c.network, address: "second-owner", derivationPath: "").insert(sql)
            try sql.execute(sql: "UPDATE activity SET accountID='recipient' WHERE assetID=?", arguments: [c.output])
        }
        let unknownRecipient = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertFalse(unknownRecipient.contains { $0.entry.direction == "swap" })
        try await db.pool.write { try $0.execute(sql: "UPDATE nativeSwapOrders SET recipientAccountID='recipient'") }
        for account in [c.account,"recipient"] {
            let rows = try await db.chainHistory(walletID: "w", accountID: account, currency: "USD")
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.entry.direction, "swap")
            XCTAssertEqual(rows.first?.outputHolding?.accountID, "recipient")
        }
        try await db.importWalletIfNeeded(.init(id: "foreign", name: "Other wallet", kind: "hd", vaultReference: "other", createdAt: 1),
            accounts: [.init(id: "foreign-owner", walletID: "foreign", networkID: c.network, address: "second-owner", derivationPath: "")])
        try await db.pool.write { sql in
            try sql.execute(sql: "UPDATE nativeSwapOrders SET recipientAccountID='foreign-owner'")
            try sql.execute(sql: "UPDATE activity SET walletID='foreign',accountID='foreign-owner' WHERE assetID=?", arguments: [c.output])
        }
        for wallet in ["w","foreign"] {
            let rows = try await db.chainHistory(walletID: wallet, currency: "USD")
            XCTAssertFalse(rows.isEmpty)
            XCTAssertFalse(rows.contains { $0.entry.direction == "swap" })
        }
    }

    func testIncompleteFailedApprovalAmbiguousAndDifferentHashKeepRawHistory() async throws {
        let c = bnb
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await makeWallet([c], at: folder.appendingPathComponent("ledger"))
        try await execute(c, db: db, legacy: true)
        func assertDirection(_ expected: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
            let rows = try await db.chainHistory(walletID: "w", currency: "USD")
            XCTAssertFalse(rows.isEmpty, file: file, line: line)
            XCTAssertEqual(rows.contains { $0.entry.direction == "swap" }, expected, file: file, line: line)
        }
        for state in ["pending", "failed", "reorged", "replaced", "confirmed"] {
            try await db.pool.write { try $0.execute(sql: "UPDATE transactions SET state=?", arguments: [state]) }
            // A signed swap keeps its identity while pending/failed, but no
            // unconfirmed credit may be presented as its completed payout.
            try await assertDirection(true)
            let current = try await db.chainHistory(walletID: "w", currency: "USD").first { $0.entry.direction == "swap" }
            XCTAssertEqual(current?.entry.state, state)
            if state != "confirmed" { XCTAssertNil(current?.receivedAtomic) }
        }
        for stage in ["approve", "resetAllowance", "swap"] {
            try await db.pool.write { try $0.execute(sql: "UPDATE nativeSwapOrders SET stage=?", arguments: [stage]) }
            try await assertDirection(stage == "swap")
        }
        try await db.seed(networks: [], assets: [.init(id: "another-token", networkID: c.network, reference: "other-contract",
            name: "Another asset", symbol: "USDT", decimals: 18)])
        try await db.pool.write { sql in
            try ActivityRecord(id: "extra", walletID: "w", accountID: c.account, networkID: c.network, transactionID: c.tx,
                assetID: "another-token", direction: "incoming", amountAtomic: "5", counterparty: "other", timestamp: 100).insert(sql)
        }
        try await assertDirection(false)
        try await db.pool.write { try $0.execute(sql: "UPDATE nativeSwapOrders SET receiveReference=?", arguments: [c.outputReference]) }
        let scoped = try await db.chainHistory(walletID: "w", currency: "USD")
        XCTAssertEqual(Set(scoped.map(\.entry.direction)), ["swap", "incoming"])
        XCTAssertEqual(scoped.first { $0.entry.direction == "incoming" }?.entry.id, "extra")
        let extraDetails = try await db.transactionDetails(accountID: c.account, transactionID: c.tx, assetID: "another-token")
        XCTAssertNotNil(extraDetails)
        XCTAssertNil(extraDetails?.swap)
        try await db.pool.write { try $0.execute(sql: "DELETE FROM activity WHERE assetID=?", arguments: [c.output]) }
        try await assertDirection(false)
        try await db.pool.write { try $0.execute(sql: "UPDATE sends SET transactionID=NULL") }
        try await assertDirection(false)
    }
}
