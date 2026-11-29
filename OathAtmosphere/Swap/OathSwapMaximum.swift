import Foundation
import OathAnkr
import OathDiagnostics

/// Only changes to spendable funds or transaction identity invalidate a funding
/// assessment. Portfolio observation timestamps still refresh balance reads,
/// but must not restart an identical quote/preparation on every polling tick.
struct OathSwapFundingIdentity: Equatable, Sendable {
    let id: OathSwapReview.ID
    let wallet, sender, recipient, quoteSender: String
    let pay, native: String?
}
/// Independent reads start together. Errors remain original errors, owned by their caller;
/// one failed read cannot hide a successful balance or cancel the other useful result.
enum OathSwapBackgroundRead {
    static func pair<A: Sendable, B: Sendable>(
        _ first: @Sendable () async throws -> A, _ second: @Sendable () async throws -> B
    ) async -> (Result<A, any Error>, Result<B, any Error>) {
        async let a = result(first)
        async let b = result(second)
        return await (a, b)
    }

    private static func result<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async -> Result<Value, any Error> {
        do { return .success(try await operation()) }
        catch {
            OathDiagnostics.record(error, component: "swap", operation: "background_read")
            return .failure(error)
        }
    }
}

/// All amounts are unsigned atomic units. Native balances and fees use the native token's catalog precision.
struct OathSwapBudget: Sendable {
    let asset: String
    let native: String
    let usesNativeBalance: Bool

    static func minimum(_ a: String, _ b: String) -> String { EVMSendAmount.less(a, b) ? a : b }

    static func scale(_ amount: String, from: Int, to: Int, roundUp: Bool = false) throws -> String {
        _ = try EVMSendAmount.checked(amount)
        guard (0...255).contains(from), (0...255).contains(to) else { throw OathSwapFailure.changed }
        guard amount != "0", from != to else { return amount }
        if from < to { return try EVMSendAmount.checked(amount + String(repeating: "0", count: to - from)) }
        let places = from - to
        let whole = amount.count > places ? String(amount.dropLast(places)) : "0"
        return roundUp && amount.suffix(places).contains(where: { $0 != "0" }) ? try EVMSendAmount.add(whole, "1") : whole
    }

    func capacity(fee: String, nativeExtra: String, assetExtra: String) throws -> String {
        let networkCost = try EVMSendAmount.add(fee, nativeExtra)
        guard !EVMSendAmount.less(native, networkCost) else { throw SendFeeFundingError.insufficientNativeBalance }
        let available = usesNativeBalance ? Self.minimum(asset, native) : asset
        let deductions = try EVMSendAmount.add(assetExtra, usesNativeBalance ? networkCost : "0")
        guard EVMSendAmount.less(deductions, available) else { return "0" }
        return try EVMSendAmount.subtract(available, deductions)
    }

    /// Gas-object chains expose the authorized budget in the unsigned transaction.
    /// Max needs the affordable input before simulation can debit that budget.
    func checkGasBudget(_ amount: String, fee: String, extras: (native: String, asset: String), measuringMaximum: Bool) throws {
        if measuringMaximum, usesNativeBalance {
            let maximum = try capacity(fee: fee, nativeExtra: extras.native, assetExtra: extras.asset)
            if EVMSendAmount.less(maximum, amount) { throw OathSwapFundingError.measuredCapacity(maximum) }
        }
        try checkPayment(amount, fee: fee, extras: extras)
    }

    /// An allowance read can observe a newer token balance than the portfolio read.
    /// Only Max can request a smaller input. The replacement is checked again.
    static func checkApprovalBalance(_ balance: String, input: String, extra: String, measuringMaximum: Bool) throws {
        let required = try EVMSendAmount.add(input, extra)
        guard EVMSendAmount.less(balance, required) else { return }
        if measuringMaximum, EVMSendAmount.less(extra, balance) {
            throw OathSwapFundingError.measuredCapacity(try EVMSendAmount.subtract(balance, extra))
        }
        throw OathSwapFundingError.noSpendableAmount
    }

