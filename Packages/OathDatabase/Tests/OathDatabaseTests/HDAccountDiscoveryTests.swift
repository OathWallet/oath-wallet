import Foundation
import CommonCrypto
import XCTest
import OathAnkr
import OathBitcoin
@testable import OathDatabase

private actor DiscoveryRecorder {
    var paths: [String] = []
    var queried: [Int: [Int]] = [:]
    var active = 0, peak = 0
    func begin(_ account: Int, _ range: Range<Int>) {
        active += 1
        peak = max(peak, active)
        queried[account, default: []].append(contentsOf: range)
    }
    func end() { active -= 1 }
    func save(_ page: HDDiscoveryPage) { paths += page.paths }
}

private actor DiscoveryIndexTransport: AnkrTransport {
    let replies: [(Int, String)]
    var cursor = 0
    init(_ replies: [(Int, String)]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard cursor < replies.count else { throw AnkrError.invalidResponse }
        defer { cursor += 1 }
        let (status, body) = replies[cursor]
        return (Data(body.utf8), status)
    }
}

final class HDAccountDiscoveryTests: XCTestCase {
    func testExactGapsWithOutOfOrderResponsesAndSpentAccounts() async throws {
        for family in HDAccountFamily.allCases {
            let log = DiscoveryRecorder()
            let complete = try await HDAccountDiscovery.search(family: family) { account, range in
                await log.begin(account, range)
                try await Task.sleep(for: .milliseconds(account % 2 == 0 ? 3 : 1))
                await log.end()
                if family.isUTXO {
                    let used = account == 4 || account == 9 || account == 15
                    return [.init(paths: used ? HDAccountDiscovery.paths(family: family, account: account, child: 0) : [])]
                }
                return range.map { child in
                    let used = [4, 9, 15].contains(account) && [19, 39, 60].contains(child)
                    return .init(paths: used ? HDAccountDiscovery.paths(family: family, account: account, child: child) : [])
                }
            } found: { await log.save($0) }
            let (seen, paths, peak) = await (log.queried, log.paths, log.peak)
            XCTAssertTrue(complete)
            XCTAssertEqual(Set(seen.keys), Set(0..<15))
            XCTAssertEqual(seen[4]?.max(), family.isUTXO ? 19 : 59)
            XCTAssertEqual(paths.count, family.isUTXO ? 2 : 4)
            XCTAssertGreaterThan(peak, 1)
            XCTAssertLessThanOrEqual(peak, 3)
        }
    }

