import Foundation
import GRDB
import XCTest
@testable import OathAnkr
@testable import OathDatabase

@MainActor final class SolanaBridgeHistoryTests: XCTestCase {
    let owner = "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"
    let recipient = "0x" + String(repeating: "a", count: 40)
    let transactionHash = "0x" + String(repeating: "b", count: 64)
    let usdt = "0x55d398326f99059ff775485246999027b3197955"
    let marker = "3i5JeuZuUxeKtVysUnwQNGerJP2bSMX9fTFfS4Nxe3Br"

    func database(at url: URL, sender: String, receiver: String) async throws -> OathDatabase {
        let db = try await OathDatabase.open(at: url)
        try await db.seed(networks: [
            .init(id: "solana", name: "Solana", family: "account", symbol: "SOL", decimals: 9, derivationPath: "", logo: "", sortOrder: 0),
            .init(id: "bnb", name: "BNB Smart Chain", family: "evm", symbol: "BNB", decimals: 18, derivationPath: "", logo: "", sortOrder: 1)
        ], assets: [
            .init(id: "sol", networkID: "solana", reference: "native", name: "Solana", symbol: "SOL", decimals: 9),
            .init(id: "bnb", networkID: "bnb", reference: "native", name: "BNB", symbol: "BNB", decimals: 18),
            .init(id: "usdt", networkID: "bnb", reference: usdt, name: "Tether", symbol: "USDT", decimals: 18)
        ])
        try await db.importWalletIfNeeded(.init(id: "wallet", name: "Fixture", kind: "hd", vaultReference: "fixture", createdAt: 1), accounts: [
            .init(id: "sender", walletID: "wallet", networkID: "solana", address: sender, derivationPath: ""),
            .init(id: "receiver", walletID: "wallet", networkID: "bnb", address: receiver, derivationPath: "")
        ])
        return db
    }

    func index(_ transaction: SolanaTransaction, owner: String, in db: OathDatabase) async throws {
        let ticket = try await db.beginSolanaSync(accountID: "sender")
        XCTAssertEqual(ticket.owner, owner)
        let work = try await db.solanaHistoryWork(ticket, since: .greatestFiniteMagnitude)
        let cursor = try XCTUnwrap(work.first)
        let page = SolanaSignaturePage(signatures: [.init(signature: transaction.signature, slot: transaction.slot, blockTime: transaction.timestamp, failed: false)], archival: true)
        try await db.commitSolanaHistory([transaction], page: page, cursor: cursor, ticket: ticket, backfill: false, pageSize: 20, catalog: [:])
    }

    func solanaTransaction(signature: String, marked: Bool, signer: Bool = true) throws -> SolanaTransaction {
        let program = marked ? marker : "11111111111111111111111111111111"
        let raw: [String: Any] = ["slot": 100, "blockTime": 1000,
            "transaction": ["signatures": [signature], "message": [
                "accountKeys": [["pubkey": owner, "signer": signer]],
                "instructions": [["programId": program]]]],
            "meta": ["err": NSNull(), "fee": 5000, "preBalances": [1000000], "postBalances": [800000],
                     "preTokenBalances": [], "postTokenBalances": [], "logMessages": ["Program log: LI.FI TX: untrusted text"]]]
        let rpc = try JSONDecoder().decode(SolanaJSON.self, from: JSONSerialization.data(withJSONObject: raw))
        return try SolanaDecoding.transaction(rpc, signature: signature, owner: owner)
    }

    func testPreUpgradeAndOrdinarySendWithSimilarAmount() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("wallet.sqlite")
        let db = try await database(at: path, sender: owner, receiver: recipient)
        let bridge = try solanaTransaction(signature: String(repeating: "2", count: 87), marked: true)
        let send = try solanaTransaction(signature: String(repeating: "3", count: 87), marked: false)
        let unsigned = try solanaTransaction(signature: bridge.signature, marked: true, signer: false)
        XCTAssertFalse(try SolanaDecoding.hasLiFiInstruction(unsigned, owner: owner))
        try await index(bridge, owner: owner, in: db)
        try await index(send, owner: owner, in: db)
        try await db.pool.write { try $0.execute(sql: "UPDATE solanaTransactions SET liFiInstruction=NULL") }
        let before = try await db.chainHistory(walletID: "wallet", currency: "USD")
        XCTAssertEqual(before.map(\.entry.direction), ["outgoing","outgoing"])
        let candidates = try await db.solanaBridgeCandidates(walletID: "wallet")
        XCTAssertEqual(candidates.map(\.signature), [bridge.signature])
        let c = try XCTUnwrap(candidates.first)
        do {
            try await db.saveSolanaBridge(c, sourceReference: "native", decimals: 9, spent: "195001", tool: "near", outcome: "pending", payout: nil)
            XCTFail("Accepted a bridge amount larger than the decoded debit")
        } catch StoreError.staleSync { }
        try await db.saveSolanaBridge(c, sourceReference: "native", decimals: 9, spent: "190000", tool: "near", outcome: "pending", payout: nil)
        let pending = try await db.transactionDetails(accountID: "sender", transactionID: "solana:" + bridge.signature)
        XCTAssertEqual(pending?.swap?.entry.direction, "bridgeOutgoing")
        XCTAssertEqual(pending?.swap?.routeOutcome, "pending")
        XCTAssertNil(pending?.swap?.receivedAtomic)

