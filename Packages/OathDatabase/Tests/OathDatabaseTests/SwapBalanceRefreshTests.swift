import Foundation
import GRDB
import OathAnkr
import OathBitcoin
import XCTest
@testable import OathDatabase

@MainActor final class SwapBalanceRefreshTests: XCTestCase {
    private let owner = "0x" + String(repeating: "1", count: 40)
    private let token = "0x" + String(repeating: "2", count: 40)
    private let sourceHash = "0x" + String(repeating: "a", count: 64)
    private let payoutHash = "0x" + String(repeating: "b", count: 64)
    private let orderID = "swap:" + String(repeating: "a", count: 64)

    private func fixture(destination: String = "base", source: String = "bnb", state: String = "confirmed",
                         stage: String = "swap", wallet: String = "w", url: URL? = nil) async throws -> (OathDatabase, URL) {
        let url = url ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("wallet.sqlite")
        let db = try await OathDatabase.open(at: url)
        let networks = Array(Set([source,destination]))
        try await db.seed(networks: networks.enumerated().map { i, network in
            .init(id: network, name: network, family: SwapBalanceAdapter.forNetwork(network) == .evm ? "evm" : network,
                symbol: "GAS", decimals: 18, derivationPath: "", logo: "", sortOrder: i)
        }, assets: networks.flatMap { network in
            [AssetRecord(id: network + ":native", networkID: network, reference: "native", name: "Native", symbol: "GAS", decimals: 18),
             AssetRecord(id: network + ":" + token, networkID: network, reference: token, name: "Token", symbol: "TOK", decimals: 6)]
        })
        try await db.importWalletIfNeeded(.init(id: wallet, name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1),
            accounts: networks.map { .init(id: wallet + $0, walletID: wallet, networkID: $0, address: owner, derivationPath: "") })
        try await db.trackNativeSwap(id: orderID, walletID: wallet, accountID: wallet + source, network: source,
            source: 56, destination: 8453, tool: "fixture", stage: stage, pay: "TOK", receive: "GAS",
            payReference: token, receiveReference: "native", recipientAccountID: wallet + destination)
        let orderID = orderID, sourceHash = sourceHash, token = token
        try await db.pool.write { sql in
            try TransactionRecord(id: source + ":" + sourceHash, networkID: source, hash: sourceHash, state: state,
                blockHeight: state == "confirmed" || state == "failed" ? 100 : nil, timestamp: 100, updatedAt: 100).insert(sql)
            try SendRecord(id: orderID, walletID: wallet, accountID: wallet + source, networkID: source,
                assetID: source + ":native", idempotencyKey: orderID, recipient: "router", amountAtomic: "0",
                state: state == "pending" ? "broadcast" : state, signedPayload: Data([1]),
                transactionID: source + ":" + sourceHash, createdAt: 90, updatedAt: 100).insert(sql)
            for reference in ["native", token] {
                try BalanceRecord(accountID: wallet + source, assetID: source + ":" + reference, networkID: source,
                    amountAtomic: "999", observedAt: 50, blockHeight: 50, source: "rpc").insert(sql)
            }
        }
        return (db,url)
    }

    private func settle(_ db: OathDatabase, destination: String = "base", reference: String = "native",
                        outcome: String = "complete", amount: String = "200", decimals: Int = 18) async throws {
        let payout = NativeSwapPayout(.init(asset: .init(id: destination + ":" + reference, networkID: destination,
            reference: reference, name: "Payout", symbol: "OUT", decimals: decimals),
            recipient: owner, hash: payoutHash, amount: amount))
        try await db.settleNativeSwap(id: orderID, outcome: outcome, payout: payout)
    }

    private func job(_ db: OathDatabase, network: String, side: String) async throws -> SwapBalanceRefresh {
        let jobs = try await db.pendingSwapBalanceRefreshes(.init(walletID: "w", networkID: network))
        return try XCTUnwrap(jobs.first { $0.side == side })
    }