    func checkPayment(_ amount: String, fee: String, extras: (native: String, asset: String)) throws {
        guard !EVMSendAmount.less(asset, amount) else { throw OathSwapFundingError.noSpendableAmount }
        let remaining = try capacity(fee: fee, nativeExtra: extras.native, assetExtra: extras.asset)
        guard !EVMSendAmount.less(remaining, amount) else {
            if usesNativeBalance, remaining != "0" { throw OathSwapFundingError.amountNeedsFeeReserve }
            if usesNativeBalance { throw SendFeeFundingError.insufficientNativeBalance }
            throw OathSwapFundingError.noSpendableAmount
        }
    }
}

enum OathSwapMaximum {
    enum Assessment {
        case requote(String)
        case reviewed(capacity: String)
    }

    static func quoted(source: OathSwapAsset, funds: OathSwapBudget, upTo ceiling: String? = nil, isolation: isolated (any Actor)? = #isolation,
                       quoteFor: (String) async throws -> OathLiFiQuote,
                       fundingFee: (String, OathLiFiQuote) async throws -> String) async throws -> String {
        try await quoted(source: source, funds: funds, upTo: ceiling, isolation: isolation, quoteFor: quoteFor) { amount, quote in
            (try await fundingFee(amount, quote), quote)
        }
    }

    static func quoted(source: OathSwapAsset, funds: OathSwapBudget, upTo ceiling: String? = nil, isolation: isolated (any Actor)? = #isolation,
                       quoteFor: (String) async throws -> OathLiFiQuote,
                       checkedFee: (String, OathLiFiQuote) async throws -> (fee: String, quote: OathLiFiQuote)) async throws -> String {
        let limit = OathSwapBudget.minimum(funds.asset, try ceiling.map(EVMSendAmount.checked) ?? funds.asset)
        var providerLimit = limit
        return try await resolve(upTo: limit, canProbe: source.isNative) { amount, first in
            let quote: OathLiFiQuote
            do {
                quote = try await quoteFor(amount)
            } catch OathSwapFundingError.measuredCapacity(let capacity) {
                providerLimit = OathSwapBudget.minimum(providerLimit, capacity)
                return .requote(capacity)
            } catch OathSwapFundingError.bitcoinFeeReserve(let satoshis) {
                let capacity = try funds.capacity(fee: String(satoshis), nativeExtra: "0", assetExtra: "0")
                // A provider can select fewer inputs than the wallet currently sees.
                // Fall back to bounded probes if its fee alone cannot explain the shortfall.
                guard EVMSendAmount.less(capacity, amount) else { throw OathSwapFundingError.bitcoinFeeReserve(satoshis) }
                return .requote(capacity)
            }
            let extra = try quote.extraSourceCosts(source)
            let beforeGas = try funds.capacity(fee: "0", nativeExtra: extra.native, assetExtra: extra.asset)
            if EVMSendAmount.less(beforeGas, amount) { return .requote(beforeGas) }
            // EVM can measure the actual payable call without charging gas during
            // estimation. An advertised hint can consume almost the whole balance
            // and produce an unusably small quote even when the real fee fits.
            if first, source.isNative, source.network.family != "EVM" {
                let hint = try quote.sourceGasHint(source.network)
                if hint != "0", EVMSendAmount.less(hint, beforeGas) {
                    let probe = try EVMSendAmount.subtract(beforeGas, hint)
                    if EVMSendAmount.less(probe, amount) { return .requote(probe) }
                }
            }
            let checked: (fee: String, quote: OathLiFiQuote)
            do {
                checked = try await checkedFee(amount, quote)
            } catch OathSwapFundingError.measuredCapacity(let capacity) {
                providerLimit = OathSwapBudget.minimum(providerLimit, capacity)
                return .requote(capacity)
            } catch let measured as EVMSwapFeeShortfall {
                let fee = try OathSwapBudget.scale(String(measured.fee), from: 18, to: source.network.nativeToken.decimals, roundUp: true)
                let cap = try funds.capacity(fee: fee, nativeExtra: extra.native, assetExtra: extra.asset)
                guard EVMSendAmount.less(cap, amount) else { throw SendFeeFundingError.insufficientNativeBalance }
                return .requote(cap)
            }
            let checkedExtra = try checked.quote.extraSourceCosts(source)
            let capacity = try funds.capacity(fee: checked.fee, nativeExtra: checkedExtra.native, assetExtra: checkedExtra.asset)
            return .reviewed(capacity: OathSwapBudget.minimum(capacity, providerLimit))
        }
    }

