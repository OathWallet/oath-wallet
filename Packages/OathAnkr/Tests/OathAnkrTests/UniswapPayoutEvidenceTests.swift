import Foundation
import XCTest
@testable import OathAnkr

final class UniswapPayoutEvidenceTests: XCTestCase {
    let owner = "0x" + String(repeating: "12", count: 20)
    let router = "0x" + String(repeating: "34", count: 20)
    let token = "0x" + String(repeating: "56", count: 20)
    let txHash = "0x" + String(repeating: "ab", count: 32)
    let block = "0x" + String(repeating: "cd", count: 32)
    func word(_ value: String) -> String {
        let hex = value.hasPrefix("0x") ? String(value.dropFirst(2)) : value
        return "0x" + String(repeating: "0", count: 64 - hex.count) + hex
    }
    func log(_ topic: String, amount: String = "64", index: Int = 0, debit: Bool = false, removed: Bool = false) -> SolanaJSON {
        let topics = topic == EVMHistorySwap.transferTopic ? [topic, word(debit ? owner : router), word(debit ? router : owner)] : [topic, word(owner)]
        return .object(["transactionHash": .string(txHash), "blockHash": .string(block), "logIndex": .string("0x" + String(index, radix: 16)),
            "address": .string(token), "removed": .bool(removed), "topics": .array(topics.map(SolanaJSON.string)), "data": .string(word(amount))])
    }
    func evidence(_ logs: [SolanaJSON], kind: String = "swap", failed: Bool = false, traced: Bool = false) -> EVMHistoryEvidence {
        let target = kind == "swap" ? router : token
        let input = kind == "wrap" ? "0xd0e30db0" : kind == "unwrap" ? "0x2e1a7d4d" + word("64").dropFirst(2) : "0x3593564c"
        let value = kind == "wrap" ? "0x64" : "0x0"
        let tx: SolanaJSON = .object(["hash": .string(txHash), "blockHash": .string(block), "chainId": .string("0x1"),
            "from": .string(owner), "to": .string(target), "input": .string(input), "value": .string(value)])
        let receipt: SolanaJSON = .object(["transactionHash": .string(txHash), "blockHash": .string(block),
            "status": .string(failed ? "0x0" : "0x1"), "from": .string(owner), "to": .string(target), "logs": .array(logs)])
        let trace: EVMHistoryTrace? = traced ? .init(chainID: 1, transactionHash: txHash, blockHash: block,
            root: .object(["type": .string("CALL"), "from": .string(owner), "to": .string(target), "input": .string(input), "value": .string(value),
                "calls": .array([.object(["type": .string("CALL"), "from": .string(router), "to": .string(owner), "value": .string("0x64")])])])) : nil
        return .init(transaction: tx, receipt: receipt, trace: trace)
    }
    func payout(_ evidence: EVMHistoryEvidence, kind: String = "swap", native: Bool = false) throws -> String? {
        try evidence.uniswapPayout(hash: txHash, chainID: 1, sender: owner, recipient: owner,
                                  reference: native ? "native" : token, wrapped: token, kind: kind)
    }
    func testNetReceivedSubtractsOutgoingTokenMovements() throws {
        XCTAssertEqual(try payout(evidence([log(EVMHistorySwap.transferTopic), log(EVMHistorySwap.transferTopic, amount: "a", index: 1, debit: true)])), "90")
    }
    func testDuplicateLogsAreNotDoubleCounted() throws {
        let entry = log(EVMHistorySwap.transferTopic)
        XCTAssertEqual(try payout(evidence([entry, entry])), "100")
        XCTAssertNil(try payout(evidence([entry, log(EVMHistorySwap.transferTopic, amount: "65")])))
    }
    func testFailedRemovedOrUnboundReceiptsNeverConfirm() throws {
        let receipt = evidence([log(EVMHistorySwap.transferTopic)])
        XCTAssertNil(try payout(evidence([log(EVMHistorySwap.transferTopic)], failed: true)))
        XCTAssertNil(try payout(evidence([log(EVMHistorySwap.transferTopic, removed: true)])))
        XCTAssertNil(try receipt.uniswapPayout(hash: block, chainID: 1, sender: owner, recipient: owner, reference: token))
        XCTAssertNil(try receipt.uniswapPayout(hash: txHash, chainID: 10, sender: owner, recipient: owner, reference: token))
        XCTAssertNil(try receipt.uniswapPayout(hash: txHash, chainID: 1, sender: router, recipient: owner, reference: token))
        XCTAssertNil(try receipt.uniswapPayout(hash: txHash, chainID: 1, sender: owner, recipient: router, reference: token))
    }
    func testWrapWithoutTransferAndWithoutIndexer() throws {
        XCTAssertEqual(try payout(evidence([log(EVMHistorySwap.topic("Deposit(address,uint256)"))], kind: "wrap"), kind: "wrap"), "100")
        XCTAssertNil(try payout(evidence([log(EVMHistorySwap.topic("Deposit(address,uint256)"), amount: "63")], kind: "wrap"), kind: "wrap"))
    }
    func testWrapWithMintOnlyOrBothEventsCountsOnce() throws {
        let transfer = log(EVMHistorySwap.transferTopic)
        XCTAssertEqual(try payout(evidence([transfer], kind: "wrap"), kind: "wrap"), "100")
        XCTAssertEqual(try payout(evidence([transfer, log(EVMHistorySwap.topic("Deposit(address,uint256)"), index: 1)], kind: "wrap"), kind: "wrap"), "100")
    }
    func testUnwrapRequiresExactWithdrawalFromVerifiedWrappedContract() throws {
        XCTAssertEqual(try payout(evidence([log(EVMHistorySwap.topic("Withdrawal(address,uint256)"))], kind: "unwrap"), kind: "unwrap", native: true), "100")
        XCTAssertNil(try payout(evidence([], kind: "unwrap"), kind: "unwrap", native: true))
    }
    func testNativeCreditRequiresBoundExecutionEvidence() throws {
        XCTAssertNil(try payout(evidence([]), native: true))
        XCTAssertEqual(try payout(evidence([], traced: true), native: true), "100")
    }
}