    func testCompletionQueuesBothRealAssetsAndRecoversPreviouslyCompletedReceiptOnReopen() async throws {
        let (db,url) = try await fixture()
        let source = try await job(db, network: "bnb", side: "source")
        XCTAssertEqual(source.reference, token, "The router transaction's value is native zero; the sold token is not")
        try await settle(db)
        let reopened = try await OathDatabase.open(at: url)
        let targets = try await reopened.pendingSwapBalanceRefreshTargets()
        XCTAssertEqual(Set(targets.map(\.networkID)), ["bnb","base"])
        let received = try await job(reopened, network: "base", side: "payout")
        XCTAssertEqual(received.hash, payoutHash)
        XCTAssertEqual(received.accountID, "wbase")
        try await reopened.completeSwapBalanceRefreshes([source])
        let currentSource = try await reopened.pendingSwapBalanceRefreshes(.init(walletID: "w", networkID: "bnb"))
        XCTAssertEqual(currentSource.count, 1, "Pre-settlement reads cannot acknowledge a later receipt revision")
        try await reopened.completeSwapBalanceRefreshes(currentSource + [received])
        let remaining = try await reopened.pendingSwapBalanceRefreshTargets()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testEveryEVMNetworkCommitsSoldTokenZeroFeeAndPayoutWithoutRegressingNewerBalances() async throws {
        for network in EVMSendNetwork.allCases where !network.isTestnet {
            let (db,_) = try await fixture(destination: network.rawValue, source: network.rawValue)
            try await settle(db, destination: network.rawValue)
            let sent = try await job(db, network: network.rawValue, side: "source")
            _ = try await db.prepareSwapBalanceRefresh(sent)
            try await db.commitEVMSwapBalance(sent, native: "800", asset: "0", height: 101)
            let empty = try await db.swapHoldings(walletID: "w", currency: "USD")
            XCTAssertEqual(empty.first { $0.reference == token }?.amountAtomic, "0", network.rawValue)
            // A later block includes an unrelated transfer. An older retry cannot overwrite it.
            try await db.commitEVMSwapBalance(sent, native: "850", asset: "50", height: 102)
            try await db.commitEVMSwapBalance(sent, native: "700", asset: "0", height: 101)
            let holdings = try await db.swapHoldings(walletID: "w", currency: "USD")
            XCTAssertEqual(holdings.first { $0.reference == token }?.amountAtomic, "50", network.rawValue)
            XCTAssertEqual(holdings.first { $0.reference == "native" }?.amountAtomic, "850", network.rawValue)
            let received = try await job(db, network: network.rawValue, side: "payout")
            try await db.commitEVMSwapBalance(received, native: "1000", asset: "1000", height: 103)
            let updated = try await db.swapHoldings(walletID: "w", currency: "USD")
            XCTAssertEqual(updated.first { $0.reference == "native" }?.amountAtomic, "1000", network.rawValue)
            XCTAssertEqual(updated.first { $0.reference == token }?.amountAtomic, "50", network.rawValue)
        }
    }

    func testArcPayoutUsesLedgerPrecisionAndDiscoversNewReceivedTokenWithoutMarkingItVerified() async throws {
        let (db,_) = try await fixture(destination: "arc")
        try await settle(db, destination: "arc", amount: "9961056", decimals: 6)
        let arc = try await job(db, network: "arc", side: "payout")
        try await db.commitEVMSwapBalance(arc, native: "9961056000000000000", asset: "9961056000000000000", height: 101)
        let holdings = try await db.swapHoldings(walletID: "w", currency: "USD")
        let value = try XCTUnwrap(holdings.first { $0.networkID == "arc" && $0.reference == "native" })
        XCTAssertEqual(value.decimals, 18); XCTAssertEqual(value.amountAtomic, "9961056000000000000")
        let (other,_) = try await fixture(destination: "celo")
        let unknown = "0x" + String(repeating: "3", count: 40)
        try await settle(other, destination: "celo", reference: unknown, outcome: "partial", decimals: 6)
        let payout = try await job(other, network: "celo", side: "payout")
        _ = try await other.prepareSwapBalanceRefresh(payout)
        try await other.commitEVMSwapBalance(payout, native: "100", asset: "200", height: 101)
        let observed = try await other.swapHoldings(walletID: "w", currency: "USD")
        XCTAssertEqual(observed.first { $0.reference == unknown }?.amountAtomic, "200")
        let verified = try await other.pool.read { try Int.fetchOne($0, sql: "SELECT verified FROM indexedEVMHoldings WHERE assetID=?", arguments: ["celo:" + unknown]) }
        XCTAssertEqual(verified, 0)
    }

    func testFailedAndApprovalTransactionsRefreshFeesWithoutInventingDestinationPayout() async throws {
        for (stage,state) in [("approve","confirmed"),("swap","failed")] {
            let (db,_) = try await fixture(state: state, stage: stage)
            let targets = try await db.pendingSwapBalanceRefreshTargets()
            XCTAssertEqual(targets.map(\.networkID), ["bnb"])
            let source = try await job(db, network: "bnb", side: "source")
            XCTAssertEqual(source.reference, stage == "approve" ? "native" : token)
        }
        let (unsigned,_) = try await fixture(state: "pending")
        let pending = try await unsigned.pendingSwapBalanceRefreshTargets()
        XCTAssertTrue(pending.isEmpty, "Do not acknowledge an unmined swap from a pre-send balance")
    }

    func testRefundUsesSourceAccountAndActualRefundAsset() async throws {
        let (db,_) = try await fixture()
        try await settle(db, destination: "bnb", reference: token, outcome: "refunded", decimals: 6)
        let payout = try await job(db, network: "bnb", side: "payout")
        XCTAssertEqual(payout.reference, token); XCTAssertEqual(payout.accountID, "wbnb")
        let targets = try await db.pendingSwapBalanceRefreshTargets()
        XCTAssertEqual(targets.map(\.networkID), ["bnb"])
    }

    func testWorkerRetriesOfflineAndStaleSuccessAndKeepsDestinationIndependent() async throws {
        let (db,_) = try await fixture()
        try await settle(db)
        let probe = SwapBalanceProbe()
        let worker = SwapBalanceRefresher(database: db, delays: [.zero,.zero,.zero], sleep: { _ in }) { target,jobs in
            let attempt = await probe.call(target.networkID)
            if target.networkID == "bnb", attempt == 1 { throw URLError(.notConnectedToInternet) }
            if target.networkID == "bnb", attempt == 2 { return [] }
            return Set(jobs.map(\.id))
        }
        await worker.resume()
        try await wait { try await db.pendingSwapBalanceRefreshTargets().isEmpty }
        await worker.pause()
        let calls = await probe.calls
        XCTAssertEqual(calls["bnb"], 3); XCTAssertEqual(calls["base"], 1)
        let saved = try await db.nativeSwapOrders(walletID: "w", id: orderID).first
        XCTAssertEqual(saved?.verifiedOutcome, "complete", "Balance failure must not change swap completion or rebroadcast")
    }

    func testPausedAndExhaustedWorkSurvivesRestartAndWalletRemovalCancelsCommit() async throws {
        let (db,url) = try await fixture()
        try await settle(db)
        let probe = SwapBalanceProbe()
        let worker = SwapBalanceRefresher(database: db, delays: [.zero], sleep: { _ in }) { target,_ in
            _ = await probe.call(target.networkID); return []
        }
        await worker.resume()
        try await wait { await probe.calls.count == 2 }
        await worker.pause()
        let reopened = try await OathDatabase.open(at: url)
        let targets = try await reopened.pendingSwapBalanceRefreshTargets()
        XCTAssertEqual(targets.count, 2)
        let stale = try await job(reopened, network: "base", side: "payout")
        try await reopened.pool.write { try $0.execute(sql: "UPDATE wallets SET deletedAt=300 WHERE id='w'") }
        try await reopened.completeSwapBalanceRefreshes([stale])
        let completions = try await reopened.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM nativeSwapBalanceRefreshes") }
        XCTAssertEqual(completions, 0)
    }

    func testNonEVMInventoryMustCoverThePayoutTransactionAndExactToken() async throws {
        for (network,table,sync,version) in [("solana","solanaHoldings","solanaSync","slot"),
            ("stellar","stellarHoldings","stellarSync","checkpoint"),("sui","suiHoldings","suiSync","checkpoint"),
            ("xrpl","xrplHoldings","xrplSync","checkpoint"),("polkadot","polkadotHoldings","polkadotSync","checkpoint")] {
            let (db,_) = try await fixture(destination: network)
            try await settle(db, destination: network)
            let payout = try await job(db, network: network, side: "payout"), owner = owner, hash = payoutHash
            try await db.pool.write { sql in
                try TransactionRecord(id: network + ":" + hash, networkID: network, hash: hash, state: "confirmed",
                    blockHeight: 101, timestamp: 100, updatedAt: 100).insert(sql)
                let ownerColumn = network == "solana" ? ",owner" : ""
                let ownerValue = network == "solana" ? ",?" : ""
                var syncArgs: StatementArguments = [payout.accountID,"fixture"]
                if network == "solana" { syncArgs += [owner] }
                try sql.execute(sql: "INSERT INTO \(sync)(accountID,runID\(ownerColumn)) VALUES(?,?\(ownerValue))", arguments: syncArgs)
                let extraColumns = network == "sui" ? ",reference,coinBalance,addressBalance" : network == "xrpl" ? ",reference,signedAmount" : network == "solana" ? "" : ",reference"
                let extraValues = network == "sui" ? ",'native','100','0'" : network == "xrpl" ? ",'native','100'" : network == "solana" ? "" : ",'native'"
                var args: StatementArguments = [payout.accountID,payout.assetID]
                if network == "solana" { args += [owner] }
                try sql.execute(sql: "INSERT INTO \(table)(accountID,assetID\(ownerColumn),amountAtomic,observedAt,verified,\(version)\(extraColumns)) VALUES(?,?\(ownerValue),'100',300,1,100\(extraValues))", arguments: args)
            }
            let stale = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertFalse(stale, network)
            try await db.pool.write { try $0.execute(sql: "UPDATE \(table) SET \(version)=101 WHERE accountID=?", arguments: [payout.accountID]) }
            let current = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertTrue(current, network)
        }
    }

    func testAdapterCoverageIncludesEveryExistingBalanceRefreshNetwork() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let matrix = try JSONDecoder().decode([String:String].self, from: Data(contentsOf: root.appendingPathComponent("Tools/BalanceRefreshCoverage.json")))
        for network in matrix.keys { XCTAssertNotNil(SwapBalanceAdapter.forNetwork(network), network) }
        XCTAssertNil(SwapBalanceAdapter.forNetwork("unknown"))
        XCTAssertNil(SwapBalanceAdapter.forNetwork("sepolia"))
    }

