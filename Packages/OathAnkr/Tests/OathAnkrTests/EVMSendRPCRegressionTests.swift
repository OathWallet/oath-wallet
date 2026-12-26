import XCTest
import OathDiagnostics
@testable import OathAnkr

actor EVMSendFixtureTransport:AnkrTransport {
    // A block timestamp is immutable across receipt reads.
    private let blockTimestamp = UInt64(Date.now.timeIntervalSince1970)
    var requests=0,broadcasts=0,methods=[String]()
    var hosts=[String]()
    var estimates=[SolanaJSON]()
    var headerReadTags: [String] = []
    let network:EVMSendNetwork
    var receiptLogs: [SolanaJSON]?
    func setReceiptLogs(_ logs: [SolanaJSON]) { receiptLogs = logs }
    var nativeBalance:String?
    let gasEstimate:UInt64
    var mode:String
    var nonceOverride:(latest:UInt64,pending:UInt64)?
    var pendingNativeBalance:String?,pendingTokenBalance:String?
    var plan:EVMSendPlan?,signed:EVMSignedSend?
    init(_ mode:String="normal",network:EVMSendNetwork = .arbitrum,nativeBalance:String?=nil,gasEstimate:UInt64?=nil) { self.mode=mode;self.network=network;self.nativeBalance=nativeBalance;self.gasEstimate=gasEstimate ?? network.minimumGas }
    func configure(_ p:EVMSendPlan,_ s:EVMSignedSend) { plan=p;signed=s }
    func fund(_ amount: String) { nativeBalance = amount }
    func changeMode(_ mode: String) { self.mode = mode }
    func pending(latest:UInt64=7,nonce:UInt64=8,native:String?=nil,token:String?=nil) {
        nonceOverride=(latest,nonce);pendingNativeBalance=native;pendingTokenBalance=token
    }
    func counts()->(Int,Int) { (requests,broadcasts) }
    private func hex(_ n:UInt64)->SolanaJSON { .string("0x"+String(n,radix:16)) }
    func send(_ request:URLRequest) async throws -> (Data,Int) {
        requests+=1
        hosts.append(request.url!.host!)
        if mode=="fallback",request.url?.host?.contains("blockdaemon")==true { return (Data(),503) }
        let payload=try JSONDecoder().decode(SolanaJSON.self,from:request.httpBody!)
        let calls=payload.array ?? [payload]
        let rows=try calls.map { call -> SolanaJSON in
            let method=call["method"].string!,params=call["params"].array ?? []
            methods.append(method)
            var result:SolanaJSON = .null
            switch method {
            case "Filecoin.ChainGetTipSetByHeight":
                result = .object(["Height":params[0],"Cids":.array([.object(["/":.string("fixture")])])])
            case "eth_chainId":result=hex(mode=="wrongChain" ? 5042:network.chainID)
            case "eth_getBlockByNumber":
                let height:UInt64 = params[0].string=="0x64" || (mode.hasPrefix("unfinalized") && params[0].string=="finalized") || (mode=="unsealed" && params[0].string=="latest") ? 100:101
                var b:[String:SolanaJSON] = ["number":hex(height),"hash":.string("0x"+String(repeating:"a",count:64)),"baseFeePerGas":hex(20_000_000_000),"timestamp":hex(blockTimestamp)]
                if mode == "swapFeeHeadroom" { b["baseFeePerGas"] = hex(300_000_000_000) }
                if params.last == .bool(true),let p=plan {
                    b["transactions"] = .array([.object(["from":.string(p.sender),"to":.string(mode=="cancelled" ? p.sender:p.recipient),"nonce":hex(p.nonce),"hash":.string("0x"+String(repeating:"b",count:64)),"value":.string(mode=="cancelled" ? "0x0":"0x1"),"input":.string("0x")])])
                };if ["legacy", "legacySwapHeadroom"].contains(mode) { b.removeValue(forKey:"baseFeePerGas") }
                if mode=="reorged" { b["hash"] = .string("0x"+String(repeating:"b",count:64)) }
                result = .object(b)
            case "eth_getBalance":result = .string(try (params.last?.string=="pending" ? pendingNativeBalance ?? nativeBalance:nativeBalance).map(EVMSendAmount.hex) ?? (mode=="empty" ? "0x0":"0x3635c9adc5dea00000")) // 1000 native units
            case "eth_getTransactionCount":
                if let n=nonceOverride { result=hex(params.last?.string=="pending" ? n.pending:n.latest) }
                else { result=hex(mode=="pending" && params.last?.string=="pending" ? 8 : ["replaced","cancelled"].contains(mode) ? 8:7) }
            case "linea_estimateGas":
                guard params[0]["maxFeePerGas"].isNull,params[0]["maxPriorityFeePerGas"].isNull else { throw EVMSendError.changed };result = .object(["gasLimit":hex(21000),"baseFeePerGas":hex(20_000_000_000),"priorityFeePerGas":hex(2_000_000_000)])
            case "eth_gasPrice":result=hex(mode=="expensive" ? 100_000_000_000_001:21_000_000_000)
                if mode == "swapFeeHeadroom" { result = hex(320_000_000_000) }
                if mode == "legacySwapHeadroom" { result = hex(5_254_371_152_317) }
            case "eth_maxPriorityFeePerGas":result=hex(1_000_000_000)
            case "eth_estimateGas":
                estimates.append(params[0])
                if ["celoAffordability","celoTokenAffordability"].contains(mode) {
                    let value=try IndexedEVMIdentity.amount(params[0]["value"])
                    guard value != "0" || mode=="celoTokenAffordability" else { throw EVMSendError.simulationFailed }
                    let cap=UInt64((params[0]["maxFeePerGas"].string ?? "0x0").dropFirst(2),radix:16) ?? 0
                    if let nativeBalance,EVMSendAmount.less(nativeBalance,try EVMSendAmount.add(value,String(cap*gasEstimate))) { if mode=="celoTokenAffordability" { throw EVMSendError.rpc(-32000) };throw SendFeeFundingError.insufficientNativeBalance }
                }
                result=hex(mode=="gasOverflow" ? UInt64.max:gasEstimate)
            case "eth_call":
                let data=params[0]["data"].string ?? ""
                if params[0]["to"].string==network.oracle { result=hex(1000) }
                else if data=="0x313ce567" { result=hex(mode=="decimals" ? 18:6) }
                else if data.hasPrefix("0x70a08231") { result = .string(try (params.last?.string=="pending" ? pendingTokenBalance:nil).map(EVMSendAmount.hex) ?? "0x0f4240") }
                else { result = .string(data=="0x" ? "0x":"0x"+String(repeating:"0",count:63)+(mode=="falseToken" ? "0":"1")) }
            case "eth_getTransactionByHash":
                if ["confirmed","failed","tampered","partialToken","missingToken","unfinalized","unfinalizedFailed","unfinalizedMalformed","unsealed","unfinalizedUnavailable","reorged"].contains(mode),let p=plan,let s=signed {
                    result = .object(["hash":.string(s.hash),"from":.string(p.sender),"to":.string(mode=="tampered" ? p.sender:p.receiver),
                        "chainId":hex(p.network.chainID),"type":hex(p.legacy ? 0:2),"gasPrice":hex(p.maxFeePerGas),"nonce":hex(p.nonce),"gas":hex(p.gasLimit),"maxFeePerGas":hex(p.maxFeePerGas),"maxPriorityFeePerGas":hex(p.maxPriorityFeePerGas),
                        "value":.string(try EVMSendAmount.hex(p.value)),"input":.string("0x"+TronSendCrypto.hex(try EVMSendCrypto.data(p))),"blockNumber":hex(101),"blockHash":.string("0x"+String(repeating:"a",count:64))])
                }
            case "eth_getTransactionReceipt":
                if ["confirmed","failed","tampered","partialToken","missingToken","unfinalized","unfinalizedFailed","unfinalizedMalformed","unsealed","unfinalizedUnavailable","reorged"].contains(mode),let p=plan,let s=signed {
                    result = .object(["transactionHash":.string(s.hash),"from":.string(p.sender),"to":.string(p.receiver),"blockNumber":hex(101),"blockHash":.string("0x"+String(repeating:"a",count:64)),"status":hex(mode=="unfinalizedMalformed" ? 2 : ["failed","unfinalizedFailed"].contains(mode) ? 0:1),"gasUsed":hex(network.minimumGas),"effectiveGasPrice":hex(network.isFilecoin ? try FilecoinSendFee.actual(gasUsed:21000,gasLimit:p.gasLimit,baseFee:20_000_000_000,feeCap:p.maxFeePerGas,premium:p.maxPriorityFeePerGas)/21000 : 20_000_000_000),"l1Fee":hex(1000),"logs":.array(try receiptLogs ?? (p.reference == "native" || mode == "missingToken" ? []:[.object(["address":.string(p.reference),"topics":.array([.string(EVMSendIdentity.transferTopic),.string("0x"+String(repeating:"0",count:24)+p.sender.dropFirst(2)),.string("0x"+String(repeating:"0",count:24)+p.recipient.dropFirst(2))]),"data":.string(try EVMSendAmount.hex(mode == "partialToken" ? EVMSendAmount.subtract(p.amount,"1"):p.amount))])]))])
                }
            case "eth_sendRawTransaction":broadcasts+=1;result = .string(signed?.hash ?? "")
            default:throw EVMSendError.malformed
            }
            if ["firstHeaderMissing", "headerMissing", "revertDuringBalance"].contains(mode), method == "eth_getBalance" {
                headerReadTags.append(params[1].string ?? "")
                if mode != "firstHeaderMissing" || headerReadTags.count == 1 {
                    let message = mode == "revertDuringBalance" ? "execution reverted" : "header not found"
                    return .object(["jsonrpc":.string("2.0"), "id":call["id"], "error":.object(["code":.number("-32000"), "message":.string(message)])])
                }
            }
            if (mode=="unfinalizedUnavailable" && method=="eth_getBlockByNumber" && params[0].string=="finalized") || (mode=="rpcError" && method != "eth_chainId") || (mode=="missingMethod" && method=="linea_estimateGas" && request.url?.host=="blockdaemon.example") {
                return .object(["jsonrpc":.string("2.0"),"id":call["id"],"error":.object(["code":.number(mode=="missingMethod" ? "-32601":"-32000"),"message":.string("execution reverted")])])
            }
            return .object(["jsonrpc":.string("2.0"),"id":mode=="duplicateID" ? .number("0"):call["id"],"result":result])
        }
        return (try JSONEncoder().encode((payload.array == nil ? rows[0] : SolanaJSON.array(rows.reversed()))),200)
    }
}

