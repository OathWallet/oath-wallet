import Foundation
import OathAnkr

/// Build both calls exclusively from a validated provider quote. The same paths are exercised by the host execution checks.
struct OathLiFiEVMTransaction {
    let swap: WalletConnectEVMRequest
    let spend: EVMSwapSpend
    let allowance: WalletConnectEVMRequest?
    let reset: WalletConnectEVMRequest?

    init(quote: OathLiFiQuote, intent: OathLiFiIntent) throws {
        try quote.validate(intent)
        guard let tx = quote.transactionRequest else { throw OathSwapFailure.unsupported }
        let owner = intent.sender, chain = intent.source.network.id
        guard let to = tx.to, let rawValue = tx.value else { throw OathSwapFailure.changed }
        let value = try AnkrQuantity.decimal(rawValue)
        // Native bridge fees can be additional to the input. Bound value to the disclosed fee list.
        let includedNative = quote.uniswap != nil ? OathUniswapQuote.nativeValue(intent.source) : intent.source.isNative && intent.source.token.address.lowercased() == EVMPermissionRemoval.zero
        let inputValue = includedNative ? try OathSwapBudget.scale(intent.amount, from: intent.source.token.decimals, to: 18) : "0"
        let extra = try quote.extraSourceCosts(intent.source)
        let feeValue = try OathSwapBudget.scale(extra.native, from: intent.source.network.nativeToken.decimals, to: 18)
        let cap = try EVMSendAmount.add(inputValue, feeValue)
        guard !EVMSendAmount.less(cap, value), !EVMSendAmount.less(value, inputValue) else { throw OathSwapFailure.changed }
        let call = try Self.request(owner: owner, target: to, value: value, data: tx.data, chain: chain)
        swap = call
        spend = includedNative ? .native : .token(
            reference: try EVMSendIdentity.address(intent.source.token.address),
            amount: try EVMSendAmount.add(intent.amount, extra.asset))
        if includedNative || quote.uniswap?.version == "unwrap" { allowance = nil; reset = nil; return }
        (allowance, reset) = try Self.approvals(quote: quote, intent: intent)
    }

    static func approvals(quote: OathLiFiQuote, intent: OathLiFiIntent) throws -> (approve: WalletConnectEVMRequest, reset: WalletConnectEVMRequest) {
        let source = intent.source
        if quote.uniswap != nil || quote.thorchain != nil {
            try quote.validate(intent)
            guard let spender = quote.transactionRequest?.to, quote.estimate.approvalAddress?.lowercased() == spender.lowercased() else { throw OathSwapFailure.changed }
            return (try approvalRequest(token: source.token.address, owner: intent.sender, spender: spender, amount: intent.amount, chain: source.network.id),
                    try approvalRequest(token: source.token.address, owner: intent.sender, spender: spender, amount: "0", chain: source.network.id))
        }
        guard let spender = quote.estimate.approvalAddress, let router = source.network.diamondAddress,
              spender.caseInsensitiveCompare(router) == .orderedSame else { throw OathSwapFailure.unsupported }
        let amount = try EVMSendAmount.add(intent.amount, quote.extraSourceCosts(source).asset)
        return (try approvalRequest(token: source.token.address, owner: intent.sender, spender: spender, amount: amount, chain: source.network.id),
                try approvalRequest(token: source.token.address, owner: intent.sender, spender: spender, amount: "0", chain: source.network.id))
    }

    private static func request(owner: String, target: String, value: String, data: String, chain: UInt64) throws -> WalletConnectEVMRequest {
        let params = [["from": owner, "to": target, "value": try EVMSendAmount.hex(value), "data": data, "chainId": "0x" + String(chain, radix: 16)]]
        return try WalletConnectEVMRequest(params: JSONEncoder().encode(params), account: owner, chainID: chain)
    }

    private static func approvalRequest(token: String, owner: String, spender: String, amount: String, chain: UInt64) throws -> WalletConnectEVMRequest {
        guard AnkrQuantity.address(spender), spender != EVMPermissionRemoval.zero else { throw OathSwapFailure.changed }
        let amountHex = try EVMSendAmount.hex(amount).dropFirst(2)
        let data = "0x095ea7b3" + String(repeating: "0", count: 24) + spender.dropFirst(2).lowercased() + String(repeating: "0", count: 64 - amountHex.count) + amountHex
        return try request(owner: owner, target: token, value: "0", data: data, chain: chain)
    }

}
