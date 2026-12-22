import CryptoKit
import Foundation
import OathAnkr
import OathDiagnostics

/// Public contract identities only. The Trading API credential never enters the app.
enum OathUniswapDeployments {
    struct Manifest: Decodable { let records: [Record]; let tokens: [OathLiFiToken]? }
    struct Record: Decodable { let chainId: UInt64; let contract, address: String }
    static let chainIDs: Set<UInt64> = [1, 10, 56, 100, 130, 137, 143, 196, 314, 480, 999, 1329, 4663, 5042,
                                      8453, 42161, 42220, 43114, 59144, 99901, 167000, 534352]
    static let apiChainIDs = chainIDs.subtracting([100, 314, 999, 1329, 167000, 534352])
    static let manifest: Manifest? = {
        guard let url = Bundle.main.url(forResource: "UniswapDeployments", withExtension: "json") else { return nil }
        return OathDiagnostics.attempt("load_uniswap_deployments") {
            try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        }
    }()
    static var records: [Record] { manifest?.records ?? [] }
    static func tokens(chain: UInt64) -> [OathLiFiToken] { manifest?.tokens?.filter { $0.chainId == chain } ?? [] }
    static func address(_ contract: String, chain: UInt64) -> String? {
        records.first { $0.chainId == chain && $0.contract == contract }?.address.lowercased()
    }
    static func networks(evm: [UInt64: OathImportChain]) -> [OathSwapNetwork] {
        EVMSendNetwork.allCases.compactMap { entry in
            guard !entry.isTestnet, chainIDs.contains(entry.chainID), let chain = evm[entry.chainID], chain.isEnabled else { return nil }
            let reference = entry.chainID == 42220 ? "0x471ece3750da237f93b8e339c536989b8978a438"
                : entry.chainID == 5042 ? "0x3600000000000000000000000000000000000000" : EVMPermissionRemoval.zero
            return .init(id: entry.chainID, chain: chain, family: "EVM",
                         nativeToken: .init(chainId: entry.chainID, address: reference, symbol: entry.symbol,
                                            name: chain.name, decimals: entry.chainID == 5042 ? 6 : 18, logoURI: nil, verificationStatus: "verified"))
        }
    }
}

struct OathUniswapQuote: Decodable, Sendable {
    let version: String
    let deadline: UInt64
    // Established by the native RPC client, never accepted from the gateway JSON.
    var verifiedV1Exchange: String? = nil
    private enum CodingKeys: String, CodingKey { case version, deadline }

    /// EVM transaction value is always wei, even when a catalog represents a native
    /// asset through its ERC-20 alias with a different precision (for example Arc).
    static func nativeValue(_ asset: OathSwapAsset) -> Bool {
        // Celo's Trading API uses its native coin's spendable ERC-20 interface.
        // Arc instead pays value in wei even though its wallet catalog uses 6 decimals.
        asset.isNative && asset.network.id != 42220
    }

    static func wireAmount(_ amount: String, asset: OathSwapAsset) throws -> String {
        try OathSwapBudget.scale(amount, from: asset.token.decimals, to: nativeValue(asset) ? 18 : asset.token.decimals)
    }

