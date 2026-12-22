import Foundation
import OathBitcoin

/// Only a successful, empty history lookup is evidence of an unused path.
/// Matches survive an incomplete provider response so they can still be imported.
public struct HDDiscoveryPage: Sendable {
    public var paths: [String]
    public var complete: Bool
    public init(paths: [String] = [], complete: Bool = true) {
        self.paths = paths
        self.complete = complete
    }
}

public enum HDAccountDiscovery {
    public static let addressGap = 20
    public static let accountGap = 5

    /// Keep at most limit children in flight and restore input order before applying gaps.
    public static func parallel<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], limit: Int,
        _ operation: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        try await BitcoinConcurrent.map(inputs, limit: limit, operation: operation)
    }

    public static func paths(family: HDAccountFamily, account: Int, child: Int) -> [String] {
        switch family {
        case .evm: return ["m/44'/60'/\(account)'/0/\(child)"]
        case .solana:
            let root = "m/44'/501'/\(account)'"
            return child == 0 ? [root, root + "/0'"] : [root + "/\(child)'"]
        default: return family.utxoReceivePath(account: account).map { [$0] } ?? []
        }
    }

    /// A UTXO match represents one entire HD account. Its receive/change scripts
    /// are tracked by the normal BitcoinDiscovery synchronizer once imported.
    public static func search(
        family: HDAccountFamily,
        lookup: @escaping @Sendable (_ account: Int, _ children: Range<Int>) async throws -> [HDDiscoveryPage],
        found: @Sendable (HDDiscoveryPage) async throws -> Void
    ) async throws -> Bool {
        var account = 0, accountHorizon = accountGap
        var complete = true
        while account < accountHorizon {
            try Task.checkCancellation()
            let accounts = Array(account..<min(accountHorizon, account + accountGap))
            let pages = try await parallel(accounts, limit: 3) { index in
                var child = 0, childHorizon = addressGap
                var matches = HDDiscoveryPage()
                while child < childHorizon {
                    let range = child..<min(childHorizon, child + addressGap)
                    let results = try await lookup(index, range)
                    guard results.count == (family.isUTXO ? 1 : range.count) else { throw CocoaError(.coderReadCorrupt) }
                    for (offset, result) in results.enumerated() {
                        matches.complete = matches.complete && result.complete
                        if !result.paths.isEmpty {
                            matches.paths.append(contentsOf: result.paths)
                            childHorizon = min(Int(Int32.max) + 1, child + offset + 1 + addressGap)
                        }
                    }
                    if family.isUTXO { break }
                    child = range.upperBound
                }
                return matches
            }
            try Task.checkCancellation()
            for (index, result) in zip(accounts, pages) {
                complete = complete && result.complete
                if !result.paths.isEmpty { accountHorizon = min(Int(Int32.max) + 1, index + 1 + accountGap) }
            }
            try await found(.init(paths: pages.flatMap(\.paths), complete: complete))
            account += accounts.count
        }
        return complete
    }
}