@MainActor final class EVMSendRPCRegressionTests:XCTestCase {
    let key=Data(repeating:1,count:32)
    func quote(_ transport:EVMSendFixtureTransport,token:Bool=false,max:Bool=false,reservations:[EVMSendReservation]=[]) async throws -> (EVMSendClient,EVMSendPlan) {
        let client=try EVMSendClient(network:transport.network,endpoints:[URL(string:"https://blockdaemon.example")!,URL(string:"https://fallback.example")!],transport:transport)
        let p=try await client.quote(sender:EVMSendCrypto.address(privateKey:key),recipient:EVMSendCrypto.address(privateKey:Data(repeating:2,count:32)),reference:token ? "0x"+String(repeating:"3",count:40):"native",decimals:token ? 6:18,amount:token ? "123":"1000000000000000000",maximum:max,reservations:reservations)
        return (client,p)
    }
    func testEveryNetworkFreshNativeAndTokenSubmitSkipsRecovery() async throws {
        for network in EVMSendNetwork.allCases {
            for token in [false,true] {
                let t=EVMSendFixtureTransport(network:network), (c,p)=try await quote(t,token:token),s=try EVMSendCrypto.sign(p,privateKey:key)
                await t.configure(p,s);let before=await t.methods.count
                let receipt=try await c.submit(s,plan:p,reconcileFirst:false)
                XCTAssertEqual(receipt.outcome,.accepted)
                let calls=await t.methods;XCTAssertEqual(Array(calls.dropFirst(before)),["eth_chainId","eth_sendRawTransaction"],network.rawValue)
            }
        }
    }
    func testEverySupportedNetworkNativeTokenAndMax() async throws {
        for network in EVMSendNetwork.allCases {
            for token in [false,true] {
                let (_,p)=try await quote(EVMSendFixtureTransport(network:network),token:token,max:true)
                XCTAssertEqual(p.network,network)
                XCTAssertEqual(p.remaining,"0")
                let signed=try EVMSendCrypto.sign(p,privateKey:key)
                try EVMSendCrypto.verify(signed,plan:p)
                XCTAssertEqual(p.extraFee>0,network.oracle != nil)
            }
        }
    }
    func testLegacyAndL2FeeReceipts() async throws {
        for (network,mode) in [(EVMSendNetwork.telos,"legacy"),(.optimism,"normal"),(.base,"normal"),(.scroll,"normal"),(.linea,"normal")] {
            let (_,p)=try await quote(EVMSendFixtureTransport(mode,network:network),max:true)
            XCTAssertEqual(p.legacy,mode=="legacy")
            let signed=try EVMSendCrypto.sign(p,privateKey:key),transport=EVMSendFixtureTransport("confirmed",network:network)
            await transport.configure(p,signed)
            let receipt=try await EVMSendClient(network:network,endpoints:[URL(string:"https://test.example")!],transport:transport).status(signed,plan:p)
            XCTAssertEqual(receipt.outcome,.confirmed)
            XCTAssertEqual(receipt.fee,420_000_000_000_000+(network.opStack ? 2000:network.oracle == nil ? 0:1000))
            if network == .linea { XCTAssertEqual(p.maxPriorityFeePerGas,2_000_000_000) }
        }
    }
    func testQuoteMaxAndPreflightUseNativeGasReserve() async throws {
        let (client,p)=try await quote(EVMSendFixtureTransport(),max:true)
        XCTAssertEqual(try EVMSendAmount.add(p.amount,String(p.fee)),p.nativeBalance)
        XCTAssertEqual(p.decimals,18);XCTAssertEqual(p.maxFeePerGas,41000000000)
        try await client.preflight(p)
        let (_,t)=try await quote(EVMSendFixtureTransport(),token:true,max:true)
        XCTAssertEqual(t.amount,"1000000");XCTAssertEqual(t.remaining,"0");XCTAssertGreaterThan(t.fee,0)
    }
    func testMissingHeaderRetriesOnlyTheSamePinnedRead() async throws {
        let sender = try EVMSendCrypto.address(privateKey: key)
        let endpoint = URL(string: "https://fixture.example")!
        for network in [EVMSendNetwork.polygon, .base] {
            let fixture = EVMSendFixtureTransport("firstHeaderMissing", network: network)
            let client = try EVMSendClient(network: network, endpoints: [endpoint], transport: fixture)
            let amount = try await client.balance(owner: sender, reference: "native", tag: .string("0x65"))
            XCTAssertEqual(amount, "1000000000000000000000")
            let tags = await fixture.headerReadTags
            XCTAssertEqual(tags, ["0x65", "0x65"])
        }
        for (mode, tag, attempts) in [("headerMissing", "0x65", 3), ("headerMissing", "latest", 1), ("revertDuringBalance", "0x65", 1)] {
            let fixture = EVMSendFixtureTransport(mode, network: .polygon)
            let client = try EVMSendClient(network: .polygon, endpoints: [endpoint], transport: fixture)
            do {
                _ = try await client.balance(owner: sender, reference: "native", tag: .string(tag))
                XCTFail("An unavailable balance became spendable")
            } catch EVMSendError.rpc(-32000) {}
            let tags = await fixture.headerReadTags
            XCTAssertEqual(tags, Array(repeating: tag, count: attempts))
        }
    }

