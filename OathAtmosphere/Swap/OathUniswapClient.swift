import CryptoKit
import Foundation
import OathAnkr
import OathDiagnostics

actor OathUniswapClient {
    static let shared = OathUniswapClient()
    // Independent installation proof. This key has no wallet or transaction authority.
    private let identity = Curve25519.Signing.PrivateKey()
    private let session: URLSession
    private let origin: URL
    private let flights = OathSwapReadFlights<String, OathLiFiQuote>()
    private var cache: [String: (Date, OathLiFiQuote)] = [:]

    init(origin: URL = URL(string: "https://oath-uniswap-swap.thuglifex.workers.dev")!, session: URLSession? = nil) {
        self.origin = origin
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 22
        configuration.urlCache = nil
        self.session = session ?? URLSession(configuration: configuration)
    }

    func quote(_ intent: OathLiFiIntent, pinned: String? = nil) async throws -> OathLiFiQuote {
        // Unsupported chains/pairs are not failed route discovery.
        for network in [intent.source.network, intent.destination.network] where !OathUniswapDeployments.chainIDs.contains(network.id) {
            throw OathSwapRouteIssue.unsupportedProviderNetwork(network: network.chain.name, provider: "Uniswap")
        }
        guard intent.source.network.id == intent.destination.network.id else {
            throw OathSwapRouteIssue.unsupportedBridge(provider: "Uniswap")
        }
        let key = [String(intent.source.network.id), intent.source.id, intent.destination.id, intent.sender.lowercased(),
                   intent.recipient.lowercased(), intent.amount, String(intent.source.token.decimals),
                   String(intent.destination.token.decimals), pinned ?? ""].joined(separator: ":")
        let quote: OathLiFiQuote
        if let saved = cache[key], Date.now.timeIntervalSince(saved.0) < 12 { quote = saved.1 }
        else {
            // Discovery is shared; each observer owns its approved payout floor.
            // A stricter observer must neither poison another read nor inherit
            // the looser minimum of the observer that started the request.
            quote = try await flights.read(key) { try await self.fetch(intent.withMinimum("0"), pinned: pinned, key: key) }
        }
        try Task.checkCancellation()
        try quote.validate(intent.withMinimum(quote.estimate.toAmountMin))
        if EVMSendAmount.less(quote.estimate.toAmountMin, intent.minimum) { throw OathSwapRouteIssue.priceChanged }
        return quote
    }

    private func fetch(_ intent: OathLiFiIntent, pinned: String?, key: String) async throws -> OathLiFiQuote {
        try await OathDiagnostics.withChain(intent.source.network.chain.id) {
            try await OathDiagnostics.$operationID.withValue(UUID()) {
                do {
                    struct Request: Encodable {
                        let chainId: UInt64
                        let tokenIn, tokenOut, amount, sender, recipient: String
                        let decimalsIn, decimalsOut: Int
                        let pinned: String?
                    }
                    let source = intent.source, destination = intent.destination
                    let body = try JSONEncoder().encode(Request(chainId: source.network.id,
                        tokenIn: OathUniswapQuote.nativeValue(source) ? EVMPermissionRemoval.zero : source.token.address,
                        tokenOut: OathUniswapQuote.nativeValue(destination) ? EVMPermissionRemoval.zero : destination.token.address,
                        amount: OathUniswapQuote.wireAmount(intent.amount, asset: source), sender: intent.sender, recipient: intent.recipient,
                        decimalsIn: OathUniswapQuote.nativeValue(source) ? 18 : source.token.decimals, decimalsOut: OathUniswapQuote.nativeValue(destination) ? 18 : destination.token.decimals, pinned: pinned))
                    let timestamp = String(UInt64(Date.now.timeIntervalSince1970)), nonce = UUID().uuidString.lowercased()
                    let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
                    let message = Data("oath-uniswap-v1\nPOST\n/quote\n\(timestamp)\n\(nonce)\n\(hash)".utf8)
                    var request = URLRequest(url: origin.appendingPathComponent("quote"))
                    request.httpMethod = "POST"; request.httpBody = body
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue(identity.publicKey.rawRepresentation.base64EncodedString(), forHTTPHeaderField: "x-oath-client")
                    request.setValue(try identity.signature(for: message).base64EncodedString(), forHTTPHeaderField: "x-oath-signature")
                    request.setValue(timestamp, forHTTPHeaderField: "x-oath-time")
                    request.setValue(nonce, forHTTPHeaderField: "x-oath-nonce")
                    let (data, response) = try await DiagnosticHTTP.data(for: request, session: session)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, data.count <= 500_000 else { throw OathSwapFailure.changed }
                    // No-route is an expected quote outcome. Report all other failures with status only.
                    if DiagnosticHTTP.expectedUniswapNoQuote(data, status: http.statusCode, request: request) { throw OathSwapFailure.noRoute }
                    if http.statusCode != 200 {
                        struct Rejection: Decodable { let code: String; let providerStatus: Int? }
                        if let failure = try? JSONDecoder().decode(Rejection.self, from: data),
                           !failure.code.isEmpty, failure.code.utf8.count <= 64,
                           failure.code.utf8.allSatisfy({ (65...90).contains($0) || $0 == 95 }) {
                            var context = ["stage": "quote", "reason": failure.code, "http_status": String(http.statusCode)]
                            if let status = failure.providerStatus, (100...599).contains(status) { context["cause_status"] = String(status) }
                            OathDiagnostics.record(URLError(.badServerResponse), component: "swap", operation: "uniswap_provider_response", context: context)
                            if failure.code == "UNSUPPORTED_CHAIN" {
                                throw OathSwapRouteIssue.unsupportedProviderNetwork(network: source.network.chain.name, provider: "Uniswap")
                            }
                        }
                    }
                    if http.statusCode == 429 { throw OathSwapRouteIssue.rateLimited }
                    guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
                    struct Response: Decodable { let uniswap: OathUniswapQuote; let diagnostics: [String]? }
                    let envelope = try JSONDecoder().decode(Response.self, from: data)
                    for code in (envelope.diagnostics ?? []).prefix(2) where ["PROVIDER_FALLBACK", "RPC_FALLBACK"].contains(code) {
                        OathDiagnostics.record(URLError(.badServerResponse), component: "swap", operation: "uniswap_provider_fallback",
                                               context: ["stage": "quote", "reason": code])
                    }
                    var metadata = envelope.uniswap
                    let raw = try JSONDecoder().decode(OathLiFiQuote.self, from: data)
                    guard let target = raw.transactionRequest?.to,
                          let network = EVMSendNetwork.allCases.first(where: { $0.chainID == source.network.id }) else { throw OathSwapFailure.changed }
                    let client = try await OathEVMSendService.shared.connection(network)
                    if metadata.version == "v1" {
                        let token = OathUniswapQuote.nativeValue(source) ? destination.token.address : source.token.address
                        try await client.verifyUniswapV1Exchange(target, token: token)
                        metadata.verifiedV1Exchange = target.lowercased()
                    }
                    let rebound = try metadata.rebind(raw, intent: intent)
                    try rebound.validate(intent.withMinimum(rebound.estimate.toAmountMin))
                    if let pinned, metadata.version != pinned,
                       !(pinned == "api" && ["wrap", "unwrap"].contains(metadata.version)) { throw OathSwapFailure.changed }
                    if EVMSendAmount.less(rebound.estimate.toAmountMin, intent.minimum) { throw OathSwapRouteIssue.priceChanged }
                    if metadata.version != "v1" {
                        try await client.verifyUniswapDeployment(target)
                    }
                    if cache.count >= 24 { cache.removeValue(forKey: cache.min { $0.value.0 < $1.value.0 }!.key) }
                    cache[key] = (.now, rebound)
                    return rebound
                } catch {
                    if !OathDiagnostics.isExpectedCancellation(error), error as? OathSwapFailure != .noRoute {
                        OathDiagnostics.record(error, component: "swap", operation: "uniswap_quote", context: ["stage": "quote"])
                    }
                    throw error
                }
            }
        }
    }
}
