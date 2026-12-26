import Foundation
import OathAnkr

// Host regression for the same fee arithmetic, quote decoder and Max search used by the iOS editor.
@main struct CheckSwapMaximum {
    struct Failure: Error { let message: String }

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(message: message) }
    }

    static func budgetCases() async throws {
        do {
            try OathSwapBudget.checkApprovalBalance("940", input: "1000", extra: "8", measuringMaximum: true)
            throw Failure(message: "Max used stale approval funding")
        } catch OathSwapFundingError.measuredCapacity(let amount) {
            try require(amount == "932", "Approval balance must cover both the exact input and additional token costs")
        }
        do {
            try OathSwapBudget.checkApprovalBalance("940", input: "1000", extra: "8", measuringMaximum: false)
            throw Failure(message: "Manual input changed after a stale balance")
        } catch OathSwapFundingError.noSpendableAmount {}
        let mainnets: [(OathImportChain, UInt64, String, Int)] = [
            (.ethereum, 1, "EVM", 18), (.arc, 5042, "EVM", 6), (.celo, 42220, "EVM", 18),
            (.solana, 1151111081099710, "SVM", 9), (.bitcoin, 20000000000001, "UTXO", 8),
            (.sui, 9270000000000000, "MVM", 9), (.stellar, 1201081091099710, "STL", 7), (.tron, 728126428, "TVM", 6)
        ]
        for (chain, id, family, decimals) in mainnets {
            let native = OathLiFiToken(chainId: id, address: "native-asset", symbol: chain.shortName, name: chain.name,
                decimals: decimals, logoURI: nil, verificationStatus: nil)
            let network = OathSwapNetwork(id: id, chain: chain, family: family, nativeToken: native)
            for isNative in [true, false] where isNative || family != "UTXO" {
                let token = isNative ? native : OathLiFiToken(chainId: id, address: "token", symbol: "USD", name: "Test Dollar",
                    decimals: 6, logoURI: nil, verificationStatus: nil)
                let source = OathSwapAsset(network: network, token: token, walletReference: isNative ? "native" : token.address)
                for toChain in [id, id == 56 ? 1 : 56] {
                    func descriptor(_ address: String, _ chainId: UInt64, _ precision: Int) -> [String: Any] {
                        ["address": address, "chainId": chainId, "decimals": precision]
                    }
                    let nativeToken = descriptor(native.address, id, decimals)
                    let pay = descriptor(token.address, id, token.decimals)
                    let receive = descriptor("destination-token", toChain, 6)
                    let fees: [[String: Any]] = [
                        ["included": false, "amount": "3", "token": nativeToken],
                        ["included": false, "amount": "2", "token": pay],
                        ["included": true, "amount": "201", "token": pay],
                        ["included": false, "amount": "778", "token": receive],
                        ["included": false, "amount": "110", "token": descriptor(native.address, id + 1, decimals)]
                    ]
                    let raw: [String: Any] = [
                        "tool": "fixture",
                        "action": ["fromChainId": id, "toChainId": toChain, "fromToken": pay, "toToken": receive,
                            "fromAddress": "owner", "toAddress": "recipient", "fromAmount": "1000"],
                        "estimate": ["fromAmount": "1000", "toAmount": "800", "toAmountMin": "790", "feeCosts": fees,
                            "gasCosts": [["type": "SEND", "amount": "10", "limit": "24000", "token": nativeToken],
                                         ["type": "APPROVE", "amount": "9", "limit": "55000", "token": nativeToken]]]
                    ]
                    let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: raw))
                    let extra = try quote.extraSourceCosts(source)
                    try require(extra.native == (isNative ? "5" : "3") && extra.asset == (isNative ? "0" : "2"), family + " on-top costs")
                    try require(try quote.sourceGasHint(network) == "10", family + " source gas")
                    try require(try quote.evmGasLimit(for: "APPROVE", network: network) == 55000, family + " separate approval")
                    let funds = OathSwapBudget(asset: "1000", native: isNative ? "1000" : "18", usesNativeBalance: isNative)
                    try funds.checkPayment("900", fee: "10", extras: extra)
                    do {
                        try funds.checkPayment("1001", fee: "50", extras: extra)
                        throw Failure(message: family + " allowed an over-balance payment")
                    } catch OathSwapFundingError.noSpendableAmount {}
                    do {
                        try funds.checkPayment(isNative ? "999" : "900", fee: "50", extras: extra)
                        throw Failure(message: family + " failed to identify the native fee shortage")
                    } catch OathSwapFundingError.amountNeedsFeeReserve {
                        try require(isNative, "A token with a missing gas coin must offer Receive")
                    } catch SendFeeFundingError.insufficientNativeBalance {
                        try require(!isNative, "A funded native wallet must offer Max, not Receive")
                    }
                    var reviewed: [String] = []
                    func priced(_ amount: String, charges: [[String: Any]]) throws -> OathLiFiQuote {
                        var doc = raw
                        var action = doc["action"] as! [String: Any], estimate = doc["estimate"] as! [String: Any]
                        action["fromAmount"] = amount
                        estimate["fromAmount"] = amount
                        estimate["feeCosts"] = charges
                        doc["action"] = action
                        doc["estimate"] = estimate
                        return try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: doc))
                    }
                    let maximum = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                        try priced(amount, charges: fees)
                    } fundingFee: { amount, pricedQuote in
                        try require(pricedQuote.action.fromAmount == amount, "candidate must have its own quote")
                        reviewed.append(amount)
                        return "15"
                    }
                    try require(maximum == (isNative ? "980" : "998") && reviewed.last == maximum, family + " reviewed exact amount")
                    if !isNative {
                        let expensive: [String: Any] = ["included": false, "amount": "999", "token": nativeToken]
                        let alternative = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                            try priced(amount, charges: [expensive])
                        } checkedFee: { amount, _ in
                            ("15", try priced(amount, charges: []))
                        }
                        try require(alternative == funds.asset, family + " discarded a funded token alternative")
                        do {
                            _ = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                                try priced(amount, charges: [expensive])
                            } fundingFee: { _, _ in "15" }
                            throw Failure(message: family + " ignored an unaffordable native surcharge")
                        } catch SendFeeFundingError.insufficientNativeBalance {}
                    }
                    if family == "MVM", isNative {
                        var checkedAmounts: [String] = []
                        let bounded = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                            try priced(amount, charges: fees)
                        } fundingFee: { amount, quote in
                            try funds.checkGasBudget(amount, fee: "30", extras: quote.extraSourceCosts(source), measuringMaximum: true)
                            checkedAmounts.append(amount)
                            return "30"
                        }
                        try require(bounded == "965" && checkedAmounts.last == bounded, "Sui Max must requote the decoded gas budget")
                    }
                    if family == "STL", isNative {
                        var requests: [String] = []
                        let max = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                            requests.append(amount)
                            if let limit = source.stellarInputLimit("800", requested: amount) {
                                throw OathSwapFundingError.measuredCapacity(limit)
                            }
                            return try priced(amount, charges: fees)
                        } fundingFee: { amount, quote in
                            try require(quote.action.fromAmount == amount, "Stellar requires an exact replacement quote")
                            return "15"
                        }
                        try require(requests == ["1000", "800"] && max == "800", "Stellar Max honors the provider spending ceiling")
                    }
                    // A later quote can cost more than the one Max used. Reprice
                    // without increasing the amount or dropping the fee reserve.
                    let repriced = try await OathSwapMaximum.quoted(source: source, funds: funds, upTo: maximum) { amount in
                        try priced(amount, charges: fees)
                    } fundingFee: { _, _ in isNative ? "25" : "15" }
                    try require(repriced == (isNative ? "970" : "998"), family + " reserves a changed quote's fees")
                    let capped = try await OathSwapMaximum.quoted(source: source, funds: funds, upTo: "500") { amount in
                        try require(!EVMSendAmount.less("500", amount), "Repricing raised the user's amount")
                        return try priced(amount, charges: fees)
                    } fundingFee: { _, _ in "10" }
                    try require(capped == "500", family + " keeps the amount ceiling when fees fall")
                    if chain == .ethereum, isNative, toChain != id {
                        let extra = ["included": false, "amount": "7", "token": nativeToken] as [String: Any]
                        let replacement = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                            try priced(amount, charges: fees)
                        } checkedFee: { amount, _ in
                            ("15", try priced(amount, charges: fees + [extra]))
                        }
                        try require(replacement == "973", "Max reserves the source charges of the selected alternative")
                    }
                }
            }
        }
    }

    static func main() async throws {
        try await budgetCases()
        try await solanaBridge()
        try await solanaBridge(balanceChanges: 4)
        do {
            try await solanaBridge(balanceChanges: OathSwapMaximum.attemptLimit)
            throw Failure(message: "Max kept quoting after the retry limit")
        } catch let shortfall as SolanaSwapFundingShortfall {
            try require(shortfall.reason == .amount, "Changing balance must never unlock an unreviewed amount")
        }
        try await mayanBridges()
        try await bitcoinConstructionShortfall()
        try await smallNativeBalances()
        try require(try OathSwapBudget.scale("1000000000001", from: 18, to: 6, roundUp: true) == "2", "gas rounds up")
        try require(try OathSwapBudget.scale("1000000000001", from: 18, to: 6) == "1", "funds round down")
        try require(try OathSwapBudget.scale("9007199254740993", from: 6, to: 18) == "9007199254740993000000000000", "uint256 precision")
        let token = OathSwapBudget(asset: "9007199254740993", native: "0", usesNativeBalance: false)
        do {
            _ = try token.capacity(fee: "1", nativeExtra: "0", assetExtra: "0")
            throw Failure(message: "unfunded fee currency")
        } catch SendFeeFundingError.insufficientNativeBalance {}
        try require(try token.capacity(fee: "0", nativeExtra: "0", assetExtra: "0") == token.asset, "sponsored gas")
        let exact = OathSwapBudget(asset: "8", native: "8", usesNativeBalance: true)
        try require(try exact.capacity(fee: "8", nativeExtra: "0", assetExtra: "0") == "0", "fee consumes balance")
        var observed: [String] = []
        let max = try await OathSwapMaximum.resolve(upTo: "1000", canProbe: true) { amount, first in
            observed.append(amount)
            if first { return .requote("800") }
            if amount == "970" { return .requote("965") }
            return .reviewed(capacity: amount == "965" ? "965" : "970")
        }
        try require(max == "965" && observed == ["1000","800","970","965"], "rebuild after a changing fee")
        var safeAmounts: [String] = []
        let withinGasLimit = try await OathSwapMaximum.resolve(upTo: "1000", canProbe: true) { input, _ in
            guard !EVMSendAmount.less("397", input) else { throw EVMSendFeeFailure.gasLimitTooHigh }
            safeAmounts.append(input)
            return .reviewed(capacity: "990")
        }
        try require(safeAmounts.last == withinGasLimit && !EVMSendAmount.less(withinGasLimit, "380"),
                    "use a freshly reviewed affordable route within the network gas limit")
        var coinProbes: [String] = []
        let coinMaximum = try await OathSwapMaximum.resolve(upTo: "1000000", canProbe: true) { amount, _ in
            coinProbes.append(amount)
            if EVMSendAmount.less("999980", amount) { throw OathSwapFundingError.amountNeedsFeeReserve }
            return .reviewed(capacity: "999990")
        }
        try require(coinMaximum == "999980" && coinProbes.last == coinMaximum && coinProbes.count <= 9,
                    "grow a measured gas reserve when the provider cannot construct a near-full native input")
        var calls = 0
        do {
            _ = try await OathSwapMaximum.resolve(upTo: "1000", canProbe: true) { _, _ in
                calls += 1
                throw URLError(.notConnectedToInternet)
            }
            throw Failure(message: "offline Max")
        } catch is URLError {}
        try require(calls == 1, "no fallback on transport failure")
        do {
            _ = try await OathSwapMaximum.resolve(upTo: "1000", canProbe: true) { _, _ in throw CancellationError() }
            throw Failure(message: "cancelled Max")
        } catch is CancellationError {}
        print("Swap Max host regressions passed for all six source families, native and token fees, precision, requotes and cancellation.")
    }


    private static func insufficientTransfer(owner: String, amount: UInt64, available: UInt64) -> SolanaJSON {
        let system = SolanaSendCrypto.system
        let transfer = SolanaJSON.object(["programId": .string(system), "parsed": .object([
            "type": .string("transfer"), "info": .object(["source": .string(owner), "lamports": .number(String(amount))])])])
        return .object(["context": .object(["slot": .number("10")]), "value": .object([
            "err": .object(["InstructionError": .array([.number("0"), .object(["Custom": .number("1")])])]),
            "innerInstructions": .array([.object(["index": .number("0"), "instructions": .array([transfer])])]),
            "logs": .array([.string("Program \(system) invoke [2]"),
                            .string("Transfer: insufficient lamports \(available), need \(amount)"),
                            .string("Program \(system) failed: custom program error: 0x1")])])])
    }

    /// Uses the real swap calculator and Solana RPC decoder with an unsigned local transaction.
    /// Wrapping SOL temporarily consumes 25,000 lamports, returned at the end of the swap.
    private actor BridgeRPC: AnkrTransport {
        let owner: String
        var simulations: [UInt64] = []
        let balanceChanges: Int
        var reads = 0
        var balance: UInt64 = 1_000_000
        init(owner: String, balanceChanges: Int) { self.owner = owner; self.balanceChanges = balanceChanges }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let rpc = try JSONDecoder().decode(SolanaJSON.self, from: request.httpBody!)
            let result: SolanaJSON
            func account(_ amount: UInt64) -> SolanaJSON { .object(["lamports": .number(String(amount))]) }
            switch rpc["method"].string {
            case "getGenesisHash": result = .string(SolanaSendNetwork.mainnet.genesis)
            case "isBlockhashValid": result = .object(["context": .object(["slot": .number("10")]), "value": .bool(true)])
            case "getMultipleAccounts":
                balance = 1_000_000 - UInt64(min(reads, balanceChanges)) * 40_000
                reads += 1
                result = .object(["context": .object(["slot": .number("10")]), "value": .array([account(balance), .null])])
            case "getMinimumBalanceForRentExemption": result = .number("10000")
            case "getFeeForMessage": result = .object(["context": .object(["slot": .number("10")]), "value": .number("5000")])
            case "simulateTransaction":
                let params = rpc["params"].array!
                precondition(params[1]["innerInstructions"] == .bool(true) && params[1]["sigVerify"] == .bool(false))
                let bytes = Data(base64Encoded: params[0].string!)!
                let amount = bytes.suffix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                simulations.append(amount)
                if amount > balance - 30_000 {
                    result = insufficientTransfer(owner: owner, amount: amount, available: balance - 30_000)
                } else {
                    result = .object(["context": .object(["slot": .number("10")]), "value": .object(["err": .null, "accounts": .array([account(balance - 5_000 - amount), .null])])])
                }
            default: preconditionFailure("Only unsigned local preflight is permitted")
            }
            return (try JSONEncoder().encode(SolanaJSON.object(["id": .number("1"), "jsonrpc": .string("2.0"), "result": result])), 200)
        }
    }

    static func solanaBridge(balanceChanges: Int = 0) async throws {
        let ownerBytes = Data(repeating: 17, count: 32), chain: UInt64 = 1_151_111_081_099_710
        let owner = SolanaSendCrypto.encode(ownerBytes), transport = BridgeRPC(owner: owner, balanceChanges: balanceChanges)
        let client = try SolanaSendClient(transport: transport)
        let catalog = CheckSwapPreview.makeCatalog(session: .shared, evm: [8453: .base])
        let sol = OathLiFiToken(chainId: chain, address: "sol", symbol: "SOL", name: "Solana", decimals: 9, logoURI: nil, verificationStatus: nil)
        let eth = OathLiFiToken(chainId: 8453, address: "eth", symbol: "ETH", name: "Ethereum", decimals: 18, logoURI: nil, verificationStatus: nil)
        let usdc = OathLiFiToken(chainId: 8453, address: "usdc", symbol: "USDC", name: "USD Coin", decimals: 6, logoURI: nil, verificationStatus: nil)
        let intent = OathLiFiIntent(
            source: .init(network: .init(id: chain, chain: .solana, family: "SVM", nativeToken: sol), token: sol, walletReference: "native"),
            destination: .init(network: .init(id: 8453, chain: .base, family: "EVM", nativeToken: eth), token: usdc, walletReference: "usdc"),
            sender: owner, recipient: "fixture", amount: "1000000", minimum: "0")
        var amounts: [String] = []
        let max = try await OathSolanaSwap.maximum(intent, catalog: catalog, client: client) { candidate in
            amounts.append(candidate.amount)
            try require(amounts.count <= OathSwapMaximum.attemptLimit, "Unbounded SOL Max repricing")
            var bytes = Data([1]) + Data(repeating: 0, count: 64) + Data([1, 0, 2, 4]) + ownerBytes
            bytes += Data(repeating: 4, count: 32) + Data(repeating: 5, count: 32)
            bytes += Data(repeating: 0, count: 32) + Data(repeating: 6, count: 32)
            bytes += Data([1, 2, 3, 0, 1, 3, 8])
            bytes += withUnsafeBytes(of: UInt64(candidate.amount)!.littleEndian) { Data($0) }
            let body: [String: Any] = ["tool": "fixture", "action": ["fromChainId": chain, "toChainId": 8453,
                "fromToken": ["chainId": chain, "address": "sol", "decimals": 9] as [String: Any],
                "toToken": ["chainId": 8453, "address": "usdc", "decimals": 6] as [String: Any],
                "fromAddress": owner, "toAddress": "fixture", "fromAmount": candidate.amount],
                "estimate": ["fromAmount": candidate.amount, "toAmount": "100", "toAmountMin": "99"],
                "transactionRequest": ["data": bytes.base64EncodedString()]]
            let quote = try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: body))
            try quote.validate(candidate.withMinimum("99"))
            return (candidate, quote, "0", nil)
        }
        let simulations = await transport.simulations
        let expected = 960_000 - UInt64(balanceChanges) * 40_000
        try require(amounts.count == 3 + balanceChanges && simulations == [expected + 20_000, expected], "Binding fee and inner debit to Max")
        try require(max.amount == expected && max.quote.action.fromAmount == String(expected) && max.review.changes.first?.after == 35_000,
                    "Only the successful SOL bridge simulation is eligible for review")
        print("Passed unsigned SOL to Base USDC Max with nested debit, requote and successful simulation.")
    }

    /// Synthetic SOL and SPL bridges with an order or ledger and its escrow.
    private struct MayanBridgeRPC: AnkrTransport {
        enum Fault: CaseIterable { case extraLamport, payer, program, authority, address, rent, existing, missingProof }
        let fault: Fault?
        let balance: UInt64 = 1_351_737_954
        let fee: UInt64 = 60_000
        var fast = false
        var spl = false
        var stateSize: Int { fast ? 213 : 10 }
        var stateRent: UInt64 { fast ? 878_075 : 355_350 }
        let tokenRent: UInt64 = 754_475
        let reserve: UInt64 = 329_600
        var program: String { fast ? "Gx9rivpS3YR8pBFwMuP6omYqVxunpLvLkNn7ubNyuZZ5" : "mayan34VedncxdK2XobtvWFDXQASUTBXhUVzt2kKgny" }
        var tool: String { fast ? "mayanFastMCTP" : "mayan" }
        let token = SolanaIdentity.tokenProgram
        var costs: UInt64 { fee + stateRent + (spl ? 1 : 2) * tokenRent }

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let rpc = try JSONDecoder().decode(SolanaJSON.self, from: request.httpBody!)
            let params = rpc["params"].array ?? []
            func number(_ n: UInt64) -> SolanaJSON { .number(String(n)) }
            func account(_ n: UInt64) -> SolanaJSON { .object(["lamports": number(n)]) }
            func created(_ program: String, _ rent: UInt64, _ data: Data) -> SolanaJSON {
                .object(["owner": .string(program), "lamports": number(rent),
                         "data": .array([.string(data.base64EncodedString()), .string("base64")])])
            }
            func tokenAccount(_ authority: String, balance: UInt64 = 0) throws -> SolanaJSON {
                let mint = Data(repeating: fault == .address ? 9 : 8, count: 32)
                let units = withUnsafeBytes(of: balance.littleEndian) { Data($0) }
                var bytes = try mint + SolanaSendCrypto.decode(authority) + units + Data(count: 93)
                bytes[108] = 1
                return created(token, tokenRent, bytes)
            }
            let result: SolanaJSON
            switch rpc["method"].string {
            case "getGenesisHash": result = .string(SolanaSendNetwork.mainnet.genesis)
            case "isBlockhashValid": result = .object(["context": .object(["slot": .number("10")]), "value": .bool(true)])
            case "getMultipleAccounts":
                result = .object(["context": .object(["slot": number(10)]), "value": .array([
                    account(balance), spl ? try tokenAccount(params[0].array![0].string!, balance: 1_000_000) : .null,
                    fault == .existing ? account(stateRent) : .null, .null])])
            case "getAccountInfo":
                var mint = Data(count: 82)
                mint[44] = 6
                mint[45] = 1
                result = .object(["context": .object(["slot": .number("10")]), "value": created(token, tokenRent, mint)])
            case "getMinimumBalanceForRentExemption":
                switch params[0].integer {
                case 0: result = number(reserve)
                case UInt64(stateSize): result = number(fault == .rent ? stateRent - 1 : stateRent)
                case 165: result = number(tokenRent)
                default: preconditionFailure("Unexpected rent query")
                }
            case "getFeeForMessage": result = .object(["context": .object(["slot": .number("10")]), "value": number(fee)])
            case "simulateTransaction":
                let keys = params[1]["accounts"]["addresses"].array!.compactMap(\.string)
                let owner = keys[0], state = keys[2], escrow = keys[3]
                let bytes = Data(base64Encoded: params[0].string!)!
                let amount = bytes.suffix(8).reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                precondition(params[1]["sigVerify"] == .bool(false) && params[1]["innerInstructions"] == .bool(true))
                if amount > balance - costs {
                    result = insufficientTransfer(owner: owner, amount: amount, available: balance - costs)
                    break
                }
                func creation(_ parent: String, _ address: String, _ program: String, _ space: UInt64, _ rent: UInt64) -> SolanaJSON {
                    let info = SolanaJSON.object(["source": .string(fault == .payer ? state : owner), "newAccount": .string(address),
                        "owner": .string(program), "space": number(space), "lamports": number(rent)])
                    return .object(["index": number(0), "instructions": .array([
                        .object(["programId": .string(parent), "stackHeight": number(2)]),
                        .object(["programId": .string(SolanaSendCrypto.system), "stackHeight": number(3),
                                 "parsed": .object(["type": .string("createAccount"), "info": info])])])])
                }
                let instructions = [creation(SolanaSendCrypto.associated, escrow, token, 165, tokenRent),
                                    creation(fault == .program ? token : program, state, program, UInt64(stateSize), stateRent)]
                let left = balance - costs - (spl ? 0 : amount) - (fault == .extraLamport ? 1 : 0)
                result = .object(["context": .object(["slot": .number("10")]), "value": .object(["err": .null,
                    "innerInstructions": fault == .missingProof ? .null : .array(instructions),
                    "accounts": .array([account(left), try tokenAccount(owner), created(program, stateRent, Data(count: stateSize)),
                                        try tokenAccount(fault == .authority ? escrow : state)])])])
            default: preconditionFailure("Unexpected RPC call")
            }
            return (try JSONEncoder().encode(SolanaJSON.object(["id": number(1), "jsonrpc": .string("2.0"), "result": result])), 200)
        }
    }

    private static func mayanBridges() async throws {
        for fast in [false, true] {
            try await mayanBridge(MayanBridgeRPC(fault: nil, fast: fast))
        }
        print("Passed SOL and SPL Max for Mayan Swift and Fast MCTP, exact rent, recheck and rejection of unverified costs.")
    }

    private static func mayanBridge(_ rpc: MayanBridgeRPC) async throws {
        let owner = SolanaSendCrypto.encode(Data(repeating: 17, count: 32))
        let state = SolanaSendCrypto.encode(Data(repeating: 7, count: 32))
        let mint = SolanaSendCrypto.encode(Data(repeating: 8, count: 32))
        let escrow = try SolanaSendCrypto.associatedAddress(owner: state, mint: mint, program: rpc.token)
        let own = try SolanaSendCrypto.associatedAddress(owner: owner, mint: mint, program: rpc.token)
        func asset(_ chain: OathImportChain, _ id: UInt64, _ symbol: String, _ decimals: Int) -> OathSwapAsset {
            let token = OathLiFiToken(chainId: id, address: "native", symbol: symbol, name: symbol, decimals: decimals,
                                     logoURI: nil, verificationStatus: nil)
            return .init(network: .init(id: id, chain: chain, family: chain == .solana ? "SVM" : "EVM", nativeToken: token),
                         token: token, walletReference: "native")
        }
        let sol = asset(.solana, 1_151_111_081_099_710, "SOL", 9), bnb = asset(.bnb, 56, "BNB", 18)
        func intent(_ amount: UInt64) -> OathLiFiIntent {
            .init(source: sol, destination: bnb, sender: owner, recipient: "fixture", amount: String(amount), minimum: "0")
        }
        func quote(_ amount: String, tool: String? = nil, spl: Bool = false) throws -> OathLiFiQuote {
            var bytes = Data([1]) + Data(count: 64) + Data([1, 0, 1, 5])
            for key in [owner, own, state, escrow, rpc.program] { bytes += try SolanaSendCrypto.decode(key) }
            bytes += Data(repeating: 6, count: 32) + Data([1, 4, 4, 0, 1, 2, 3, 8])
            bytes += withUnsafeBytes(of: UInt64(amount)!.littleEndian) { Data($0) }
            let from = OathLiFiRoutes.Token(chainId: sol.network.id, address: spl ? mint : "native", decimals: spl ? 6 : 9)
            let to = OathLiFiRoutes.Token(chainId: 56, address: "native", decimals: 18)
            return .init(tool: tool ?? rpc.tool, action: .init(fromChainId: sol.network.id, toChainId: 56, fromToken: from,
                toToken: to, fromAddress: owner, toAddress: "fixture", fromAmount: amount),
                estimate: .init(fromAmount: amount, toAmount: "100", toAmountMin: "99", approvalAddress: nil,
                                feeCosts: nil, gasCosts: [.init(type: "SEND", amount: "60000", limit: nil,
                                    token: .init(chainId: sol.network.id, address: "native", decimals: 9))]),
                transactionRequest: .init(from: nil, to: nil, value: nil, chainId: nil, data: bytes.base64EncodedString(),
                                          gasLimit: nil, gasPrice: nil), executionType: nil)
        }
        let client = try SolanaSendClient(transport: rpc)
        let catalog = CheckSwapPreview.makeCatalog(session: .shared, evm: [56: .bnb])
        for spl in [false, true] {
            let cap = try await quote("1000000", spl: spl).deferredTransactionBudget(on: sol.network) { client }
            let rent = rpc.stateRent + (spl ? 1 : 2) * rpc.tokenRent
            try require(cap == String(4 * rpc.fee + rent), "Later bridge omitted rent or multiplied it as gas")
        }
        let result = try await OathSolanaSwap.maximum(intent(rpc.balance), catalog: catalog, client: client) { candidate in
            let executable = try quote(candidate.amount)
            try executable.validate(candidate.withMinimum("99"))
            return (candidate, executable, "0", nil)
        }
        try require(result.amount == rpc.balance - rpc.costs - rpc.reserve && result.review.changes.first?.after == rpc.reserve &&
                    result.review.newTokenAccountRent == rpc.tokenRent && result.review.bridgeAccountRent == rpc.stateRent + rpc.tokenRent,
                    "Max must cover wallet, order and escrow rent exactly once")
        do {
            let full = intent(rpc.balance)
            let manual = try quote(full.amount)
            _ = try await OathSolanaSwap.review(OathSolanaSwap.request(manual, sender: owner), intent: full, quote: manual, client: client)
            throw Failure(message: "A manually entered full balance must not be auto-adjusted")
        } catch let shortfall as SolanaSwapFundingShortfall {
            try require(shortfall.reason == .networkFee, "Manual input must retain the funding error")
        }
        let order = intent(result.amount)
        let checked = try await OathSolanaSwap.review(result.request, intent: order, quote: result.quote, client: client)
        try require(checked == result.review, "Recheck must reproduce the reviewed debit")
        do {
            let mismatched = try quote(order.amount, tool: rpc.fast ? "mayan" : "mayanFastMCTP")
            _ = try await OathSolanaSwap.review(result.request, intent: order, quote: mismatched, client: client)
            throw Failure(message: "Accepted rent from the wrong bridge program")
        } catch OathSwapFailure.changed {}
        for fault in MayanBridgeRPC.Fault.allCases {
            do {
                _ = try await OathSolanaSwap.review(result.request, intent: order, quote: result.quote,
                    client: SolanaSendClient(transport: MayanBridgeRPC(fault: fault, fast: rpc.fast)))
                throw Failure(message: "Accepted unverifiable bridge debit: \(fault)")
            } catch OathSwapFailure.changed {}
        }
        do {
            _ = try await OathSolanaSwap.review(result.request, intent: order, quote: quote(order.amount, tool: "other"), client: client)
            throw Failure(message: "Bridge rent was applied to a different tool")
        } catch OathSwapFailure.changed {}
        let token = OathLiFiToken(chainId: sol.network.id, address: mint, symbol: "USDC", name: "USDC",
                                  decimals: 6, logoURI: nil, verificationStatus: nil)
        let spl = OathSwapAsset(network: sol.network, token: token, walletReference: mint)
        let tokenRPC = MayanBridgeRPC(fault: nil, fast: rpc.fast, spl: true)
        let funds = OathSwapBudget(asset: "1000000", native: String(tokenRPC.costs), usesNativeBalance: false)
        let max = try await OathSwapMaximum.quoted(source: spl, funds: funds) { amount in
            try quote(amount, spl: true)
        } fundingFee: { amount, item in
            let intent = OathLiFiIntent(source: spl, destination: bnb, sender: owner, recipient: "fixture", amount: amount, minimum: "99")
            try item.validate(intent)
            let review = try await OathSolanaSwap.review(OathSolanaSwap.request(item, sender: owner), intent: intent, quote: item,
                                                         client: SolanaSendClient(transport: tokenRPC))
            try require(review.newTokenAccountRent == 0 && review.bridgeAccountRent == rpc.stateRent + rpc.tokenRent,
                        "SPL must pay only the new ledger and escrow rent")
            return String(review.bridgeAccountRent + review.fee)
        }
        try require(max == funds.asset, "Rent paid in SOL must not reduce the SPL input")
    }

    static func bitcoinConstructionShortfall() async throws {
        let chain: UInt64 = 20_000_000_000_001
        let token = OathLiFiToken(chainId: chain, address: "bitcoin", symbol: "BTC", name: "Bitcoin", decimals: 8,
                                  logoURI: nil, verificationStatus: nil)
        let source = OathSwapAsset(network: .init(id: chain, chain: .bitcoin, family: "UTXO", nativeToken: token),
                                   token: token, walletReference: "native")
        let funds = OathSwapBudget(asset: "38305", native: "38305", usesNativeBalance: true)
        var requested: [String] = [], reviewed: [String] = []
        let maximum = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
            requested.append(amount)
            // The original 38,305-sat request needs another 199 sats of output value and a 921-sat miner fee.
            if amount == "38305" { throw OathSwapFundingError.bitcoinFeeReserve(1120) }
            if amount == "37185" { throw OathSwapFundingError.bitcoinFeeReserve(1123) }
            let descriptor: [String: Any] = ["address": token.address, "chainId": chain, "decimals": 8]
            let body: [String: Any] = ["tool": "fixture", "action": ["fromChainId": chain, "toChainId": 56,
                "fromToken": descriptor, "toToken": ["address": "bnb", "chainId": 56, "decimals": 18],
                "fromAddress": "owner", "toAddress": "recipient", "fromAmount": amount],
                "estimate": ["fromAmount": amount, "toAmount": "100", "toAmountMin": "99"]]
            return try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: body))
        } fundingFee: { amount, _ in
            reviewed.append(amount)
            return "1123"
        }
        try require(requested == ["38305", "37185", "37182"] && reviewed == [maximum] && maximum == "37182",
                    "Bitcoin Max must reprice the outputs and verify the final fee before enabling review")
    }

    static func smallNativeBalances() async throws {
        let balance = "3406180982890000" // The reported 0.00340618098289 ETH, in wei.
        let fee = "861000000000000" // Controlled 21,000 gas at the wallet's 41 gwei cap.
        let affordable = try EVMSendAmount.subtract(balance, fee)
        var count = 0
        for evm in EVMSendNetwork.allCases where !evm.isTestnet {
            guard let chain = OathImportChain(rawValue: evm.rawValue), chain.isEnabled else { continue }
            let decimals = chain == .arc ? 6 : 18
            let native = OathLiFiToken(chainId: evm.chainID, address: EVMPermissionRemoval.zero, symbol: chain.shortName,
                name: chain.name, decimals: decimals, logoURI: nil, verificationStatus: nil)
            let network = OathSwapNetwork(id: evm.chainID, chain: chain, family: "EVM", nativeToken: native)
            let source = OathSwapAsset(network: network, token: native, walletReference: "native")
            let asset = try OathSwapBudget.scale(balance, from: 18, to: decimals)
            let actualFee = try OathSwapBudget.scale(fee, from: 18, to: decimals, roundUp: true)
            let funds = OathSwapBudget(asset: asset, native: asset, usesNativeBalance: true)
            var checked: [String] = []
            let maximum = try await OathSwapMaximum.quoted(source: source, funds: funds) { amount in
                try require(EVMSendAmount.less(actualFee, amount), "A provider gas hint shrank a usable input to dust")
                let token: [String: Any] = ["address": native.address, "chainId": evm.chainID, "decimals": decimals]
                let body: [String: Any] = ["tool": "fixture", "action": ["fromChainId": evm.chainID, "toChainId": evm.chainID,
                    "fromToken": token, "toToken": token, "fromAddress": "owner", "toAddress": "owner", "fromAmount": amount],
                    "estimate": ["fromAmount": amount, "toAmount": "100", "toAmountMin": "99",
                        "gasCosts": [["type": "SEND", "amount": try EVMSendAmount.subtract(asset, "1"), "limit": "1000000", "token": token]]]]
                return try JSONDecoder().decode(OathLiFiQuote.self, from: JSONSerialization.data(withJSONObject: body))
            } fundingFee: { amount, _ in
                checked.append(amount)
                return actualFee
            }
            let expected = try EVMSendAmount.subtract(asset, actualFee)
            try require(maximum == expected && checked.last == expected, chain.name + " uses the measured fee, not an inflated provider hint")
            try funds.checkPayment(maximum, fee: actualFee, extras: ("0", "0"))
            if decimals == 18 { try require(maximum == affordable, "Exact ETH-sized balance") }
            do {
                try funds.checkPayment(asset, fee: actualFee, extras: ("0", "0"))
                throw Failure(message: "Full input consumed the gas reserve")
            } catch OathSwapFundingError.amountNeedsFeeReserve {}
            let unfunded = OathSwapBudget(asset: asset, native: "0", usesNativeBalance: false)
            do {
                try unfunded.checkPayment(asset, fee: actualFee, extras: ("0", "0"))
                throw Failure(message: "Missing fee coin became an amount adjustment")
            } catch SendFeeFundingError.insufficientNativeBalance {}
            count += 1
        }
        print("Passed small-balance Max, oversized provider hints, and distinct fee/amount recovery on", count, "enabled EVM networks.")
    }
}
