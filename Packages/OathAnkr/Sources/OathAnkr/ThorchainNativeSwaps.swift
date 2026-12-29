import Foundation
import OathDiagnostics

/// Public THORNode reads only. The wallet builds all signing payloads locally.
extension ThorchainClient {
    public struct SwapMarkets: Sendable {
        public let pools, inbounds, vaults, mimir: SolanaJSON
        public init(pools: SolanaJSON, inbounds: SolanaJSON, vaults: SolanaJSON, mimir: SolanaJSON) {
            self.pools = pools
            self.inbounds = inbounds
            self.vaults = vaults
            self.mimir = mimir
        }
    }

    public func swapMarkets() async throws -> SwapMarkets {
        try await OathDiagnostics.$operationID.withValue(OathDiagnostics.operationID ?? UUID()) {
            async let pools = read(Self.node, path: "thorchain/pools")
            async let inbounds = read(Self.node, path: "thorchain/inbound_addresses")
            async let vaults = read(Self.node, path: "thorchain/vaults/asgard")
            async let mimir = read(Self.node, path: "thorchain/mimir")
            return try await SwapMarkets(pools: pools, inbounds: inbounds, vaults: vaults, mimir: mimir)
        }
    }

    public func nativeSwapQuote(from source: ThorchainSwapAsset, to destination: ThorchainSwapAsset,
                                amount: String, recipient: String) async throws -> SolanaJSON {
        try await ThorchainSwapQuotePacer.shared.wait()
        return try await read(Self.node, path: "thorchain/quote/swap", query: [
            .init(name: "from_asset", value: source.id), .init(name: "to_asset", value: destination.id),
            .init(name: "amount", value: amount), .init(name: "destination", value: recipient),
            .init(name: "liquidity_tolerance_bps", value: "50"), .init(name: "streaming_interval", value: "0"),
            .init(name: "streaming_quantity", value: "1")
        ], emptyOnHTTP: 400) // THORNode declines an unfillable swap simulation.
    }

    public func nativeSwapStatus(hash: String) async throws -> SolanaJSON {
        let id = hash.hasPrefix("0x") ? String(hash.dropFirst(2)) : hash
        let hex = id.count == 64 && id.allSatisfy({ $0.isASCII && $0.isHexDigit })
        guard hex || SolanaIdentity.isSignature(id) else { throw ThorchainError.malformed }
        // A new deposit can be confirmed locally before THORNode indexes it.
        return try await read(Self.node, path: "thorchain/tx/status/" + (hex ? id.uppercased() : id), emptyOnHTTP: 404)
    }
}