    func rebind(_ raw: OathLiFiQuote, intent: OathLiFiIntent) throws -> OathLiFiQuote {
        let source = intent.source, destination = intent.destination, network = source.network
        let inputDecimals = Self.nativeValue(source) ? 18 : source.token.decimals
        let outputDecimals = Self.nativeValue(destination) ? 18 : destination.token.decimals
        guard raw.action.fromToken.address.lowercased() == (Self.nativeValue(source) ? EVMPermissionRemoval.zero : source.token.address.lowercased()),
              raw.action.toToken.address.lowercased() == (Self.nativeValue(destination) ? EVMPermissionRemoval.zero : destination.token.address.lowercased()),
              raw.action.fromToken.decimals == inputDecimals, raw.action.toToken.decimals == outputDecimals,
              raw.action.fromAmount == (try Self.wireAmount(intent.amount, asset: source)),
              raw.estimate.fromAmount == raw.action.fromAmount,
              raw.estimate.feeCosts?.isEmpty != false else { throw OathSwapFailure.changed }
        let gas = try raw.estimate.gasCosts?.map { cost -> OathLiFiQuote.Estimate.Gas in
            guard cost.token.chainId == network.id, cost.token.address == EVMPermissionRemoval.zero,
                  cost.token.decimals == 18 else { throw OathSwapFailure.changed }
            return .init(type: cost.type, amount: try OathSwapBudget.scale(cost.amount, from: 18, to: network.nativeToken.decimals, roundUp: true),
                         limit: cost.limit, token: .init(chainId: network.id, address: network.nativeToken.address, decimals: network.nativeToken.decimals))
        }
        let estimate = OathLiFiQuote.Estimate(fromAmount: intent.amount,
            toAmount: try OathSwapBudget.scale(raw.estimate.toAmount, from: outputDecimals, to: destination.token.decimals),
            toAmountMin: try OathSwapBudget.scale(raw.estimate.toAmountMin, from: outputDecimals, to: destination.token.decimals),
            approvalAddress: raw.estimate.approvalAddress, feeCosts: [], gasCosts: gas,
            fromAmountUSD: raw.estimate.fromAmountUSD, toAmountUSD: raw.estimate.toAmountUSD)
        return .init(tool: raw.tool, action: .init(fromChainId: raw.action.fromChainId, toChainId: raw.action.toChainId,
            fromToken: .init(chainId: raw.action.fromToken.chainId, address: source.token.address, decimals: source.token.decimals, priceUSD: raw.action.fromToken.priceUSD),
            toToken: .init(chainId: raw.action.toToken.chainId, address: destination.token.address, decimals: destination.token.decimals, priceUSD: raw.action.toToken.priceUSD),
            fromAddress: raw.action.fromAddress, toAddress: raw.action.toAddress, fromAmount: intent.amount),
            estimate: estimate, transactionRequest: raw.transactionRequest, executionType: raw.executionType, uniswap: self)
    }

    func validate(_ quote: OathLiFiQuote, intent: OathLiFiIntent,
                  deployment: (String, UInt64) -> String? = { OathUniswapDeployments.address($0, chain: $1) }) throws {
        let chain = intent.source.network.id
        guard intent.source.network.family == "EVM", chain == intent.destination.network.id,
              ["api", "v1", "v2", "v3", "v4", "wrap", "unwrap"].contains(version), quote.tool == "uniswap-" + version,
              let tx = quote.transactionRequest, tx.chainId == chain, tx.from?.lowercased() == intent.sender.lowercased(),
              let target = tx.to?.lowercased(), let value = tx.value,
              try AnkrQuantity.decimal(value) == (Self.nativeValue(intent.source) ? OathSwapBudget.scale(intent.amount, from: intent.source.token.decimals, to: 18) : "0"),
              deadline > UInt64(Date.now.timeIntervalSince1970), deadline <= UInt64(Date.now.timeIntervalSince1970) + 3600,
              tx.data.utf8.count <= 250_000 else { throw OathSwapFailure.changed }
        let expected: String?
        switch version {
        case "api", "v4": expected = deployment(Self.nativeValue(intent.source) ? "UniversalRouter#v2.1.2" : "SwapProxy", chain)
        case "v2": expected = deployment("UniswapV2Router02", chain)
        case "v3": expected = deployment("SwapRouter02", chain)
        case "wrap", "unwrap": expected = deployment("WrappedNative", chain)
        case "v1": expected = chain == 1 ? verifiedV1Exchange : nil
        default: expected = nil
        }
        guard let expected, target == expected.lowercased(), AnkrQuantity.address(target),
              (Self.nativeValue(intent.source) || version == "unwrap") ? quote.estimate.approvalAddress == nil : quote.estimate.approvalAddress?.lowercased() == target else { throw OathSwapFailure.changed }
        try OathUniswapCalldata.validate(tx.data, metadata: self, intent: intent, minimum: quote.estimate.toAmountMin,
                                        router: deployment("UniversalRouter#v2.1.2", chain), target: target,
                                        wrappingHook: deployment("WETHHook", chain), wrappedNative: deployment("WrappedNative", chain))
    }
}
