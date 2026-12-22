import Foundation
import OathDiagnostics

/// Address-wide history for the three RPC-only catalog networks. A missing
/// index, rejected key or malformed page must never close a discovery gap.
public struct HDHistoryIndex: Sendable {
    private let transport: any AnkrTransport
    public init(transport: any AnkrTransport = AnkrHTTPTransport()) {
        self.transport = transport
    }

    private func read(_ request: URLRequest) async throws -> SolanaJSON {
        let (data, status) = try await transport.sendPreservingTransportError(request)
        guard status == 200 else { throw AnkrError.http(status) }
        guard data.count <= 4 * 1024 * 1024 else { throw AnkrError.responseTooLarge }
        return try JSONDecoder().decode(SolanaJSON.self, from: data)
    }

    public func hasActivity(chain: IndexedEVMChain, owner: String) async throws -> Bool {
        guard AnkrQuantity.address(owner) else { throw AnkrError.invalidAddress }
        let owner = owner.lowercased()
        switch chain {
        case .elysium:
            let url = URL(string: "https://elysiumexplore.com/v1/address/")!.appendingPathComponent(owner)
            let result = try await read(URLRequest(url: url))
            guard result["address"].string?.lowercased() == owner else { throw AnkrError.wrongAccount }
            return try Self.hasCounts(result["counts"], ["txs", "transfers", "internal"])
        case .worldchain:
            return try await blockscoutActivity(host: "worldchain-mainnet.explorer.alchemy.com", owner: owner)
        default: throw AnkrError.wrongChain
        }
    }

    public func robinhoodActivity(owner: String) async throws -> Bool {
        try await blockscoutActivity(host: "robinhoodchain.blockscout.com", owner: owner)
    }

    private func blockscoutActivity(host: String, owner: String) async throws -> Bool {
        guard AnkrQuantity.address(owner) else { throw AnkrError.invalidAddress }
        let url = URL(string: "https://" + host + "/api/v2/addresses/")!
            .appendingPathComponent(owner).appendingPathComponent("tabs-counters")
        return try Self.blockscoutEvidence(await read(URLRequest(url: url)))
    }

    static func blockscoutEvidence(_ value: SolanaJSON) throws -> Bool {
        let required = ["transactions_count", "token_transfers_count", "internal_transactions_count"]
        let extra = ["withdrawals_count", "validations_count", "token_balances_count", "celo_election_rewards_count"]
        return try hasCounts(value, required + extra.filter { !value[$0].isNull })
    }

    private static func hasCounts(_ value: SolanaJSON, _ keys: [String]) throws -> Bool {
        try keys.map { key in
            guard let number = value[key].integer ?? value[key].string.flatMap(UInt64.init) else { throw AnkrError.invalidResponse }
            return number > 0
        }.contains(true)
    }

    /// SQD returns matching finalized blocks as JSON lines. Its first and last
    /// headers delimit the range actually served, including when there are no matches.
    public func plasmaActivity(owners: [String]) async throws -> Set<String> {
        guard !owners.isEmpty, owners.allSatisfy(AnkrQuantity.address) else { throw AnkrError.invalidAddress }
        let candidates = Set(owners.map { $0.lowercased() })
        let base = URL(string: "https://portal.sqd.dev/datasets/plasma-mainnet/")!
        let head = try await read(URLRequest(url: base.appendingPathComponent("finalized-head")))
        guard let end = head["number"].integer, end < UInt64.max else { throw AnkrError.invalidResponse }
        var found = Set<String>(), cursor: UInt64 = 0
        while cursor <= end && found != candidates {
            try Task.checkCancellation()
            let remaining = candidates.subtracting(found)
            let addresses = SolanaJSON.array(remaining.sorted().map(SolanaJSON.string))
            let words = SolanaJSON.array(remaining.sorted().map { .string("0x" + String(repeating: "0", count: 24) + $0.dropFirst(2)) })
            let transfer = SolanaJSON.array([.string(ArcIdentity.transferTopic)])
            let multi = SolanaJSON.array([.string("0xc3d58168c5ae7397731d063d5bbf3d657854427343f4c083240f7aacaa2d0f62"),
                                          .string("0x4a39dc06d4c0dbc64b70af90fd698a233a518aa5d07e595d983b8c0526c8f7fb")])
            let filters: [SolanaJSON] = [.object(["topic0": transfer, "topic1": words]), .object(["topic0": transfer, "topic2": words]),
                                         .object(["topic0": multi, "topic2": words]), .object(["topic0": multi, "topic3": words])]
            let fields: SolanaJSON = .object(["block": .object(["number": .bool(true)]),
                "transaction": .object(["from": .bool(true), "to": .bool(true)]), "log": .object(["topics": .bool(true)]),
                "trace": .object(["callFrom": .bool(true), "callTo": .bool(true), "suicideRefundAddress": .bool(true)])])
            let payload: SolanaJSON = .object(["type": .string("evm"), "fromBlock": .number(String(cursor)), "toBlock": .number(String(end)),
                "transactions": .array([.object(["from": addresses]), .object(["to": addresses])]), "logs": .array(filters),
                "traces": .array([.object(["callFrom": addresses]), .object(["callTo": addresses]), .object(["suicideRefundAddress": addresses])]),
                "fields": fields])
            var request = URLRequest(url: base.appendingPathComponent("finalized-stream"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, status) = try await transport.sendPreservingTransportError(request)
            guard status == 200 else { throw AnkrError.http(status) }
            guard data.count <= 16 * 1024 * 1024 else { throw AnkrError.responseTooLarge }
            var last: UInt64?
            for line in data.split(separator: 10) {
                let block = try JSONDecoder().decode(SolanaJSON.self, from: Data(line))
                guard let height = block["header"]["number"].integer, height <= end,
                      last.map({ height > $0 }) ?? (height == cursor) else { throw AnkrError.invalidResponse }
                last = height
                for kind in ["transactions", "traces", "logs"] {
                    if block[kind].isNull { continue }
                    guard let rows = block[kind].array else { throw AnkrError.invalidResponse }
                    for row in rows {
                        let values: [String]
                        if kind == "logs" {
                            guard let topics = row["topics"].array else { throw AnkrError.invalidResponse }
                            let indices = topics.first?.string?.lowercased() == ArcIdentity.transferTopic ? [1, 2] : [2, 3]
                            values = indices.compactMap { topics.indices.contains($0) ? topics[$0].string : nil }.map { "0x" + $0.suffix(40) }
                        } else {
                            let source = kind == "traces" ? row["action"] : row
                            values = ["from", "to", "refundAddress"].compactMap { source[$0].string }
                        }
                        let matches = remaining.intersection(values.map { $0.lowercased() })
                        guard !matches.isEmpty else { throw AnkrError.wrongAccount }
                        found.formUnion(matches)
                    }
                }
            }
            guard let last else { throw AnkrError.incompleteInventory }
            cursor = last + 1
        }
        return found
    }
}