        let payout = BridgePayout(asset: .init(id: "bnb:" + usdt, networkID: "bnb", reference: usdt, name: "Tether", symbol: "USDT", decimals: 18),
                                  recipient: recipient, hash: transactionHash, amount: "7111111111111111111",
                                  blockHash: "0x" + String(repeating: "d", count: 64))
        try await db.saveSolanaBridge(c, sourceReference: "native", decimals: 9, spent: "190000", tool: "near", outcome: "complete", payout: payout)
        let result = try await db.chainHistory(walletID: "wallet", currency: "USD")
        let item = try XCTUnwrap(result.first { $0.entry.hash == bridge.signature })
        XCTAssertEqual(result.first { $0.entry.hash == send.signature }?.entry.direction, "outgoing")
        XCTAssertEqual(item.entry.direction, "bridge")
        XCTAssertEqual(item.entry.amountAtomic, "190000")
        XCTAssertEqual(item.outputHolding?.symbol, "USDT")
        XCTAssertEqual(item.receivedAtomic, payout.amount)
        XCTAssertEqual(item.outputTransactionHash, transactionHash)
        XCTAssertNil(item.outputTransactionID)

        let hash = transactionHash
        try await db.pool.write { sql in
            try TransactionRecord(id: "delivery", networkID: "bnb", hash: hash, state: "confirmed", blockHash: payout.blockHash, timestamp: 1100, updatedAt: 1100).insert(sql)
            try ActivityRecord(id: "credit", walletID: "wallet", accountID: "receiver", networkID: "bnb", transactionID: "delivery",
                               assetID: "usdt", direction: "incoming", amountAtomic: payout.amount, counterparty: "", timestamp: 1100).insert(sql)
        }
        let merged = try await db.chainHistory(walletID: "wallet", currency: "USD")
        XCTAssertEqual(merged.count, 2)
        var filter = HistoryFilter()
        filter.directions = [.swap]
        let scoped = try await db.chainHistory(walletID: "wallet", networkID: "bnb", accountID: "receiver", assetID: "usdt", currency: "USD", filter: filter)
        XCTAssertEqual(scoped.map(\.id), [item.id])
        let incoming = try await db.transactionDetails(accountID: "receiver", transactionID: "delivery")
        XCTAssertEqual(incoming?.swap?.entry.hash, bridge.signature)
        let finished = try await db.nextSolanaBridgeLookup(accountID: "sender", signature: bridge.signature)
        XCTAssertNil(finished)
        try db.pool.close()
        let reopened = try await OathDatabase.open(at: path)
        let offline = try await reopened.transactionDetails(accountID: "sender", transactionID: "solana:" + bridge.signature)
        XCTAssertEqual(offline?.swap?.outputTransactionHash, hash)
        try await reopened.pool.write { try $0.execute(sql: "UPDATE transactions SET state='reorged' WHERE id='delivery'") }
        let stale = try await reopened.chainHistory(walletID: "wallet", currency: "USD")
        XCTAssertNil(stale.first { $0.entry.hash == bridge.signature }?.receivedAtomic)
        let retry = try await reopened.solanaBridgeCandidates(walletID: "wallet", signature: bridge.signature)
        XCTAssertEqual(retry.map(\.signature), [bridge.signature])
    }

    func testERC20PayoutRequiresMinedTransferToRecipientFromExactContract() throws {
        let block = "0x" + String(repeating: "c", count: 64)
        let topic = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
        let word = "0x" + String(repeating: "0", count: 63) + "a"
        let tx: SolanaJSON = .object(["hash": .string(transactionHash), "blockHash": .string(block), "chainId": .string("0x38")])
        let log: SolanaJSON = .object(["address": .string(usdt), "data": .string(word), "topics": .array([
            .string(topic), .string("0x" + String(repeating: "0", count: 64)), .string("0x" + String(repeating: "0", count: 24) + recipient.dropFirst(2))])])
        func verifies(_ token: String, _ address: String, _ amount: String, status: String = "0x1") throws -> Bool? {
            let receipt: SolanaJSON = .object(["transactionHash": .string(transactionHash), "blockHash": .string(block), "status": .string(status), "logs": .array([log])])
            return try EVMHistoryEvidence(transaction: tx, receipt: receipt).bridgePayout(hash: transactionHash, chainID: 56, reference: token, recipient: address, amount: amount)
        }
        XCTAssertEqual(try verifies(usdt, recipient, "10"), true)
        XCTAssertEqual(try verifies(usdt, recipient, "11"), false)
        XCTAssertEqual(try verifies(usdt, "0x" + String(repeating: "c", count: 40), "10"), false)
        XCTAssertEqual(try verifies("0x" + String(repeating: "e", count: 40), recipient, "10"), false)
        XCTAssertEqual(try verifies(usdt, recipient, "10", status: "0x0"), false)
    }

    /// Public RPC/LI.FI capture provided by the caller. Wallet identifiers never live in the fixture repository.
    func testReplayPublicSolanaToBNBReceipts() async throws {
        guard let path = ProcessInfo.processInfo.environment["OATH_BRIDGE_RECEIPT_FIXTURE"] else { throw XCTSkip("Requires a public bridge receipt capture") }
        let root = try JSONDecoder().decode(SolanaJSON.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let status = root["status"], from = try XCTUnwrap(status["fromAddress"].string), to = try XCTUnwrap(status["toAddress"].string?.lowercased())
        let send = status["sending"], receive = status["receiving"]
        let signature = try XCTUnwrap(send["txHash"].string), hash = try XCTUnwrap(receive["txHash"].string)
        let amount = try XCTUnwrap(receive["amount"].string), spent = try XCTUnwrap(send["amount"].string)
        XCTAssertEqual(status["status"].string, "DONE")
        XCTAssertEqual(status["substatus"].string, "COMPLETED")
        XCTAssertEqual(send["chainId"].integer, 1_151_111_081_099_710)
        XCTAssertEqual(receive["chainId"].integer, 56)
        XCTAssertEqual(receive["token"]["address"].string, "0x" + String(repeating: "0", count: 40))
        let source = try SolanaDecoding.transaction(root["solana"], signature: signature, owner: from)
        let destination = EVMHistoryEvidence(transaction: root["transaction"], receipt: root["receipt"])
        XCTAssertEqual(try destination.bridgePayout(hash: hash, chainID: 56, reference: "native", recipient: to, amount: amount), true)
        XCTAssertEqual(try destination.bridgePayout(hash: hash, chainID: 56, reference: usdt, recipient: to, amount: amount), false)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await database(at: folder.appendingPathComponent("wallet.sqlite"), sender: from, receiver: to)
        try await index(source, owner: from, in: db)
        let candidates = try await db.solanaBridgeCandidates(walletID: "wallet", signature: signature)
        let candidate = try XCTUnwrap(candidates.first)
        let payout = BridgePayout(asset: .init(id: "bnb", networkID: "bnb", reference: "native", name: "BNB", symbol: "BNB", decimals: 18),
                                  recipient: to, hash: hash, amount: amount, blockHash: root["receipt"]["blockHash"].string)
        try await db.saveSolanaBridge(candidate, sourceReference: "native", decimals: 9, spent: spent,
                                     tool: try XCTUnwrap(status["tool"].string), outcome: "complete", payout: payout)
        let rows = try await db.chainHistory(walletID: "wallet", currency: "USD")
        let details = try await db.transactionDetails(accountID: "sender", transactionID: "solana:" + signature)
        let bridge = try XCTUnwrap(details?.swap)
        XCTAssertEqual(rows.map(\.entry.direction), ["bridge"])
        XCTAssertEqual(bridge.entry.amountAtomic, spent)
        XCTAssertEqual(bridge.outputHolding?.symbol, "BNB")
        XCTAssertEqual(bridge.outputTransactionHash, hash)
        XCTAssertEqual(bridge.receivedAtomic, amount)
    }
}