    func testSwapUsesCurrentMarketPriceWithinAbsoluteFeeLimit() async throws {
        let sender = try EVMSendCrypto.address(privateKey: key)
        let router = "0x" + String(repeating: "2", count: 40)
        for network in [EVMSendNetwork.polygon, .optimism] {
            let fixture = EVMSendFixtureTransport("swapFeeHeadroom", network: network, gasEstimate: 2_000_000)
            let endpoint = URL(string: "https://fixture.example")!
            let client = try EVMSendClient(network: network, endpoints: [endpoint], transport: fixture)
            let fields = ["from": sender, "to": router, "value": "0x1", "data": "0x12345678"]
            func request(_ fields: [String: String]) throws -> WalletConnectEVMRequest {
                try WalletConnectEVMRequest(params: JSONEncoder().encode([fields]), account: sender, chainID: network.chainID)
            }
            let call = try request(fields)
            let plan = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                                              amount: "1", request: call, walletSwap: true)
            XCTAssertEqual(plan.gasLimit, 2_401_000)
            XCTAssertEqual(plan.maxPriorityFeePerGas, 20_000_000_000)
            XCTAssertGreaterThanOrEqual(plan.maxFeePerGas, 320_000_000_000)
            XCTAssertLessThan(plan.maxFeePerGas, 620_000_000_000)
            XCTAssertLessThanOrEqual(plan.fee, EVMSendPlan.maximumFee)
            XCTAssertEqual(plan.extraFee > 0, network.oracle != nil)
            try await client.preflight(plan)

            var explicit = fields
            explicit["maxFeePerGas"] = "0x" + String(620_000_000_000, radix: 16)
            explicit["maxPriorityFeePerGas"] = "0x" + String(20_000_000_000, radix: 16)
            for (quote, walletSwap) in [(call, false), (try request(explicit), true)] {
                do {
                    _ = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                                               amount: "1", request: quote, walletSwap: walletSwap)
                    XCTFail("Changed a fee outside Oath's swap pricing")
                } catch EVMSendFeeFailure.feeLimitExceeded {}
            }
            let expensive = EVMSendFixtureTransport("swapFeeHeadroom", network: network, gasEstimate: 4_000_000)
            let overBudget = try EVMSendClient(network: network, endpoints: [endpoint], transport: expensive)
            do {
                _ = try await overBudget.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                                               amount: "1", request: call, walletSwap: true)
                XCTFail("Accepted a current market price above the signing limit")
            } catch EVMSendFeeFailure.feeLimitExceeded {}
        }
    }

    func testLegacySwapReservesMeasuredGasAndCapsOnlyWalletHeadroom() async throws {
        let network = EVMSendNetwork.telos
        let sender = try EVMSendCrypto.address(privateKey: key)
        let router = "0x" + String(repeating: "2", count: 40)
        let fields = ["from": sender, "to": router, "value": "0x1", "data": "0x12345678"]
        func quote(estimate: UInt64, fields: [String: String]) async throws -> EVMSendPlan {
            let fixture = EVMSendFixtureTransport("legacySwapHeadroom", network: network, gasEstimate: estimate)
            let client = try EVMSendClient(network: network, endpoints: [URL(string: "https://fixture.example")!], transport: fixture)
            let call = try WalletConnectEVMRequest(params: JSONEncoder().encode([fields]), account: sender, chainID: network.chainID)
            return try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                                          amount: "1", request: call, walletSwap: true)
        }
        let plan = try await quote(estimate: 182_661, fields: fields)
        XCTAssertEqual(plan.gasLimit, EVMSendPlan.maximumFee / 5_254_371_152_317)
        XCTAssertGreaterThanOrEqual(plan.gasLimit, 182_661)
        XCTAssertLessThanOrEqual(plan.fee, EVMSendPlan.maximumFee)
        var explicit = fields
        explicit["gas"] = "0x" + String(220_000, radix: 16)
        for (estimate, request) in [(182_661, explicit), (890_527, fields)] {
            do {
                _ = try await quote(estimate: UInt64(estimate), fields: request)
                XCTFail("Accepted gas above the signing limit")
            } catch EVMSendFeeFailure.feeLimitExceeded {}
        }
    }

    func testSmallSwapBalanceDistinguishesInputReserveFromMissingGasOnEveryMainnet() async throws {
        let sender = try EVMSendCrypto.address(privateKey: key)
        let router = "0x" + String(repeating: "2", count: 40)
        let balance = "3406180982890000"
        for network in EVMSendNetwork.allCases where !network.isTestnet {
            let fixture = EVMSendFixtureTransport(network: network, nativeBalance: balance)
            let client = try EVMSendClient(network: network, endpoints: [URL(string: "https://fixture.example")!], transport: fixture)
            func call(_ amount: String) throws -> WalletConnectEVMRequest {
                let body = [["from": sender, "to": router, "value": try EVMSendAmount.hex(amount), "data": "0x12345678"]]
                return try WalletConnectEVMRequest(params: JSONEncoder().encode(body), account: sender, chainID: network.chainID)
            }
            do {
                _ = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                    amount: balance, request: call(balance), walletSwap: true)
                XCTFail("Full balance was allowed to consume its fee on " + network.rawValue)
            } catch let shortfall as EVMSwapFeeShortfall {
                let reduced = try EVMSendAmount.subtract(balance, String(shortfall.fee))
                XCTAssertNotEqual(reduced, "0", network.rawValue)
                let plan = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                    amount: reduced, request: call(reduced), walletSwap: true)
                XCTAssertEqual(try EVMSendAmount.add(plan.value, String(plan.fee)), balance, network.rawValue)
                XCTAssertEqual(plan.extraFee > 0, network.oracle != nil, network.rawValue)
                // The provider's reserve can exceed this small balance even though
                // the transaction's simulated, buffered envelope fits exactly.
                if network == .ethereum {
                    XCTAssertTrue(EVMSendAmount.less(balance, String(try plan.swapFeeBudget(quotedGasLimit: 1_000_000))))
                    XCTAssertEqual(reduced, "2545180982890000")
                }
                try await client.preflight(plan)
                for unfunded in [shortfall.fee - 1, shortfall.fee] {
                    await fixture.fund(String(unfunded))
                    do {
                        _ = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                            amount: "1", request: call("1"), walletSwap: true)
                        XCTFail("No positive input fits after gas on " + network.rawValue)
                    } catch SendFeeFundingError.insufficientNativeBalance {}
                }
            }
            let counts = await fixture.counts()
            XCTAssertEqual(counts.1, 0)
        }
    }

    func testPayableSwapMaxRequotesTheRealValueOnEveryMainnet() async throws {
        let sender = try EVMSendCrypto.address(privateKey: key)
        let router = "0x" + String(repeating: "2", count: 40)
        let balance = "10000000000000000000"
        for network in EVMSendNetwork.allCases where !network.isTestnet {
            let fixture = EVMSendFixtureTransport(network: network, nativeBalance: balance)
            let client = try EVMSendClient(network: network, endpoints: [URL(string: "https://fixture.example")!], transport: fixture)
            let funds = try await client.swapBalances(sender: sender, reference: "native", decimals: 18, reservations: [])
            XCTAssertEqual(funds.native, balance, network.rawValue)
            XCTAssertEqual(funds.asset, balance, network.rawValue)
            func call(_ amount: String) throws -> WalletConnectEVMRequest {
                let payload = [["from": sender, "to": router, "value": try EVMSendAmount.hex(amount), "data": "0x12345678"]]
                return try WalletConnectEVMRequest(params: JSONEncoder().encode(payload), account: sender, chainID: network.chainID)
            }
            do {
                _ = try await client.quote(sender: sender, recipient: router, reference: "native", decimals: 18,
                    amount: balance, request: call(balance), measureSwapFee: true)
                XCTFail("Full balance left no gas on " + network.rawValue)
            } catch let measured as EVMSwapFeeShortfall {
                let amount = try EVMSendAmount.subtract(balance, String(measured.fee))
                let final = try await client.quote(sender: sender, recipient: router, reference: "native",
                    decimals: 18, amount: amount, request: call(amount), measureSwapFee: true)
                XCTAssertEqual(final.value, amount, network.rawValue)
                XCTAssertEqual(try EVMSendAmount.add(amount, String(final.fee)), balance, network.rawValue)
                XCTAssertEqual(final.extraFee > 0, network.oracle != nil, network.rawValue)
                XCTAssertEqual(try final.swapFeeBudget(quotedGasLimit: nil), final.fee)
                let quotedLimit = min(final.gasLimit + 15_000, network.maximumGas)
                XCTAssertEqual(try final.swapFeeBudget(quotedGasLimit: quotedLimit), quotedLimit * final.maxFeePerGas + final.extraFee)
                let next = try await client.deferredSwapFee(call(amount), gasLimit: final.gasLimit, after: final, nonceOffset: 1)
                XCTAssertEqual(next, final.fee, network.rawValue)
                if network == .celo {
                    let reserved = try await client.deferredSwapFee(nil, gasLimit: quotedLimit, after: final, nonceOffset: 1)
                    XCTAssertEqual(reserved, try final.swapFeeBudget(quotedGasLimit: quotedLimit))
                } else {
                    do {
                        _ = try await client.deferredSwapFee(nil, gasLimit: quotedLimit, after: final, nonceOffset: 1)
                        XCTFail("Accepted an unbuilt swap on " + network.rawValue)
                    } catch EVMSendFeeFailure.invalidEstimate { }
                }
            }
            let counts = await fixture.counts()
            XCTAssertEqual(counts.1, 0)
        }
    }
    func testWrongChainMismatchedIDsPendingNonceAndFeeFailuresReject() async throws {
        for mode in ["wrongChain","duplicateID","empty","expensive","gasOverflow","rpcError"] {
            do { _ = try await quote(EVMSendFixtureTransport(mode));XCTFail(mode) } catch {}
        }
        for mode in ["decimals","falseToken"] {
            do { _ = try await quote(EVMSendFixtureTransport(mode),token:true);XCTFail(mode) } catch {}
        }
    }
    func testIndependentFallbackIsChainChecked() async throws {
        let transport=EVMSendFixtureTransport("fallback")
        _ = try await quote(transport)
        let hosts=await transport.hosts, methods=await transport.methods
        XCTAssertEqual(hosts.first,"blockdaemon.example")
        XCTAssertTrue(hosts.dropFirst().allSatisfy { $0 == "fallback.example" }, "Continue quote reads on the healthy provider")
        XCTAssertEqual(methods.filter { $0 == "eth_chainId" }.count, hosts.count-1, "Every successful fallback request must verify its chain")
    }
    func testUnsupportedLineaMethodUsesChainVerifiedProviderFallback() async throws {
        let (client,plan)=try await quote(EVMSendFixtureTransport("missingMethod",network:.linea))
        XCTAssertEqual(plan.maxPriorityFeePerGas,2_000_000_000)
        try await client.preflight(plan)
    }
    func testNegativeRPCRejectionIsPreservedWithoutProviderRetry() async throws {
        let transport=EVMSendFixtureTransport("rpcError")
        do { _ = try await quote(transport);XCTFail("Expected execution rejection") }
        catch { XCTAssertEqual(error as? EVMSendError,.rpc(-32000)) }
        let counts=await transport.counts();XCTAssertEqual(counts.0,1)
    }
    func testPendingPredecessorAllowsAnotherNativeAndTokenSend() async throws {
        for network in EVMSendNetwork.allCases {
            for token in [false,true] {
                let (client,next)=try await quote(EVMSendFixtureTransport("pending",network:network),token:token)
                XCTAssertEqual(next.nonce, network.isHyperEVM ? 7 : 8, network.rawValue)
                try await client.preflight(next)
            }
        }
    }

    func testLocalCommitmentsReserveNextNonceTokenAmountAndMaximumGasAcrossNetworks() async throws {
        for network in EVMSendNetwork.allCases {
            for token in [false,true] {
                let (_,first)=try await quote(EVMSendFixtureTransport(network:network),token:token)
                let reservation=try EVMSendReservation(plan:first,hash:EVMSendCrypto.sign(first,privateKey:key).hash)
                // Provider has not seen our first broadcast yet. The durable
                // journal must still prevent reusing its nonce or its funds.
                let (client,next)=try await quote(EVMSendFixtureTransport(network:network),token:token,max:true,reservations:[reservation])
                XCTAssertEqual(next.nonce,8,network.rawValue)
                XCTAssertEqual(next.nativeBalance,try EVMSendAmount.subtract(first.nativeBalance,reservation.nativeCost))
                XCTAssertEqual(next.assetBalance,try EVMSendAmount.subtract(first.assetBalance,token ? first.amount:reservation.nativeCost))
                XCTAssertEqual(next.remaining,"0")
                try await client.preflight(next)
            }
        }
    }

    func testObservedPendingBalanceIsNotDoubleSubtractedAndIncomingFundsAreNotAdvanced() async throws {
        let (_,first)=try await quote(EVMSendFixtureTransport(network:.ethereum),token:true)
        let row=try EVMSendReservation(plan:first,hash:EVMSendCrypto.sign(first,privateKey:key).hash)
        let native=try EVMSendAmount.subtract(first.nativeBalance,row.nativeCost)
        let asset=try EVMSendAmount.subtract(first.assetBalance,row.amount)
        let t=EVMSendFixtureTransport(network:.ethereum)
        await t.pending(native:native,token:asset)
        let (client,next)=try await quote(t,token:true,max:true,reservations:[row])
        XCTAssertEqual(next.assetBalance,asset);XCTAssertEqual(next.nativeBalance,native)
        try await client.preflight(next)
        await t.pending(native:first.nativeBalance,token:"2000000")
        let (_,incoming)=try await quote(t,token:true,max:true,reservations:[row])
        XCTAssertEqual(incoming.amount,asset,"Unconfirmed incoming value must not finance another send")
    }

    func testPreflightRechecksReservationsAndRejectsStaleNonceOrNewlySpentFunds() async throws {
        let t=EVMSendFixtureTransport(network:.ethereum)
        let (_,first)=try await quote(t,token:true)
        let row=try EVMSendReservation(plan:first,hash:EVMSendCrypto.sign(first,privateKey:key).hash)
        let (client,next)=try await quote(t,token:true,reservations:[row])
        await t.pending(nonce:9)
        do { try await client.preflight(next);XCTFail("Another transaction already occupies reviewed nonce") }
        catch { XCTAssertEqual(error as? EVMSendError,.changed) }
        await t.pending(nonce:8,token:"100")
        do { try await client.preflight(next);XCTFail("Token funds spent since review") }
        catch { XCTAssertEqual(error as? EVMSendError,.insufficientFunds) }
        await t.pending(latest:6,nonce:8)
        do { try await client.preflight(next);XCTFail("Reorg requires a new quote") }
        catch { XCTAssertEqual(error as? EVMSendError,.changed) }
        await t.pending(latest:8,nonce:8)
        try await client.preflight(next) // Predecessor mined while approval was open.
        let (_,mined)=try await quote(t,token:true,reservations:[row])
        XCTAssertEqual(mined.assetBalance,first.assetBalance,"Mined amounts are already reflected by RPC")
        XCTAssertEqual(mined.pendingState?.reservations.count,0)
    }

    func testReservationIdentityDuplicatesAndNonceGapsAreRejected() async throws {
        let (_,p)=try await quote(EVMSendFixtureTransport(network:.ethereum))
        let row=try EVMSendReservation(plan:p,hash:EVMSendCrypto.sign(p,privateKey:key).hash)
        for (network,rows,latest,pending) in [(EVMSendNetwork.base,[row],7,7),(.ethereum,[row,row],7,7),(.ethereum,[row],6,6)] {
            let t=EVMSendFixtureTransport(network:network);await t.pending(latest:UInt64(latest),nonce:UInt64(pending))
            do { _ = try await quote(t,reservations:rows);XCTFail("Invalid pending commitment") }
            catch { XCTAssertEqual(error as? EVMSendError,.changed) }
        }
    }

    func testNativeTokenAliasesReserveTheSharedGasBalance() async throws {
        for (network, token, expected) in [(EVMSendNetwork.celo, try XCTUnwrap(IndexedEVMChain.celo.nativeERC20), "123"),
                                          (.arc, ArcIdentity.usdc, "123000000000000")] {
            let (_, p) = try await quote(EVMSendFixtureTransport(network: network))
            let plan = EVMSendPlan(network: network, sender: p.sender, recipient: p.recipient, reference: "native",
                decimals: 18, requestedAmount: "0", amount: "0", assetBalance: p.nativeBalance, nativeBalance: p.nativeBalance,
                nonce: p.nonce, gasLimit: 50000, maxFeePerGas: p.maxFeePerGas, maxPriorityFeePerGas: p.maxPriorityFeePerGas,
                blockHeight: p.blockHeight, call: try EVMContractCall(hex: "0x12345678"),
                swapSpend: .token(reference: token, amount: "123"))
            let row = try EVMSendReservation(plan: plan, hash: "0x" + String(repeating: "a", count: 64))
            XCTAssertEqual(row.nativeCost, try EVMSendAmount.add(String(plan.fee), expected))
            let state = EVMSendPendingState(confirmedNonce: p.nonce, reservations: [row])
            let funds = try state.balances(native: row.nativeCost, asset: "123456", reference: token, confirmed: p.nonce)
            XCTAssertEqual(funds.native, "0")
            XCTAssertEqual(funds.asset, "0")
        }
    }

    func testReviewedSwapsQueueWhenPendingRPCStillShowsLatestOnEveryMainnet() async throws {
        for network in EVMSendNetwork.allCases where !network.isTestnet {
            let transport = EVMSendFixtureTransport(network: network)
            let (client, first) = try await quote(transport, token: true)
            let approval = "0x095ea7b3" + String(repeating: "0", count: 24) + String(first.recipient.dropFirst(2))
                + String(repeating: "0", count: 62) + "7b"
            let token = first.reference
            var rows = [EVMSendReservation]()
            // The signing adapter sees an ERC-20 swap as a native call carrying
            // zero value. Only the reviewed token commitment carries the input.
            for (index, spend) in [EVMSwapSpend.approval, .token(reference: token, amount: "123"), .native].enumerated() {
                let value = spend == .native ? "1" : "0"
                let raw = [["from": first.sender, "to": first.recipient, "value": "0x" + value,
                            "data": index == 0 ? approval : "0x12345678"]]
                let request = try WalletConnectEVMRequest(params: JSONEncoder().encode(raw), account: first.sender, chainID: network.chainID)
                let plan = try await client.quote(sender: first.sender, recipient: first.recipient, reference: "native",
                    decimals: 18, amount: value, request: request, reservations: rows, walletSwap: true, swapSpend: spend)
                XCTAssertEqual(plan.nonce, 7 + UInt64(index), network.rawValue)
                try await client.preflight(plan)
                let restored = try JSONDecoder().decode(EVMSendPlan.self, from: JSONEncoder().encode(plan))
                rows.append(try EVMSendReservation(plan: restored, hash: "0x" + String(repeating: String(index + 1), count: 64)))
            }
            let funds = try await client.swapBalances(sender: first.sender, reference: token, decimals: 6, reservations: rows)
            XCTAssertEqual(funds.asset, "999877", network.rawValue)
            let raw = [["from": first.sender, "to": first.recipient, "value": "0x0", "data": "0x12345678"]]
            let request = try WalletConnectEVMRequest(params: JSONEncoder().encode(raw), account: first.sender, chainID: network.chainID)
            do {
                _ = try await client.quote(sender: first.sender, recipient: first.recipient, reference: "native",
                    decimals: 18, amount: "0", request: request, reservations: rows, walletSwap: true,
                    swapSpend: .token(reference: token, amount: "999878"))
                XCTFail("Second swap spent reserved tokens on \(network.rawValue)")
            } catch { XCTAssertEqual(error as? EVMSendError, .insufficientFunds) }
            XCTAssertEqual(funds.native, try rows.reduce(first.nativeBalance) { try EVMSendAmount.subtract($0, $1.nativeCost) })
            let (_, next) = try await quote(transport, token: true, max: true, reservations: rows)
            XCTAssertEqual(next.amount, funds.asset)
            XCTAssertEqual(next.nonce, 10)
            try await client.preflight(next)
        }
    }

    func testContractEffectsRequirePendingVisibilityAndDelegationReservesTwoNonces() async throws {
        let (_,p)=try await quote(EVMSendFixtureTransport(network:.ethereum))
        let hash="0x"+String(repeating:"a",count:64)
        let contract=EVMSendPlan(network:p.network,sender:p.sender,recipient:p.recipient,reference:"native",decimals:18,
            requestedAmount:"0",amount:"0",assetBalance:p.nativeBalance,nativeBalance:p.nativeBalance,nonce:p.nonce,
            gasLimit:50000,maxFeePerGas:p.maxFeePerGas,maxPriorityFeePerGas:p.maxPriorityFeePerGas,blockHeight:p.blockHeight,call:try EVMContractCall(hex:"0x12345678"))
        let row=try EVMSendReservation(plan:contract,hash:hash)
        let t=EVMSendFixtureTransport(network:.ethereum)
        do { _ = try await quote(t,token:true,reservations:[row]);XCTFail("Opaque unobserved effects cannot be skipped") }
        catch { XCTAssertEqual(error as? EVMSendError,.busy) }
        await t.pending()
        let (client,visible)=try await quote(t,token:true,reservations:[row])
        XCTAssertEqual(visible.nonce,8);try await client.preflight(visible)

        let removal=EVMPermissionRemoval(kind:.delegation,contract:p.sender,spender:p.recipient,expected:p.recipient)
        let delegation=EVMSendPlan(network:p.network,sender:p.sender,recipient:p.sender,reference:"native",decimals:18,
            requestedAmount:"0",amount:"0",assetBalance:p.nativeBalance,nativeBalance:p.nativeBalance,nonce:7,
            gasLimit:50000,maxFeePerGas:p.maxFeePerGas,maxPriorityFeePerGas:p.maxPriorityFeePerGas,blockHeight:p.blockHeight,removal:removal)
        let clear=try EVMSendReservation(plan:delegation,hash:hash)
        XCTAssertEqual(clear.lastNonce,8)
        let (nextClient,next)=try await quote(EVMSendFixtureTransport(network:.ethereum),reservations:[clear])
        XCTAssertEqual(next.nonce,9);try await nextClient.preflight(next)
    }

    func testReceiptConfirmationFailureAndTampering() async throws {
        for mode in ["confirmed","failed","tampered","replaced","cancelled"] {
            let (_,p)=try await quote(EVMSendFixtureTransport())
            let signed=try EVMSendCrypto.sign(p,privateKey:key),transport=EVMSendFixtureTransport(mode)
            await transport.configure(p,signed)
            let client=try EVMSendClient(network:transport.network,endpoints:[URL(string:"https://blockdaemon.example")!,URL(string:"https://fallback.example")!],transport:transport)
            if mode=="tampered" { do { _ = try await client.status(signed,plan:p);XCTFail() } catch {};continue }
            let result=try await client.status(signed,plan:p)
            XCTAssertEqual(result.outcome.rawValue,mode)
            let replay=try await client.submit(signed,plan:p);XCTAssertEqual(replay.outcome,result.outcome)
            let counts=await transport.counts();XCTAssertEqual(counts.1,0)
        }
    }
    func testTokenExecutionAndDeliveredAmountAreIndependent() async throws {
        for mode in ["confirmed","partialToken","missingToken","failed"] {
            let (_,p)=try await quote(EVMSendFixtureTransport(),token:true)
            let signed=try EVMSendCrypto.sign(p,privateKey:key),transport=EVMSendFixtureTransport(mode)
            await transport.configure(p,signed)
            let receipt=try await EVMSendClient(network:.arbitrum,endpoints:[URL(string:"https://test.example")!],transport:transport).status(signed,plan:p)
            XCTAssertEqual(receipt.outcome,mode == "failed" ? .failed:.confirmed)
            let expected:String? = switch mode { case "failed":nil;case "partialToken":"122";case "missingToken":"0";default:p.amount }
            XCTAssertEqual(receipt.deliveredAmount,expected)
        }
    }
    func testEveryEVMNetworkExposesVerifiedInclusionBeforeFinality() async throws {
        for network in EVMSendNetwork.allCases where network.finalityTag != "latest" {
            for token in [false, true] {
                let (_,p)=try await quote(EVMSendFixtureTransport(network:network),token:token)
                let signed=try EVMSendCrypto.sign(p,privateKey:key)
                for mode in ["unfinalized", "unfinalizedFailed", "unfinalizedUnavailable"] {
                    let transport=EVMSendFixtureTransport(mode,network:network)
                    await transport.configure(p,signed)
                    let client=try EVMSendClient(network:network,endpoints:[URL(string:"https://test.example")!],transport:transport)
                    let receipt=try await client.status(signed,plan:p)
                    XCTAssertEqual(receipt.outcome,.accepted,network.rawValue)
                    XCTAssertNil(receipt.fee,"The durable journal must still wait for finality")
                    let inclusion=try XCTUnwrap(receipt.inclusion,network.rawValue)
                    XCTAssertEqual(inclusion.succeeded,mode != "unfinalizedFailed")
                    XCTAssertEqual(inclusion.height,101)
                    XCTAssertEqual(inclusion.deliveredAmount,mode != "unfinalizedFailed" && token ? p.amount:nil)
                }
            }
        }
    }
    func testPreconfirmationAndMalformedReceiptCannotDisplayConfirmation() async throws {
        let (_,p)=try await quote(EVMSendFixtureTransport(network:.base),token:true)
        let signed=try EVMSendCrypto.sign(p,privateKey:key)
        for mode in ["unsealed", "reorged", "unfinalizedMalformed", "tampered"] {
            let transport=EVMSendFixtureTransport(mode,network:.base);await transport.configure(p,signed)
            let client=try EVMSendClient(network:.base,endpoints:[URL(string:"https://test.example")!],transport:transport)
            do {
                let receipt=try await client.status(signed,plan:p)
                XCTAssertTrue(["unsealed", "reorged"].contains(mode))
                XCTAssertEqual(receipt.outcome,.accepted);XCTAssertNil(receipt.inclusion)
            } catch { XCTAssertFalse(["unsealed", "reorged"].contains(mode)) }
        }
    }
    func testProviderMessagesUseSharedPrivacyFilter() throws {
        let account="0x"+String(repeating:"d",count:40),credential=String(repeating:"abcdef",count:12)
        let event=DiagnosticEvent(error:DiagnosticFailure("execution reverted for \(account) at https://rpc.ankr.com/arbitrum/\(credential)"),
            component:"evm_send",operation:"rpc_response",context:["chain":"arbitrum","rpc_code":"-32000"],sessionID:UUID())
        let encoded=String(decoding:try JSONEncoder().encode(event),as:UTF8.self)
        XCTAssertFalse(encoded.contains(account));XCTAssertFalse(encoded.contains(credential))
        XCTAssertEqual(event.context["chain"],"arbitrum");XCTAssertEqual(event.context["rpc_code"],"-32000")
        XCTAssertTrue(event.error.message.contains("execution reverted"))
    }
    func testUnknownAndBroadcastAcceptanceRemainNonterminal() async throws {
        let transport=EVMSendFixtureTransport(),(client,p)=try await quote(transport)
        let signed=try EVMSendCrypto.sign(p,privateKey:key);await transport.configure(p,signed)
        let unknown=try await client.status(signed,plan:p);XCTAssertEqual(unknown.outcome,.unknown)
        let accepted=try await client.submit(signed,plan:p);XCTAssertEqual(accepted.outcome,.accepted)
        XCTAssertNil(accepted.fee);XCTAssertNil(accepted.height);XCTAssertNil(accepted.inclusion)
    }
}
