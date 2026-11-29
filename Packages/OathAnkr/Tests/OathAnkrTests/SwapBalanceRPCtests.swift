import XCTest
@testable import OathAnkr

final class SwapBalanceRPCTests: XCTestCase, @unchecked Sendable {
    private let owner = "0x" + String(repeating: "1", count: 40)
    private let token = "0x" + String(repeating: "2", count: 40)
    private let transactionHash = "0x" + String(repeating: "a", count: 64)

    func testEveryMainnetReadsNativeAndActualTokenAtPostReceiptBlock() async throws {
        for network in EVMSendNetwork.allCases where !network.isTestnet {
            let transport = SwapBalanceTransport(network: network)
            let client = try EVMSendClient(network: network, endpoints: [URL(string: "https://fixture.test")!], transport: transport)
            let result = try await client.swapBalancesAfterTransaction(owner: owner, reference: token, hash: transactionHash, requiresSuccess: true)
            XCTAssertEqual(result?.native, "800", network.rawValue)
            XCTAssertEqual(result?.asset, "0", network.rawValue + ": a fully spent token must commit a real zero")
            XCTAssertEqual(result?.height, 101)
            let reads = await transport.reads
            XCTAssertEqual(Set(reads.map(\.0)), ["eth_getBalance","eth_call"])
            XCTAssertTrue(reads.allSatisfy { $0.1 == (network.isHyperEVM ? "latest" : "0x65") }, network.rawValue)
            let contracts = await transport.contracts
            XCTAssertEqual(contracts, [token])
        }
    }

    func testNativePayoutIsReadOnceAndFailedSourceStillRefreshesFees() async throws {
        let transport = SwapBalanceTransport(network: .base, mode: "failed")
        let client = try EVMSendClient(network: .base, endpoints: [URL(string: "https://fixture.test")!], transport: transport)
        let payout = try await client.swapBalancesAfterTransaction(owner: owner, reference: "native", hash: transactionHash, requiresSuccess: true)
        XCTAssertNil(payout)
        let source = try await client.swapBalancesAfterTransaction(owner: owner, reference: "native", hash: transactionHash, requiresSuccess: false)
        XCTAssertEqual(source?.native, "800")
        let reads = await transport.reads
        XCTAssertEqual(reads.count, 1)
    }

    func testMissingReceiptReorgAndLaggingHeadNeverPublishPreSwapBalances() async throws {
        for mode in ["missing","reorg","stale"] {
            let transport = SwapBalanceTransport(network: .base, mode: mode)
            let client = try EVMSendClient(network: .base, endpoints: [URL(string: "https://fixture.test")!], transport: transport)
            do {
                let result = try await client.swapBalancesAfterTransaction(owner: owner, reference: token, hash: transactionHash, requiresSuccess: true)
                XCTAssertNil(result, mode)
            } catch {
                XCTAssertEqual(mode, "stale")
                XCTAssertEqual(error as? EVMSendError, .changed)
            }
            let reads = await transport.reads
            XCTAssertTrue(reads.isEmpty, mode)
        }
    }
}

private actor SwapBalanceTransport: AnkrTransport {
    let network: EVMSendNetwork
    let mode: String
    var reads: [(String,String)] = []
    var contracts: [String] = []
    init(network: EVMSendNetwork, mode: String = "ok") { self.network = network; self.mode = mode }
    func send(_ request: URLRequest) async throws -> (Data,Int) {
        let payload = try JSONDecoder().decode(SolanaJSON.self, from: request.httpBody!)
        let responses = try (payload.array ?? [payload]).map { call -> SolanaJSON in
        guard let method = call["method"].string else { throw AnkrError.invalidResponse }
        let args = call["params"].array ?? []
        func hex(_ n: UInt64) -> SolanaJSON { .string("0x" + String(n, radix: 16)) }
        let blockHash = "0x" + String(repeating: "c", count: 64)
        let result: SolanaJSON
        switch method {
        case "eth_chainId": result = hex(network.chainID)
        case "eth_getTransactionReceipt":
            result = mode == "missing" ? .null : .object(["transactionHash": args[0], "blockNumber": hex(100),
                "blockHash": .string(blockHash), "status": hex(mode == "failed" ? 0 : 1)])
        case "eth_getBlockByNumber":
            let tag = args[0].string!, height: UInt64 = tag == "latest" ? (mode == "stale" ? 99 : 101) : UInt64(tag.dropFirst(2), radix: 16)!
            result = .object(["number": hex(height),"hash": .string(mode == "reorg" ? "0x" + String(repeating: "d", count: 64) : blockHash),
                "timestamp": hex(UInt64(Date.now.timeIntervalSince1970)),"baseFeePerGas": hex(1000)])
        case "eth_getBalance": reads.append((method,args.last!.string!)); result = hex(800)
        case "eth_call":
            reads.append((method,args.last!.string!)); contracts.append(args[0]["to"].string!); result = hex(0)
        default: throw AnkrError.invalidResponse
        }
        return .object(["jsonrpc": .string("2.0"),"id":call["id"],"result":result])
        }
        return (try JSONEncoder().encode(payload.array == nil ? responses[0] : .array(responses)),200)
    }
}
