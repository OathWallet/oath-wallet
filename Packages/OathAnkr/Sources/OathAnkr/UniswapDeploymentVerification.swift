import Foundation
import OathDiagnostics

extension EVMSendClient {
    /// Even an allowlisted deployment must exist on the selected network before
    /// the app can offer its transaction or grant an exact token allowance.
    public func verifyUniswapDeployment(_ target: String) async throws {
        guard AnkrQuantity.address(target) else { throw EVMSendError.changed }
        let bytecode = try await rpc("eth_getCode", [.string(target), .string("latest")])
        guard let code = bytecode.string, code.count > 2 else { throw EVMSendError.changed }
    }
    /// Legacy v1 exchanges are factory-created rather than a shared router. Bind the
    /// exact token to the historical Ethereum factory before granting any allowance.
    public func verifyUniswapV1Exchange(_ exchange: String, token: String) async throws {
        try await OathDiagnostics.withChain(network.rawValue) {
            guard network == .ethereum, AnkrQuantity.address(exchange), AnkrQuantity.address(token) else { throw EVMSendError.wrongNetwork }
            let factory = "0xc0a47dfe034b400b47bdad5fecda2621de6c4d95"
            let data = "0x06f2bf62" + String(repeating: "0", count: 24) + token.dropFirst(2).lowercased()
            let reply = try await call(factory, data, .string("latest"))
            guard let raw = reply.string, raw.count == 66, raw.dropFirst(2).prefix(24).allSatisfy({ $0 == "0" }),
                  "0x" + raw.suffix(40).lowercased() == exchange.lowercased() else { throw EVMSendError.changed }
            let bytecode = try await rpc("eth_getCode", [.string(exchange), .string("latest")])
            guard let code = bytecode.string, code.count > 2 else { throw EVMSendError.changed }
        }
    }
}
