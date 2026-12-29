import Foundation
import OathAnkr

/// Unsigned checks only. No wallet, credentials or broadcast endpoints.
enum CheckThorchainSwap {
    static let owner = "0x" + String(repeating: "1", count: 40)
    static let recipient = "0x" + String(repeating: "2", count: 40)
    static let vault = "0x" + String(repeating: "3", count: 40)
    static let router = "0x00dc6100103bc402d490aee3f9a5560cbd91f1d4"
    static let usdc = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"

    static func asset(_ id: UInt64, _ chain: OathImportChain, _ symbol: String, token: String? = nil, decimals: Int = 18) -> OathSwapAsset {
        let native = OathLiFiToken(chainId: id, address: EVMPermissionRemoval.zero, symbol: chain.shortName, name: chain.name,
                                   decimals: 18, logoURI: nil, verificationStatus: nil)
        return .init(network: .init(id: id, chain: chain, family: "EVM", nativeToken: native),
                     token: .init(chainId: id, address: token ?? native.address, symbol: symbol, name: symbol,
                                  decimals: decimals, logoURI: nil, verificationStatus: nil), walletReference: token ?? "native")
    }

    struct Fixture: AnkrTransport {
        var problem = ""
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard let url = request.url, request.httpMethod == "GET" else { fatalError("Unexpected write") }
            let result: String
            if url.path.contains("/tx/status/") { return (Data(), 404) }
            switch url.lastPathComponent {
            case "pools":
                result = """
                [{"asset":"BASE.ETH","status":"Available","trading_halted":false},
                 {"asset":"BASE.USDC-\(usdc.uppercased())","decimals":6,"status":"Available","trading_halted":false},
                 {"asset":"BSC.BNB","status":"Available","trading_halted":false}]
                """
            case "inbound_addresses":
                result = """
                [{"chain":"BASE","router":"\(problem == "router" ? owner : router)","address":"\(vault)","dust_threshold":"1000","halted":false,"global_trading_paused":false,"chain_trading_paused":false},
                 {"chain":"BSC","new_swaps_paused":\(problem == "new-chain"),"halted":\(problem == "halted"),"global_trading_paused":false,"chain_trading_paused":false}]
                """
            case "mimir":
                result = #"{"HALTTRADING":0,"HALTSIGNING":0,"HALTNEWSWAPS":\#(problem == "new-global" ? 1 : 0),"HALTSIGNINGBASE":\#(problem == "signing" ? 1 : 0)}"#
            case "asgard":
                result = """
                [{"type":"AsgardVault","status":"\(problem == "retired" ? "RetiringVault" : "ActiveVault")","addresses":[{"chain":"BASE","address":"\(vault)"}],"routers":[{"chain":"BASE","router":"\(router)"}]}]
                """
            case "swap":
                if problem == "simulation" { return (Data(), 400) }
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                let token = query["from_asset"] == "BASE.USDC-" + usdc.uppercased()
                precondition(query["amount"] == (token ? "10000000000" : "5000000"))
                precondition(query["to_asset"] == "BSC.BNB" && query["destination"] == recipient)
                precondition(query["liquidity_tolerance_bps"] == "50" && query["streaming_quantity"] == "1")
                let expiry = Int(Date.now.timeIntervalSince1970) + (problem == "stale" ? -1 : 600)
                let memo = "=:s:\(problem == "owner" ? owner : recipient):\(problem == "floor" ? 1 : 9950000)" + (problem == "affiliate" ? ":fee:100" : "")
                result = """
                {"inbound_address":"\(problem == "vault" ? owner : vault)","router":"\(router)","memo":"\(memo)",
                 "expiry":\(expiry),"recommended_gas_rate":"150","gas_rate_units":"mwei","recommended_min_amount_in":"25000",
                 "expected_amount_out":"10000000","total_swap_seconds":8,"fees":{"asset":"BSC.BNB","liquidity":"100","outbound":"200","affiliate":"0"}}
                """
            default: fatalError("Unexpected endpoint")
            }
            return (Data(result.utf8), 200)
        }
    }

    /// Opt-in replay of public THORNode responses. Keep original timestamps and never sign.
    struct Replay: AnkrTransport {
        let directory: URL
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard let url = request.url, request.httpMethod == "GET" else { fatalError("Unexpected write") }
            var file = url.lastPathComponent
            if file == "asgard" { file = "vaults_asgard" }
            if file == "swap" {
                let source = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "from_asset" }!.value!
                file = String(source.prefix(while: { $0 != "-" })) + ".json"
            }
            return (try Data(contentsOf: directory.appendingPathComponent(file)), 200)
        }
    }

    static func run() async throws {
        let base = asset(8453, .base, "ETH"), bnb = asset(56, .bnb, "BNB")
        let token = asset(8453, .base, "USDC", token: usdc, decimals: 6)
        func intent(_ source: OathSwapAsset, _ destination: OathSwapAsset, _ input: String) -> OathLiFiIntent {
            .init(source: source, destination: destination, sender: owner, recipient: recipient, amount: input, minimum: "0")
        }
        let native = intent(base, bnb, "50000000000000000"), erc = intent(token, bnb, "100000000")
        func client(_ issue: String = "") -> ThorchainClient { .init(transport: Fixture(problem: issue)) }
        func check(_ order: OathLiFiIntent, _ quote: OathLiFiQuote) throws {
            let bound = order.withMinimum(quote.estimate.toAmountMin)
            let calls = try OathLiFiEVMTransaction(quote: quote, intent: bound)
            guard let deposit = ThorchainEVMDeposit(calls.swap) else { fatalError("Invalid deposit ABI") }
            precondition(deposit.reference == order.source.walletReference && deposit.amount == order.amount)
            precondition(deposit.sender == owner && deposit.router == calls.swap.recipient && deposit.expiry != nil)
            precondition(deposit.memoText.contains(":" + order.recipient + ":") && quote.tool == OathThorchainSwap.tool)
            precondition(quote.previewRoute().steps.first?.toolDetails.name == "THORChain")
            if order.source.isNative {
                precondition(calls.allowance == nil && calls.swap.value == order.amount)
            } else {
                precondition(calls.allowance?.recipient == order.source.walletReference && calls.swap.value == "0")
                let amount = try EVMSendAmount.hex(order.amount).dropFirst(2)
                let approval = "0x095ea7b3" + String(repeating: "0", count: 24) + calls.swap.recipient.dropFirst(2)
                precondition(calls.allowance?.call.hex == approval + String(repeating: "0", count: 64 - amount.count) + amount)
            }
            CheckSwapRoute.rejects {
                var spoofed = quote
                spoofed.thorchain = nil
                try spoofed.validate(bound)
            }
        }
        for order in [native, erc] {
            let quote = try await OathThorchainSwap.quote(order, client: client())
            try check(order, quote)
            precondition(quote.estimate.toAmount == "100000000000000000" && quote.estimate.toAmountMin == "99500000000000000")
            try await quote.thorchain!.revalidate(order, client: client())
            for issue in ["halted", "retired", "router", "signing", "new-chain", "new-global"] {
                do { try await quote.thorchain!.revalidate(order, client: client(issue)); fatalError("Accepted unsafe signing state") }
                catch is OathSwapFailure { }
            }
        }
        for issue in ["vault", "owner", "floor", "affiliate", "stale", "simulation"] {
            do { _ = try await OathThorchainSwap.quote(native, client: client(issue)); fatalError("Accepted unsafe quote") }
            catch is OathSwapFailure { } catch is ThorchainSendError { }
        }
        precondition(!OathThorchainSwap.supports(base, base))
        precondition(!OathThorchainSwap.supports(asset(1, .base, "ETH"), bnb))
        precondition(!OathThorchainSwap.supports(asset(137, .polygon, "POL"), bnb))
        for wrong in [asset(8453, .base, "USDC", token: owner, decimals: 6), asset(8453, .base, "USDC", token: usdc)] {
            do { _ = try await OathThorchainSwap.quote(intent(wrong, bnb, erc.amount), client: client()); fatalError("Accepted wrong contract or decimals") }
            catch OathSwapFailure.noRoute { }
        }
        let pending = try await client().nativeSwapStatus(hash: "0x" + String(repeating: "a", count: 64))
        precondition(pending.isNull)
        try settlement(erc)
        try payoutNetworks()
        try await nativeDirections()
        try await compareProviders()
        let pinned = OathLiFiCatalog(session: .shared, evm: [:], thorchainClient: client(), canonical: { value, _ in value })
        let approved = erc.withMinimum("99500000000000000")
        let rebuilt = try await pinned.routeStep(nil, intent: approved, tool: OathThorchainSwap.tool, originalAmount: approved.amount)
        try check(erc, rebuilt)
        do {
            _ = try await pinned.routeStep(Data(), intent: approved, tool: OathThorchainSwap.tool, originalAmount: approved.amount)
            fatalError("A remote template supplied a direct provider")
        } catch OathSwapFailure.unsupported { }
        print("Passed THORChain deposit, allowance, floor, vault, pause, identity, delivery and refund checks.")
        let samples = ProcessInfo.processInfo.environment["OATH_THORCHAIN_REPLAY"]
        if samples != nil || ProcessInfo.processInfo.environment["OATH_THORCHAIN_QUOTES"] == "1" {
            let provider = samples.map { ThorchainClient(transport: Replay(directory: URL(fileURLWithPath: $0))) } ?? ThorchainClient()
            let mode = samples == nil ? "live" : "replayed"
            let avax = asset(43114, .avalanche, "AVAX")
            let usdt = asset(56, .bnb, "USDT", token: "0x55d398326f99059ff775485246999027b3197955")
            for pair in [native, intent(token, avax, erc.amount), intent(avax, base, "10000000000000000000"), intent(bnb, usdt, "100000000000000000")] {
                let order = OathLiFiIntent(source: pair.source, destination: pair.destination, sender: owner,
                    recipient: "0x86d526d6624AbC0178cF7296cD538Ecc080A95F1", amount: pair.amount, minimum: "0")
                let quote = try await OathThorchainSwap.quote(order, client: provider)
                try check(order, quote)
                try await quote.thorchain!.revalidate(order, client: provider)
                print("Passed unsigned \(mode) THORChain \(order.source.network.chain.id) \(order.source.symbol) to \(order.destination.network.chain.id) \(order.destination.symbol).")
            }
        }
    }

    /// Exercise the production catalog with deterministic, entirely offline LI.FI responses.
    private final class Alternative: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            let zero = EVMPermissionRemoval.zero
            func token(_ id: Int) -> [String: Any] {
                ["chainId": id, "address": zero, "symbol": id == 56 ? "BNB" : "ETH", "name": "Native", "decimals": 18]
            }
            let amount = "50000000000000000"
            let terms: [String: Any] = ["fromChainId": 8453, "toChainId": 56, "fromToken": token(8453), "toToken": token(56),
                "fromAddress": owner, "toAddress": recipient, "fromAmount": amount]
            let estimate = ["fromAmount": amount, "toAmount": "90000000000000000", "toAmountMin": "89000000000000000"]
            let tx: [String: Any] = ["chainId": 8453, "from": owner, "to": vault, "value": amount, "data": "0x12345678"]
            let step: [String: Any] = ["tool": "alternative", "toolDetails": ["name": "alternative"], "action": terms,
                                      "estimate": estimate, "transactionRequest": tx]
            let body: [String: Any]
            switch url.lastPathComponent {
            case "chains":
                body = ["chains": [8453, 56].map { ["id": $0, "chainType": "EVM", "mainnet": true, "nativeToken": token($0),
                                                     "diamondAddress": vault] as [String: Any] }]
            case "routes":
                var route = terms
                route.merge(estimate) { _, value in value }
                route["steps"] = [step]
                body = ["routes": [route]]
            case "quote": body = step
            default: fatalError("Unexpected provider request")
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    static func compareProviders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Alternative.self]
        for halted in [true, false] {
            let thorchain = ThorchainClient(transport: Fixture(problem: halted ? "halted" : ""))
            let catalog = OathLiFiCatalog(session: URLSession(configuration: config), origin: URL(string: "https://comparison.example")!,
                evm: [8453: .base, 56: .bnb], thorchainClient: thorchain, canonical: { value, _ in value })
            let networks = try await catalog.networks()
            func native(_ id: UInt64) -> OathSwapAsset {
                let network = networks.first { $0.id == id }!
                return .init(network: network, token: network.nativeToken, walletReference: "native")
            }
            let order = OathLiFiIntent(source: native(8453), destination: native(56), sender: owner,
                                      recipient: recipient, amount: "50000000000000000", minimum: "0")
            let review = OathSwapReview(source: order.source, destination: order.destination, atomic: order.amount,
                accounts: .init(sender: owner, recipient: recipient))
            let route = try await catalog.route(for: review, networks: networks)
            let quote = try await catalog.executable(order)
            precondition(route?.steps.first?.toolDetails.name == (halted ? "alternative" : "THORChain"))
            precondition(quote.tool == (halted ? "alternative" : OathThorchainSwap.tool))
        }
        print("Passed THORChain bridge ranking and automatic LI.FI fallback during a halt.")
    }

    static func payoutNetworks() throws {
        typealias Asset = OathThorchainSwap.Asset
        let senderHash = String(repeating: "a", count: 64)
        let eth = Asset(network: "ethereum", id: 1, reference: "native", decimals: 18)!
        let cases: [(String, UInt64, Int, String, String, String)] = [
            ("bitcoin", 20_000_000_000_001, 8, "BTC.BTC", "b", "10000000"),
            ("solana", 1_151_111_081_099_710, 9, "SOL.SOL", "o", "100000000"),
            ("tron", 728_126_428, 6, "TRON.TRX", "tr", "100000")
        ]
        for (network, id, decimals, name, alias, amount) in cases {
            let target = Asset(network: network, id: id, reference: "native", decimals: decimals)!
            let hash = String(repeating: network == "solana" ? "1" : "b", count: 64)
            let memo = ThorchainSwapMemo("=:\(alias):\(recipient):9950000")
            precondition(memo?.asset == name)
            let json = """
            {"tx":{"id":"\(senderHash)","from_address":"\(owner)","chain":"ETH","coins":[{"asset":"ETH.ETH","amount":"100000000"}]},
             "stages":{"inbound_finalised":{"completed":true},"swap_finalised":{"completed":true}},
             "out_txs":[{"id":"\(hash)","chain":"\(target.chain)","to_address":"\(recipient)","memo":"OUT:\(senderHash)",
                         "coins":[{"asset":"\(name)","amount":"10000000"}]}]}
            """
            let result = try OathThorchainSwap.delivery(JSONDecoder().decode(SolanaJSON.self, from: Data(json.utf8)), hash: senderHash,
                pay: eth, receive: target, sender: owner, recipient: recipient, input: "1000000000000000000")
            precondition(result?.amount == amount && result?.hash == hash)
            precondition(Asset(network: network, id: id, reference: usdc, decimals: decimals) == nil)
        }
        print("Passed Bitcoin, Solana and TRON native payout identities and unit conversions.")
    }

    static func settlement(_ order: OathLiFiIntent) throws {
        let hash = String(repeating: "A", count: 64), payout = String(repeating: "B", count: 64)
        let pay = OathThorchainSwap.Asset(order.source)!, receive = OathThorchainSwap.Asset(order.destination)!
        func observe(_ state: String) throws -> OathThorchainSwap.Delivery? {
            let refund = state == "refund", asset = "BASE.USDC-" + usdc.uppercased()
            let outbound = """
            {"id":"\(payout)","chain":"\(refund ? "BASE" : "BSC")","to_address":"\(refund || state == "wrong" ? owner : recipient)",
             "memo":"\(refund ? "REFUND" : "OUT"):\(hash)","coins":[{"asset":"\(refund ? asset : "BSC.BNB")","amount":"9990000"}]}
            """
            // Real receipts can contain multiple native fee transfers before the payout is signed.
            let fee = """
            {"id":"\(payout)","chain":"THOR","to_address":"module","memo":"OUT:\(hash)","coins":[{"asset":"THOR.RUNE","amount":"10"}]}
            """
            let outputs: String
            switch state {
            case "pending": outputs = ""
            case "fees": outputs = fee + "," + fee
            case "paidWithFees": outputs = fee + "," + outbound + "," + fee
            case "duplicate": outputs = outbound + "," + outbound
            default: outputs = outbound
            }
            let json = """
            {"tx":{"id":"\(hash)","from_address":"\(owner)","chain":"BASE","coins":[{"asset":"\(asset)","amount":"10000000000"}]},
             "stages":{"inbound_finalised":{"completed":true},"swap_finalised":{"completed":true}},
             "out_txs":[\(outputs)]}
            """
            return try OathThorchainSwap.delivery(JSONDecoder().decode(SolanaJSON.self, from: Data(json.utf8)), hash: "0x" + hash.lowercased(),
                pay: pay, receive: receive, sender: owner, recipient: recipient, input: order.amount)
        }
        try CheckSwapRoute.require(try observe("pending") == nil, "Deposit alone must not settle")
        try CheckSwapRoute.require(try observe("fees") == nil, "Fee transfers alone must not settle")
        try CheckSwapRoute.require(try observe("paidWithFees") == observe("ok"), "Fee transfers changed payout")
        try CheckSwapRoute.require(try observe("ok") == .init(hash: "0x" + payout.lowercased(), amount: "99900000000000000", refund: false), "Incorrect payout")
        try CheckSwapRoute.require(try observe("refund")?.amount == "99900" && observe("refund")?.refund == true, "Incorrect refund")
        CheckSwapRoute.rejects { _ = try observe("wrong") }
        CheckSwapRoute.rejects { _ = try observe("duplicate") }
    }
}

