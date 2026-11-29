import Foundation
import XCTest
@testable import OathAnkr

final class LiFiHistoryCompletionTests: XCTestCase {
    private let owner = "0x" + String(repeating: "12", count: 20)
    private let input = "0x" + String(repeating: "34", count: 20)
    private let output = "0x" + String(repeating: "56", count: 20)
    private let order = String(repeating: "ab", count: 32)
    private let txHash = "0x" + String(repeating: "cd", count: 32)
    private let block = "0x" + String(repeating: "ef", count: 32)

    private func word(_ hex: String) -> String {
        let digits = hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex
        return String(repeating: "0", count: 64 - digits.count) + digits
    }

    private func evidence(chain: UInt64, router: String, native: Bool = false, nativeOutput: Bool = false, refund: UInt64 = 0,
                          receiver: String? = nil, eventID: String? = nil, removed: Bool = false) throws -> EVMHistoryEvidence {
        let spent: UInt64 = 9_105_753_614_445_281
        let received: UInt64 = 4_990_252_815_796_224_897
        let sold = native ? EVMPermissionRemoval.zero : input
        let value = native ? "0x" + String(spent, radix: 16) : "0x0"
        let call = "0x736eac0b" + order
        let tx: SolanaJSON = .object(["hash": .string(txHash), "from": .string(owner), "to": .string(router),
            "blockHash": .string(block), "input": .string(call), "value": .string(value), "chainId": .string("0x" + String(chain, radix: 16))])
        var logs: [SolanaJSON] = []
        func append(_ address: String, _ topics: [String], _ data: String, removed: Bool = false) {
            logs.append(.object(["transactionHash": .string(txHash), "blockHash": .string(block), "removed": .bool(removed),
                "address": .string(address), "logIndex": .string("0x" + String(logs.count, radix: 16)),
                "topics": .array(topics.map(SolanaJSON.string)), "data": .string("0x" + data)]))
        }
        func transfer(_ token: String, _ from: String, _ to: String, _ amount: UInt64) {
            append(token, [EVMHistorySwap.transferTopic, "0x" + word(from), "0x" + word(to)], word(String(amount, radix: 16)))
        }
        if !native { transfer(sold, owner, router, spent) }
        if !nativeOutput {
            transfer(output, router, owner, received - 1)
            transfer(output, router, owner, 1)
        }
        let bought = nativeOutput ? EVMPermissionRemoval.zero : output
        let data = ["e0","100",receiver ?? owner,sold,bought,String(spent, radix: 16),String(received, radix: 16),"0","0"]
        append(router, [LiFiHistoryCompletion.topic, "0x" + (eventID ?? order)], data.map(word).joined(), removed: removed)
        let receipt: SolanaJSON = .object(["from": .string(owner), "to": .string(router), "status": .string("0x1"),
            "transactionHash": .string(txHash), "blockHash": .string(block), "logs": .array(logs)])
        let root: SolanaJSON = .object(["type": .string("CALL"), "from": .string(owner), "to": .string(router),
            "input": .string(call), "value": .string(value), "calls": .array(refund == 0 ? [] : [
                .object(["type": .string("CALL"), "from": .string(router), "to": .string(owner), "value": .string("0x" + String(refund, radix: 16))])
            ])])
        return .init(transaction: tx, receipt: receipt, trace: native ? .init(chainID: chain, transactionHash: txHash, blockHash: block, root: root) : nil)
    }

    private func classify(_ e: EVMHistoryEvidence, chain: UInt64 = 56) throws -> EVMHistorySwap? {
        try EVMHistorySwap.classify(transaction: e.transaction, receipt: e.receipt,
            owner: XCTUnwrap(e.transaction["from"].string), chainID: chain, trace: e.trace)
    }

    func testEveryBundledEVMDiamondClassifiesItsOwnReceipt() throws {
        struct Catalog: Decodable {
            struct Chain: Decodable { let id: UInt64; let chainType: String; let diamondAddress: String? }
            let chains: [Chain]
        }
        let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../OathApp/Resources/LiFiSwapDefaults.json")
        let chains = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL)).chains.filter { $0.chainType == "EVM" }
        XCTAssertFalse(chains.isEmpty)
        for chain in chains {
            let router = try XCTUnwrap(chain.diamondAddress?.lowercased())
            XCTAssertEqual(LiFiHistoryCompletion.router(chainID: chain.id), router, "chain \(chain.id)")
            let swap = try XCTUnwrap(classify(evidence(chain: chain.id, router: router), chain: chain.id), "chain \(chain.id)")
            XCTAssertEqual(swap.input, input)
            XCTAssertEqual(swap.output, output)
            XCTAssertEqual(swap.spent, "9105753614445281")
            XCTAssertEqual(swap.received, "4990252815796224897")
            let nativePayout = try XCTUnwrap(classify(evidence(chain: chain.id, router: router, nativeOutput: true), chain: chain.id))
            XCTAssertEqual(nativePayout.output, "native")
            XCTAssertEqual(nativePayout.received, swap.received)
        }
    }

    func testNativeInputNetsRefundAndRequiresEvidenceForTheSameChainAndOrder() throws {
        let router = try XCTUnwrap(LiFiHistoryCompletion.router(chainID: 56))
        let e = try evidence(chain: 56, router: router, native: true, refund: 1_000)
        let swap = try XCTUnwrap(classify(e))
        XCTAssertEqual(swap.input, "native")
        XCTAssertEqual(swap.spent, "9105753614444281")
        XCTAssertEqual(swap.received, "4990252815796224897")
        XCTAssertNil(try classify(.init(transaction: e.transaction, receipt: e.receipt)))
        XCTAssertNil(try classify(e, chain: 1))
        XCTAssertNil(try classify(evidence(chain: 56, router: input)))
        XCTAssertNil(try classify(evidence(chain: 56, router: router, eventID: String(repeating: "ff", count: 32))))
        XCTAssertNil(try classify(evidence(chain: 56, router: router, receiver: input)))
        XCTAssertNil(try classify(evidence(chain: 56, router: router, removed: true)))
    }

    func testReplayReportedBNBToUSDTReceiptAndTrace() throws {
        // The offline capture retains the mined event, transfer amounts and call tree
        // with anonymized identifiers. The original public RPC response can also be replayed.
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "bnb-lifi-native-usdt", withExtension: "json", subdirectory: "Fixtures/HistorySwaps"))
        let original = ProcessInfo.processInfo.environment["OATH_BNB_USDT_HISTORY_RECEIPT"].map { URL(fileURLWithPath: $0) }
        for url in [fixture, original].compactMap({ $0 }) {
            let e = try JSONDecoder().decode(EVMHistoryEvidence.self, from: Data(contentsOf: url))
            let swap = try XCTUnwrap(classify(e))
            XCTAssertEqual(swap.input, "native")
            XCTAssertEqual(swap.output, "0x55d398326f99059ff775485246999027b3197955")
            XCTAssertEqual(swap.spent, "9105753614445281")
            XCTAssertEqual(swap.received, "4990252815796224897")
        }
    }
}