    /// A provider may need a smaller amount to construct its first transaction (e.g. to select Bitcoin inputs).
    /// A discovery probe is never presented without a fresh review of the amount actually placed in the field.
    static func resolve(upTo ceiling: String, canProbe: Bool, isolation: isolated (any Actor)? = #isolation,
                        assess: (String, Bool) async throws -> Assessment) async throws -> String {
        guard try EVMSendAmount.checked(ceiling) != "0" else { throw OathSwapFundingError.noSpendableAmount }
        var candidate = ceiling
        var reviewedLower: String?
        var failedUpper: String?
        var triedCapacity = false
        for attempt in 0..<9 {
            try Task.checkCancellation()
            do {
                let observation = try await assess(candidate, attempt == 0)
                try Task.checkCancellation()
                switch observation {
                case .requote(let lower):
                    guard try EVMSendAmount.checked(lower) != "0", EVMSendAmount.less(lower, candidate) else {
                        throw OathSwapFundingError.noSpendableAmount
                    }
                    candidate = lower
                case .reviewed(let capacity):
                    let affordable = OathSwapBudget.minimum(ceiling, try EVMSendAmount.checked(capacity))
                    guard affordable != "0" else { throw OathSwapFundingError.noSpendableAmount }
                    if EVMSendAmount.less(affordable, candidate) {
                        candidate = affordable
                        triedCapacity = true
                        continue
                    }
                    reviewedLower = candidate
                    guard EVMSendAmount.less(candidate, affordable), attempt < 8 else { return candidate }
                    if let upper = failedUpper, EVMSendAmount.less(candidate, upper), !EVMSendAmount.less(affordable, upper) {
                        // Keep the last attempt for rechecking a known affordable input if a larger probe fails.
                        guard attempt < 7 else { return candidate }
                        let next = try midpoint(candidate, upper)
                        guard next != candidate else { return candidate }
                        candidate = next
                    } else if !triedCapacity {
                        candidate = affordable
                        triedCapacity = true
                    } else {
                        return candidate
                    }
                }
            } catch {
                // diagnostics: swap-maximum-probe. Only typed route/funding outcomes can trigger a new quote.
                // Unrelated failures propagate and the last attempt must pass a fresh review.
                try Task.checkCancellation()
                guard canProbe, attempt < 8, allowsSmallerProbe(error) else { throw error }
                failedUpper = candidate
                if let lower = reviewedLower, EVMSendAmount.less(lower, candidate) {
                    let reserved = try EVMSendAmount.subtract(ceiling, candidate)
                    let interval = try EVMSendAmount.subtract(candidate, lower)
                    if attempt == 7 {
                        candidate = lower
                    } else if triedCapacity, reserved != "0", EVMSendAmount.less(reserved, halve(interval)),
                              error as? OathSwapFundingError == .amountNeedsFeeReserve ||
                              error as? SuiSendError == .insufficientGas || error as? SuiSendError == .insufficientFunds {
                        // The near-full input failed coin selection. Grow its measured
                        // reserve before dropping toward a much smaller discovery quote.
                        candidate = try EVMSendAmount.subtract(candidate, reserved)
                    } else {
                        candidate = try midpoint(lower, candidate)
                    }
                } else {
                    guard attempt < 3 else { throw error }
                    candidate = halve(candidate)
                    guard candidate != "0" else { throw error }
                    triedCapacity = false
                }
            }
        }
        throw OathSwapFailure.changed
    }

    private static func midpoint(_ lower: String, _ upper: String) throws -> String {
        try EVMSendAmount.add(lower, halve(EVMSendAmount.subtract(upper, lower)))
    }