    func testPartialHistoryKeepsMatchesAndCancellationStopsPersistence() async throws {
        let log = DiscoveryRecorder()
        let complete = try await HDAccountDiscovery.search(family: .solana) { account, range in
            range.map { child in
                let paths = account == 0 && child == 0 ? HDAccountDiscovery.paths(family: .solana, account: 0, child: 0) : []
                return .init(paths: paths, complete: account != 2)
            }
        } found: { await log.save($0) }
        XCTAssertFalse(complete)
        let saved = await log.paths
        XCTAssertEqual(saved, ["m/44'/501'/0'", "m/44'/501'/0'/0'"])
        do {
            _ = try await HDAccountDiscovery.search(family: .bitcoin, lookup: { _, _ in throw CancellationError() }) { _ in XCTFail("Saved a cancelled batch") }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testHistoricalIndexDrainsPartialPagesAndDistinguishesAnOutage() async throws {
        let owner = "0x9858effd232b4033e47d90003d41ec34ecaeda94"
        let head = #"{"number":12}"#
        let first = #"{"header":{"number":0}}"# + "\n" + #"{"header":{"number":7}}"#
        let last = #"{"header":{"number":8}}"# + "\n" + #"{"header":{"number":12},"traces":[{"action":{"to":"OWNER"}}]}"#
            .replacingOccurrences(of: "OWNER", with: owner)
        let index = HDHistoryIndex(transport: DiscoveryIndexTransport([(200, head), (200, first), (200, last)]))
        let used = try await index.plasmaActivity(owners: [owner])
        XCTAssertEqual(used, [owner])
        let empty = HDHistoryIndex(transport: DiscoveryIndexTransport([(200, head), (200, first), (200, #"{"header":{"number":8}}"# + "\n" + #"{"header":{"number":12}}"#)]))
        let unused = try await empty.plasmaActivity(owners: [owner])
        XCTAssertTrue(unused.isEmpty)
        let unavailable = HDHistoryIndex(transport: DiscoveryIndexTransport([(200, head), (529, "")]))
        do {
            _ = try await unavailable.plasmaActivity(owners: [owner])
            XCTFail("An unavailable index was accepted as empty")
        } catch AnkrError.http(529) {}
        let truncated = HDHistoryIndex(transport: DiscoveryIndexTransport([(200, head), (200, first), (200, "")]))
        do {
            _ = try await truncated.plasmaActivity(owners: [owner])
            XCTFail("A missing page was accepted as empty")
        } catch AnkrError.incompleteInventory {}
    }

    func testExplorerCountsIncludeTokenOnlyAndInternalOnlyHistory() async throws {
        let owner = "0x9858effd232b4033e47d90003d41ec34ecaeda94"
        let transport = DiscoveryIndexTransport([
            (200, #"{"transactions_count":0,"token_transfers_count":3,"internal_transactions_count":0}"#),
            (200, #"{"transactions_count":0,"token_transfers_count":0,"internal_transactions_count":1}"#),
            (200, #"{"transactions_count":0,"token_transfers_count":0,"internal_transactions_count":0}"#),
            (200, #"{"transactions_count":0,"token_transfers_count":0}"#)
        ])
        let index = HDHistoryIndex(transport: transport)
        for expected in [true, true, false] {
            let used = try await index.hasActivity(chain: .worldchain, owner: owner)
            XCTAssertEqual(used, expected)
        }
        do {
            _ = try await index.hasActivity(chain: .worldchain, owner: owner)
            XCTFail("Missing internal history was accepted as empty")
        } catch AnkrError.invalidResponse {}
    }

    func testBatchMatchesByRPCIDAndAcceptsSpentNFTAndFailedTransactions() async throws {
        let first = "0x9858effd232b4033e47d90003d41ec34ecaeda94"
        let second = "0x58a57ed9d8d624cbd12e2c467d34787555bb1b25"
        let hash = "0x" + String(repeating: "a", count: 64)
        let empty: [String: Any] = ["transfers": []]
        let received: [String: Any] = ["transfers": [["category": "erc721", "to": first, "hash": hash]]]
        let values: [Any] = ["0x1237", "0x0", empty, received, "0x1", empty, empty]
        let rows = values.enumerated().reversed().map { ["jsonrpc": "2.0", "id": $0.offset, "result": $0.element] as [String: Any] }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        let client = try AlchemyHistoryClient(network: .robinhood, apiKey: "fixture", transport: DiscoveryIndexTransport([(200, json)]))
        let used = try await client.discoveryActivity(owners: [first, second])
        XCTAssertEqual(used, [first, second])
    }

    func testSolanaFastPositiveAndArchivalNegativeProof() async throws {
        let genesis = #"{"jsonrpc":"2.0","id":1,"result":"GENESIS"}"#.replacingOccurrences(of: "GENESIS", with: SolanaIdentity.genesis)
        let failed = #"{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"unavailable"}}"#
        let empty = #"{"jsonrpc":"2.0","id":1,"result":[]}"#
        let inventory = #"[{"jsonrpc":"2.0","id":1,"result":{"context":{"slot":1},"value":0}},{"jsonrpc":"2.0","id":2,"result":{"context":{"slot":1},"value":[]}},{"jsonrpc":"2.0","id":3,"result":{"context":{"slot":1},"value":[]}}]"#
        let found = #"{"jsonrpc":"2.0","id":1,"result":[{"signature":"SIGNATURE","slot":7,"err":null}]}"#
            .replacingOccurrences(of: "SIGNATURE", with: String(repeating: "1", count: 64))
        let owners = ["HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"]
        let recent = try SolanaClient(apiKey: "fixture", transport: DiscoveryIndexTransport([(200, genesis), (200, found)]))
        let immediate = try await recent.discoveryActivity(owners: owners)
        XCTAssertEqual(immediate, [true])
        for (archiveReply, expected) in [(found, true as Bool?), (empty, false), (failed, nil)] {
            let transport = DiscoveryIndexTransport([(200, genesis), (200, empty), (200, inventory), (200, genesis), (200, archiveReply)])
            let client = try SolanaClient(apiKey: "fixture", transport: transport)
            let observed = try await client.discoveryActivity(owners: owners)
            XCTAssertEqual(observed, [expected])
        }
    }

    /// Opt-in, read-only checks against the well-known public BIP39 test vector.
    func testLivePublicMnemonicActivity() async throws {
        guard let config = ProcessInfo.processInfo.environment["OATH_HD_DISCOVERY_LIVE_CONFIG"] else { throw XCTSkip("Live provider checks are opt-in") }
        let keys = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: config)))
        let key = try XCTUnwrap(keys["AnkrAPIKey"])
        let ankr = try AnkrClient(apiKey: key)
        let evm = try await ankr.hasIndexedActivity(address: "0x9858effd232b4033e47d90003d41ec34ecaeda94", chains: AnkrChain.allCases.filter(\.supportsAdvancedAPI))
        XCTAssertTrue(evm)
        let sol = try SolanaClient(apiKey: key)
        let page = try await sol.signatures(address: "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk", limit: 1)
        XCTAssertFalse(page.signatures.isEmpty)
        let seed = try publicSeed(words: Array(repeating: "abandon", count: 11).joined(separator: " ") + " about", passphrase: "")
        let emptySeed = try publicSeed(words: "legal winner thank year wave sausage worth useful legal winner thank yellow",
                                       passphrase: "Oath discovery public regression")
        let solanaEvidence = try await sol.discoveryActivity(owners: ["HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk", "BLeUXTx9thHGT7VJUtF9vHEmfMDgW1nnKZ9UVer2CoLX"])
        XCTAssertEqual(solanaEvidence.first, true)
        for network in UTXONetwork.allCases {
            let pool = ElectrumPool(network: network)
            do {
                let descriptor = try network.wallet(seed: seed, account: 0)
                let start = ContinuousClock.now
                let used = try await pool.hasAccountHistory(descriptor)
                XCTAssertTrue(used, network.rawValue)
                print("Public HD account history, \(network.rawValue), \(start.duration(to: .now))")
                let first = try descriptor.branches.flatMap { try BitcoinKeys.addresses(branch: $0, range: 0..<3) }
                let states = try await pool.query(scriptHashes: first.map(\.scriptHash))
                let spent = states.filter { !$0.history.isEmpty && $0.confirmed + $0.unconfirmed == 0 }.count
                print("Public zero-balance addresses with history, \(network.rawValue), \(spent)")
                let family = try XCTUnwrap(HDAccountFamily(rawValue: network.rawValue))
                let initial = ContinuousClock.now
                let complete = try await HDAccountDiscovery.search(family: family) { account, _ in
                    let descriptor = try network.wallet(seed: emptySeed, account: UInt32(account))
                    let used = try await pool.hasAccountHistory(descriptor)
                    return [.init(paths: used ? HDAccountDiscovery.paths(family: family, account: account, child: 0) : [])]
                } found: { page in XCTAssertTrue(page.paths.isEmpty) }
                XCTAssertTrue(complete)
                print("Five-account empty gap, \(network.rawValue), \(initial.duration(to: .now))")
            } catch { XCTFail("Live \(network.rawValue) history failed: \(type(of: error))") }
            await pool.close()
        }
    }
    private func publicSeed(words: String, passphrase: String) throws -> Data {
        let salt = Array(("mnemonic" + passphrase).utf8)
        var seed = [UInt8](repeating: 0, count: 64)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), words, words.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), 2_048, &seed, 64)
        guard status == kCCSuccess else { throw CocoaError(.coderInvalidValue) }
        return Data(seed)
    }

}
