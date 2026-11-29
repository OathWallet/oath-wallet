import Foundation
import OathAnkr

// This host executable uses the same quote validator and EVM call builder as the iOS SwiftUI sheet.
// VerifyLiFiTestnets feeds it independently selected accounts and tokens before testing the resulting calls.
@main struct CheckNativeLiFi {
    struct Chain: Decodable { let id: UInt64; let nativeToken: OathLiFiToken; let diamondAddress: String? }
    struct Input: Decodable {
        let source, destination: Chain
        let fromToken, toToken: OathLiFiToken
        let sender, recipient, amount, minimum: String
        let quote: OathLiFiQuote
    }
    struct Call: Encodable {
        let to, data, value: String
        init(_ request: WalletConnectEVMRequest) { to = request.recipient; data = request.call.hex; value = request.value }
    }
    struct Result: Encodable { let swap: Call; let approval, reset: Call? }
    static func transaction(_ input: Input) throws -> OathLiFiEVMTransaction {
        func asset(_ chain: Chain, _ token: OathLiFiToken) -> OathSwapAsset {
            let network = OathSwapNetwork(id: chain.id, chain: .ethereum, family: "EVM", nativeToken: chain.nativeToken, diamondAddress: chain.diamondAddress)
            return .init(network: network, token: token, walletReference: network.isNative(token.address) ? "native" : token.address)
        }
        let intent = OathLiFiIntent(source: asset(input.source, input.fromToken), destination: asset(input.destination, input.toToken),
            sender: input.sender, recipient: input.recipient, amount: input.amount, minimum: input.minimum)
        return try OathLiFiEVMTransaction(quote: input.quote, intent: intent)
    }

    /// The verifier starts Anvil, reads this process's disposable address, funds it on the fork,
    /// then sends the chosen LI.FI terms over stdin. The secret exists only in this process.
    private struct ForkTransport: AnkrTransport {
        let loopback: URL
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard request.url?.host == "fork.invalid" else { throw OathSwapFailure.changed }
            var local = request
            local.url = loopback
            // Anvil fetches untouched storage slots from the upstream archive on its first estimate.
            local.timeoutInterval = 45
            let (data, response) = try await URLSession.shared.data(for: local)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response.statusCode)
        }

        func rpc(_ method: String, _ params: [SolanaJSON]) async throws -> SolanaJSON {
            var query = URLRequest(url: URL(string: "https://fork.invalid")!)
            query.httpMethod = "POST"
            query.setValue("application/json", forHTTPHeaderField: "Content-Type")
            query.httpBody = try JSONEncoder().encode(SolanaJSON.object(["jsonrpc": .string("2.0"), "id": .number("1"),
                "method": .string(method), "params": .array(params)]))
            let (data, status) = try await send(query)
            let reply = try JSONDecoder().decode(SolanaJSON.self, from: data)
            guard status == 200, reply["error"].isNull else { throw OathSwapFailure.failed }
            return reply["result"]
        }
    }

    static func executeFork(port: UInt16) async throws {
        let transport = ForkTransport(loopback: URL(string: "http://127.0.0.1:" + String(port))!)
        let endpoint = URL(string: "https://fork.invalid")!
        guard try await transport.rpc("web3_clientVersion", []).string?.lowercased().contains("anvil") == true else { throw OathSwapFailure.unsupported }
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let owner = try EVMSendCrypto.address(privateKey: secret)
        FileHandle.standardOutput.write(Data((owner + "\n").utf8))
        while let line = readLine() {
            let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
            guard input.sender.lowercased() == owner, input.recipient.lowercased() == owner, input.source.id == input.destination.id,
                  let network = EVMSendNetwork.allCases.first(where: { $0.chainID == input.source.id && $0.isTestnet }) else { throw OathSwapFailure.unsupported }
            let client = try EVMSendClient(network: network, endpoints: [endpoint], transport: transport)
            let calls = try transaction(input)
            func send(_ request: WalletConnectEVMRequest) async throws -> String {
                let plan = try await client.quote(sender: owner, recipient: request.recipient, reference: "native", decimals: 18, amount: request.value, request: request)
                guard request.matches(plan) else { throw OathSwapFailure.changed }
                let signed = try EVMSendCrypto.sign(plan, privateKey: secret)
                let submitted = try await client.submit(signed, plan: plan, reconcileFirst: false)
                guard submitted.hash == signed.hash, [.accepted, .confirmed].contains(submitted.outcome) else { throw OathSwapFailure.failed }
                for _ in 0..<80 {
                    let receipt = try await transport.rpc("eth_getTransactionReceipt", [.string(signed.hash)])
                    if !receipt.isNull {
                        guard receipt["status"].string == "0x1", receipt["from"].string?.lowercased() == owner,
                              receipt["to"].string?.lowercased() == request.recipient.lowercased() else { throw OathSwapFailure.failed }
                        return signed.hash
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                throw URLError(.timedOut)
            }
            if let approval = calls.allowance { _ = try await send(approval) }
            let hash = try await send(calls.swap)
            FileHandle.standardOutput.write(Data((hash + "\n").utf8))
        }
    }

    static func main() async {
        do {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--execute-fork", let port = UInt16(CommandLine.arguments[2]) {
                try await executeFork(port: port)
                return
            }
            let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let calls = try transaction(input)
            let result = Result(swap: .init(calls.swap), approval: calls.allowance.map(Call.init), reset: calls.reset.map(Call.init))
            FileHandle.standardOutput.write(try JSONEncoder().encode(result))
        } catch {
            // Only print a fixed error type. RPC details can contain a signed transaction.
            FileHandle.standardError.write(Data(("Native check failed (" + String(describing: type(of: error)) + ")\n").utf8))
            Foundation.exit(1)
        }
    }
}