    func testRemainingAccountLedgersRequireFreshSuccessfulBalancesIncludingZero() async throws {
        for network in ["tron", "ton", "aptos", "near", "thorchain"] {
            let (db,_) = try await fixture(destination: network)
            try await settle(db, destination: network)
            let payout = try await job(db, network: network, side: "payout"), hash = payoutHash
            let table = network == "thorchain" ? "balances" : network + "Holdings", sync = network + "Sync"
            try await db.pool.write { sql in
                try TransactionRecord(id: network + ":" + hash, networkID: network, hash: hash, state: "confirmed",
                    blockHeight: 101, timestamp: 100, updatedAt: 100).insert(sql)
                let extra = network == "aptos" ? ",ledgerVersion" : ["near","thorchain"].contains(network) ? (network == "near" ? ",blockHeight" : ",height") : ""
                try sql.execute(sql: "INSERT INTO \(sync)(accountID,runID\(extra)) VALUES(?,'fixture'\(extra.isEmpty ? "" : ",101"))", arguments: [payout.accountID])
                if network == "thorchain" {
                    try BalanceRecord(accountID: payout.accountID, assetID: payout.assetID, networkID: network,
                        amountAtomic: "0", observedAt: 150, blockHeight: 101, source: "fixture").insert(sql)
                } else {
                    let extra = network == "near" ? ",reference,blockHeight" : ""
                    try sql.execute(sql: "INSERT INTO \(table)(accountID,assetID,amountAtomic,observedAt,verified\(extra)) VALUES(?,?,'0',150,1\(extra.isEmpty ? "" : ",'native',101"))",
                        arguments: [payout.accountID,payout.assetID])
                }
            }
            let old = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertFalse(old, network)
            try await db.pool.write { try $0.execute(sql: "UPDATE \(table) SET observedAt=300 WHERE accountID=?", arguments: [payout.accountID]) }
            let current = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertTrue(current, network)
            if network != "thorchain" {
                try await db.pool.write { try $0.execute(sql: "UPDATE \(sync) SET failure='offline' WHERE accountID=?", arguments: [payout.accountID]) }
                let failed = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
                XCTAssertFalse(failed, network)
            }
        }
    }

