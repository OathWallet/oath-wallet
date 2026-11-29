import XCTest
@testable import OathAnkr

private actor SuiConnectTransport: AnkrTransport {
    enum Mode:Sendable { case valid, wrongChain, failure, truncated, malformedAmount, changed, token, withdrawShortfall }
    let mode:Mode
    var calls=0
    init(_ mode:Mode) { self.mode=mode }
    func send(_ request:URLRequest) async throws -> (Data,Int) {
        calls += 1
        if mode == .withdrawShortfall {
            let message = "Invalid argument: Error checking transaction input objects: Invalid withdraw reservation: Insufficient address balance of coin type 0x2::sui::SUI for address 0x2"
            return (try JSONSerialization.data(withJSONObject: ["errors": [["message": message]]]), 200)
        }
        let tokenType = "0x3::example::TEST"
        if mode == .token, let body = request.httpBody,
           String(decoding:body,as:UTF8.self).contains("coinMetadata") {
            return (try JSONSerialization.data(withJSONObject:["data":["chainIdentifier":SuiSendNetwork.testnet.chainIdentifier,
                "t0":["name":"Test Coin","symbol":"TEST","decimals":6]]]),200)
        }
        let owner = try SuiIdentity.address("0x2")
        let amount = mode == .malformedAmount ? "-" : mode == .changed && calls > 1 ? "2000000":"1000000"
        let value:[String:Any] = ["data":[
            "chainIdentifier":mode == .wrongChain ? SuiSendNetwork.mainnet.chainIdentifier:SuiSendNetwork.testnet.chainIdentifier,
            "epoch":["epochId":"100"],
            "simulateTransaction":["effects":["status":mode == .failure ? "FAILURE":"SUCCESS","executionError":["message":"Test execution rejected"],
                "gasEffects":["gasSummary":["computationCost":"1000","storageCost":"500","storageRebate":"100"]],
                "objectChanges":["pageInfo":["hasNextPage":false],"nodes":[[
                    "address":"0xcafe", "idCreated":true, "idDeleted":false, "inputState":NSNull(),
                    "outputState":["address":"0xcafe", "version":1, "digest":SuiSendCrypto.base58(Data(repeating:0,count:32)),
                        "owner":["__typename":"AddressOwner","address":["address":owner]],
                        "asMoveObject":["contents":["type":["repr":"0x2::coin::Coin<0x2::sui::SUI>"]]],"asMovePackage":NSNull()]
                ]]],
                "balanceChanges":["pageInfo":["hasNextPage":mode == .truncated],"nodes":[["owner":["address":owner],"coinType":["repr":mode == .token ? tokenType:"0x2::sui::SUI"],"amount":amount]]]
            ]]]]
        return (try JSONSerialization.data(withJSONObject:value),200)
    }
}
final class WalletConnectSuiReviewTests:XCTestCase {
    func testNativeSwapResolvesSdkInputWithoutChangingCommandsOrGasOwner() throws {
        let source = """
        {"version":2,"gasData":{"owner":"0x2","budget":"8000000","price":null,"payment":null},
         "inputs":[{"UnresolvedObject":{"objectId":"0x7"}},{"Pure":{"bytes":"KgAAAAAAAAA="}}],
         "commands":[{"SplitCoins":{"coin":{"GasCoin":true},"amounts":[{"Input":1}]}},
                     {"MoveCall":{"package":"0x3","module":"dex","function":"swap","typeArguments":["0x2::sui::SUI"],
                      "arguments":[{"Input":0},{"NestedResult":[0,0]}]}}]}
        """
        let input = try SuiSwapTransaction.rpcInput(source, sender: "0x2")
        let tx = input["kind"]["programmableTransaction"]
        XCTAssertEqual(try SuiIdentity.address("0x2"), input["sender"].string)
        XCTAssertEqual(input["gasPayment"]["budget"], .string("8000000"))
        XCTAssertEqual(tx["inputs"].array?.last?["pure"], .string("KgAAAAAAAAA="))
        XCTAssertEqual(tx["commands"].array?.first?["splitCoins"]["coin"]["kind"], .string("GAS"))
        let call = try XCTUnwrap(tx["commands"].array?.last?["moveCall"])
        XCTAssertEqual(call["arguments"].array?.last, .object(["kind": .string("RESULT"), "result": .number("0"), "subresult": .number("0")]))
        XCTAssertThrowsError(try SuiSwapTransaction.rpcInput(source, sender: "0x5"))
        XCTAssertThrowsError(try SuiSwapTransaction.rpcInput(source.replacingOccurrences(of: "MoveCall", with: "Publish"), sender: "0x2"))
    }

    func testTokenPreviewRetainsExactAmountTypeAndDecimals() async throws {
        let client=try SuiSendClient(network:.testnet,transport:SuiConnectTransport(.token))
        let review=try await client.walletConnectReview(WalletConnectSuiTests().request())
        let reference=try SuiIdentity.reference("0x3::example::TEST")
        XCTAssertEqual(review.tokens[reference]?.decimals,6)
        XCTAssertEqual(review.tokens[reference]?.symbol,"TEST")
        XCTAssertTrue(review.changes[0].contains("1000000 atomic " + (try SuiIdentity.coinType(reference))))
        try await client.walletConnectPreflight(review)
    }
    func testLiveReviewUsesNetworkSimulationAndNativeUnits() async throws {
        let client=try SuiSendClient(network:.testnet,transport:SuiConnectTransport(.valid))
        let request=try WalletConnectSuiTests().request(),review=try await client.walletConnectReview(request)
        XCTAssertEqual(review.estimatedFee,1400)
        XCTAssertEqual(review.tokens["native"]?.decimals,9)
        XCTAssertEqual(review.changes.count,1)
        try await client.walletConnectPreflight(review)
    }
    func testWrongNetworkFailureTruncationAndMalformedAmountsRejected() async throws {
        for mode in [SuiConnectTransport.Mode.wrongChain,.failure,.truncated,.malformedAmount] {
            let client=try SuiSendClient(network:.testnet,transport:SuiConnectTransport(mode))
            do { _ = try await client.walletConnectReview(WalletConnectSuiTests().request()); XCTFail("Unsafe simulation accepted") } catch { XCTAssertTrue(error is SuiSendError) }
        }
    }
    func testNativeWithdrawShortageReachesMaxAsFundingError() async throws {
        let client = try SuiSendClient(network: .testnet, transport: SuiConnectTransport(.withdrawShortfall))
        do {
            _ = try await client.walletConnectReview(WalletConnectSuiTests().request())
            XCTFail("Accepted an unfunded withdrawal")
        } catch { XCTAssertEqual(error as? SuiSendError, .insufficientFunds) }
    }
    func testChangedEffectsNeedNewApproval() async throws {
        let client=try SuiSendClient(network:.testnet,transport:SuiConnectTransport(.changed))
        let review=try await client.walletConnectReview(WalletConnectSuiTests().request())
        do { try await client.walletConnectPreflight(review); XCTFail("Changed effects accepted") } catch { XCTAssertEqual(error as? SuiSendError,.changed) }
    }
}