extension CheckThorchainSwap {
    struct NativeFixture: AnkrTransport {
        let from, to, target, inbound: String
        let decimals: Int
        let contract: String?
        let halted: Bool

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard let url = request.url, request.httpMethod == "GET" else { fatalError("Unexpected write") }
            let chain = String((from == "THOR.RUNE" ? to : from).prefix { $0 != "." })
            var entry: [String: Any] = ["chain": chain, "address": inbound, "dust_threshold": "1",
                "halted": halted, "chain_trading_paused": false, "global_trading_paused": false]
            if let contract { entry["router"] = contract }
            let result: Any
            switch url.lastPathComponent {
            case "pools":
                var pool: [String: Any] = ["asset": from == "THOR.RUNE" ? to : from, "status": "Available", "trading_halted": false]
                if decimals < 8 || contract == nil { pool["decimals"] = decimals }
                result = [pool]
            case "inbound_addresses": result = chain == "THOR" ? [] : [entry]
            case "mimir": result = ["HALTTRADING": halted ? 1 : 0, "HALTSIGNING": 0]
            case "asgard": result = [["type": "AsgardVault", "status": "ActiveVault", "addresses": [entry], "routers": [entry]]]
            case "swap":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                precondition(!halted && query["amount"] == "10000000000" && query["from_asset"] == from && query["to_asset"] == to)
                precondition(query["destination"] == target && query["from_address"] == nil)
                let short = to.split(separator: "-")[0]
                var row: [String: Any] = ["memo": "=:\(short):\(target):99500000", "expected_amount_out": "100000000",
                    "expiry": Int(Date.now.timeIntervalSince1970) + 600, "recommended_min_amount_in": "1",
                    "fees": ["asset": to, "liquidity": "100", "outbound": "1", "affiliate": "0"]]
                if !from.hasPrefix("THOR.") {
                    row["inbound_address"] = inbound
                    row["gas_rate_units"] = contract == nil ? "satsperbyte" : "gwei"
                    row["recommended_gas_rate"] = "3"
                    if let contract { row["router"] = contract }
                }
                result = row
            default: fatalError("Unexpected API")
            }
            return (try JSONSerialization.data(withJSONObject: result), 200)
        }
    }

    static func nativeDirections() async throws {
        let configs: [(UInt64, OathImportChain, String, String, String, Int, String?)] = [
            (1, .ethereum, "ETH.ETH", "EVM", vault, 18, "0xd37bbe5744d730a1d98d8dc97c42f0ca46ad7146"),
            (56, .bnb, "BSC.BNB", "EVM", vault, 18, "0xb30ec53f98ff5947ede720d32ac2da7e52a5f56b"),
            (43114, .avalanche, "AVAX.AVAX", "EVM", vault, 18, router),
            (8453, .base, "BASE.ETH", "EVM", vault, 18, router),
            (20_000_000_000_001, .bitcoin, "BTC.BTC", "UTXO", "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", 8, nil),
            (1_151_111_081_099_710, .solana, "SOL.SOL", "SVM", "So11111111111111111111111111111111111111112", 9, nil),
            (728_126_428, .tron, "TRON.TRX", "TVM", "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb", 6, nil)
        ]
        var networks = OathThorchainSwap.networks
        for (id, chain, name, family, _, decimals, _) in configs {
            networks.append(.init(id: id, chain: chain, family: family, nativeToken: .init(chainId: id,
                address: family == "EVM" ? EVMPermissionRemoval.zero : "native", symbol: String(name.split(separator: ".")[1]),
                name: chain.name, decimals: decimals, logoURI: nil, verificationStatus: nil)))
        }
        let mainnet = networks.first { $0.chain == .thorchain }!
        let rune = OathSwapAsset(network: mainnet, token: mainnet.nativeToken, walletReference: "native")
        let thor = ThorchainSendCrypto.asgardAddress(network: .mainnet)
        let addresses = ["THOR": thor, "XRP": "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh",
                         "BCH": "qpm2qsznhks23z7629mms6s4cwef74vcwvy22gdx6a", "LTC": "ltc1qexample", "DOGE": "Dexample"]
        var count = 0
        for network in networks {
            let config = configs.first { $0.0 == network.id }
            let tokens = [network.nativeToken] + OathThorchainSwap.tokens(chain: network.id).filter { $0.address != "native" }
            for token in tokens {
                let asset = OathSwapAsset(network: network, token: token, walletReference: network.isNative(token.address) ? "native" : token.address)
                if asset.id == rune.id { continue }
                let identity = OathThorchainSwap.Asset(asset)!
                let address = config?.4 ?? addresses[identity.chain]!
                let suffix = asset.isNative || identity.chain == "THOR" ? "" : "-" + asset.walletReference.uppercased()
                let name = identity.chain + "." + token.symbol + suffix
                for inbound in [false, true] {
                    let pay = inbound ? asset : rune, receive = inbound ? rune : asset
                    let target = inbound ? thor : address
                    let client = ThorchainClient(transport: NativeFixture(from: inbound ? name : "THOR.RUNE", to: inbound ? "THOR.RUNE" : name,
                        target: target, inbound: address, decimals: token.decimals, contract: config?.6, halted: false))
                    let intent = OathLiFiIntent(source: pay, destination: receive, sender: inbound ? address : thor,
                        recipient: !inbound && identity.chain == "BCH" ? "bitcoincash:" + target : target,
                        amount: "100" + String(repeating: "0", count: pay.token.decimals), minimum: "0")
                    let quote = try await OathThorchainSwap.quote(intent, client: client)
                    let proof = quote.thorchain!
                    try quote.validate(intent.withMinimum(quote.estimate.toAmountMin))
                    try await proof.revalidate(intent, client: client)
                    precondition(proof.isEVM == pay.network.chain.isEVM)
                    precondition(quote.estimate.toAmount == "1" + String(repeating: "0", count: receive.token.decimals))
                    if !proof.isEVM { precondition(quote.estimate.approvalAddress == nil && quote.transactionRequest?.data == proof.memo) }
                    let inboundHash = pay.network.chain == .solana ? String(repeating: "1", count: 64) : String(repeating: "A", count: 64)
                    let outputID = inbound ? String(repeating: "0", count: 64) : (network.chain == .solana ? String(repeating: "1", count: 64) : String(repeating: "B", count: 64))
                    let payoutID = inbound ? "THOR.RUNE" : name
                    let sourceID = inbound ? name : "THOR.RUNE"
                    let status = """
                    {"tx":{"id":"\(inboundHash)","chain":"\(sourceID.split(separator: ".")[0])","from_address":"\(intent.sender)",
                     "coins":[{"asset":"\(sourceID)","amount":"10000000000"}]},
                     "stages":{"inbound_finalised":{"completed":true},"swap_finalised":{"completed":true}},
                     "out_txs":[{"id":"\(outputID)","chain":"\(payoutID.split(separator: ".")[0])","to_address":"\(target)",
                     "memo":"OUT:\(inboundHash)","coins":[{"asset":"\(payoutID)","amount":"100000000"}]}]}
                    """
                    let state = try JSONDecoder().decode(SolanaJSON.self, from: Data(status.utf8))
                    let credit = try OathThorchainSwap.delivery(state, hash: inboundHash,
                        pay: OathThorchainSwap.Asset(pay)!, receive: OathThorchainSwap.Asset(receive)!,
                        sender: intent.sender, recipient: intent.recipient, input: intent.amount)
                    precondition(credit?.amount == quote.estimate.toAmount && credit?.refund == false)
                    count += 1
                }
            }
        }
        precondition(count == 70)
        print("Passed 70 unsigned THORChain quote directions across 12 networks and 36 assets, with native RUNE as either leg.")
    }
}
