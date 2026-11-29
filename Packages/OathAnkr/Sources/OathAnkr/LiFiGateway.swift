import Foundation
import CryptoKit

/// Client proof only. LI.FI's provider credential remains in the server secret store.
public struct LiFiGateway: Sendable {
    public static let origin = URL(string: "https://oath-lifi-swap.thuglifex.workers.dev")!
    public static let integrator = "oath"
    private let identity = Curve25519.Signing.PrivateKey()
    public init() {}
    public func authorize(_ request: inout URLRequest,
                          now: Date = .now, nonce: UUID = UUID()) throws {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let target = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let time = String(UInt64(now.timeIntervalSince1970))
        let nonce = nonce.uuidString.lowercased()
        let digest = SHA256.hash(data: request.httpBody ?? Data()).map { String(format: "%02x", $0) }.joined()
        let message = Data("oath-lifi-v1\n\(request.httpMethod ?? "GET")\n\(target)\n\(time)\n\(nonce)\n\(digest)".utf8)
        request.setValue(identity.publicKey.rawRepresentation.base64EncodedString(), forHTTPHeaderField: "x-oath-client")
        request.setValue(try identity.signature(for: message).base64EncodedString(), forHTTPHeaderField: "x-oath-signature")
        request.setValue(time, forHTTPHeaderField: "x-oath-time")
        request.setValue(nonce, forHTTPHeaderField: "x-oath-nonce")
    }
}