    private static func halve(_ amount: String) -> String {
        var carry: UInt8 = 0
        var digits: [UInt8] = []
        for digit in amount.utf8 {
            let value = carry * 10 + (digit - 48)
            if value >= 2 || !digits.isEmpty { digits.append(48 + value / 2) }
            carry = value % 2
        }
        return digits.isEmpty ? "0" : String(decoding: digits, as: UTF8.self)
    }

    private static func allowsSmallerProbe(_ error: any Error) -> Bool {
        if case OathSwapFundingError.bitcoinFeeReserve = error { return true }
        return error as? OathSwapFundingError == .amountNeedsFeeReserve || error is SendFeeFundingError ||
        error as? OathSwapFailure == .noRoute || error as? OathSwapRouteIssue == .tooHigh ||
        error as? EVMSendFeeFailure == .gasLimitTooHigh ||
        error as? EVMSendError == .insufficientFunds || error as? TronSendError == .insufficientFunds ||
        error as? StellarSendError == .insufficientFunds || error as? SuiSendError == .simulationFailed ||
        error as? SuiSendError == .insufficientFunds || error as? SuiSendError == .insufficientGas
    }
}

enum OathSwapFundingError: Error, Equatable, DiagnosticControlFlowError {
    case noSpendableAmount, amountNeedsFeeReserve
    case bitcoinFeeReserve(UInt64)
    case measuredCapacity(String)
    // Wallet checks and an explicit provider funding rejection are expected form outcomes.
    var isExpectedDiagnosticControlFlow: Bool { true }
}

extension OathLiFiQuote {
    /// These costs are explicitly charged on top of the input. Destination fees and fees already taken
    /// from the quoted amount must not be subtracted from the source wallet a second time.
    func extraSourceCosts(_ source: OathSwapAsset) throws -> (native: String, asset: String) {
        var native = "0", asset = "0"
        let network = source.network
        for cost in estimate.feeCosts ?? [] where !cost.included && cost.token.chainId == network.id {
            if network.isNative(cost.token.address) {
                guard cost.token.decimals == network.nativeToken.decimals else { throw OathSwapFailure.changed }
                native = try EVMSendAmount.add(native, cost.amount)
            } else if network.addressKey(cost.token.address) == network.addressKey(source.token.address) {
                guard cost.token.decimals == source.token.decimals else { throw OathSwapFailure.changed }
                asset = try EVMSendAmount.add(asset, cost.amount)
            }
        }
        return (native, asset)
    }

    func sourceGasHint(_ network: OathSwapNetwork) throws -> String {
        if network.family == "EVM", let gas = transactionRequest?.gasLimit, let price = transactionRequest?.gasPrice {
            let wei = try EVMSendAmount.multiply(AnkrQuantity.decimal(gas), AnkrQuantity.decimal(price))
            return try OathSwapBudget.scale(wei, from: 18, to: network.nativeToken.decimals, roundUp: true)
        }
        var sum = "0"
        for gas in estimate.gasCosts ?? [] where gas.type == "SEND" && gas.token.chainId == network.id &&
            network.isNative(gas.token.address) && gas.token.decimals == network.nativeToken.decimals {
            sum = try EVMSendAmount.add(sum, gas.amount)
        }
        return sum
    }

    /// Same envelope used at route consent for a leg that cannot yet be simulated.
    func deferredGasBudget(on network: OathSwapNetwork) throws -> String {
        let fee = try sourceGasHint(network)
        guard fee != "0" else { throw OathSwapFailure.unsupported }
        return try EVMSendAmount.multiply(fee, "4")
    }

    func evmGasLimit(for type: String, network: OathSwapNetwork) throws -> UInt64? {
        let matching = estimate.gasCosts?.filter { $0.type == type && $0.token.chainId == network.id && network.isNative($0.token.address) } ?? []
        var limits = matching.compactMap(\.limit)
        if type == "SEND", let transactionLimit = transactionRequest?.gasLimit { limits.append(transactionLimit) }
        return try limits.map {
            guard let gas = UInt64(try AnkrQuantity.decimal($0)), gas > 0 else { throw OathSwapFailure.changed }
            return gas
        }.max()
    }
}