    func testEveryUTXONetworkAcknowledgesVerifiedScanBeforeActivityIndexing() async throws {
        for network in UTXONetwork.allCases {
            let (db,_) = try await fixture(destination: network.rawValue)
            try await settle(db, destination: network.rawValue)
            let payout = try await job(db, network: network.rawValue, side: "payout")
            try await db.pool.write { sql in
                // The balance scanner verifies serialized transactions before
                // these records are committed. Activity indexing is independent.
                try sql.execute(sql: "INSERT INTO bitcoinWallets(accountID,descriptor,preferredType,lastSuccess,tipHeight) VALUES(?,X'00',0,300,101)", arguments: [payout.accountID])
                try sql.execute(sql: "INSERT INTO bitcoinHistory(accountID,txid,height) VALUES(?,?,100)", arguments: [payout.accountID,payout.hash])
                try sql.execute(sql: "INSERT INTO bitcoinTransactions(accountID,txid,raw) VALUES(?,?,X'00')", arguments: [payout.accountID,payout.hash])
            }
            let current = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertTrue(current, network.rawValue)
            try await db.pool.write { try $0.execute(sql: "UPDATE bitcoinHistory SET height=0 WHERE accountID=?", arguments: [payout.accountID]) }
            let pending = try await db.swapBalanceIsCurrent(payout, refreshedAfter: Date(timeIntervalSince1970: 200))
            XCTAssertFalse(pending, network.rawValue)
        }
    }

    private func wait(_ predicate: () async throws -> Bool) async throws {
        for _ in 0..<300 {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Background balance worker did not finish")
    }
}

private actor SwapBalanceProbe {
    var calls: [String:Int] = [:]
    func call(_ network: String) -> Int { calls[network, default: 0] += 1; return calls[network]! }
}
