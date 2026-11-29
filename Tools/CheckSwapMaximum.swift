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
