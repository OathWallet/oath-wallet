import Foundation
import XCTest
@testable import OathBitcoin

actor QueryFixture: BitcoinAddressQuerying {
    var replies: [String: BitcoinAddressState] = [:]
    var failure: String?
    var requested = Set<String>()
    var active = 0
    var peak = 0
    var batchSizes: [Int] = []
    func configure(_ replies: [String: BitcoinAddressState], failure: String? = nil) { self.replies = replies; self.failure = failure }
    func query(scriptHashes: [String]) async throws -> [BitcoinAddressState] {
        active += 1; peak = max(peak, active)
        batchSizes.append(scriptHashes.count)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        if let failure, scriptHashes.contains(failure) { throw BitcoinError.disconnected }
        requested.formUnion(scriptHashes)
        return scriptHashes.map { replies[$0] ?? .init(confirmed: 0, unconfirmed: 0, history: [], unspent: []) }
    }
}

final class DiscoveryTests: XCTestCase, @unchecked Sendable {
    func testSparseBitcoinRecoveryAfterEmptyPagesOnEveryBranch() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        var replies = [String: BitcoinAddressState]()
        for (i, branch) in wallet.branches.enumerated() {
            let index = UInt32(80 + i % 2)
            let address = try BitcoinKeys.addresses(branch: branch, range: index..<(index + 1))[0]
            let txid = String(repeating: String(i + 1), count: 64)
            replies[address.scriptHash] = .init(confirmed: 1_000, unconfirmed: 0,
                history: [.init(txid: txid, height: 100)], unspent: [.init(txid: txid, vout: 0, value: 1_000, height: 100)])
        }
        await query.configure(replies)
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        try scan.validate(wallet: wallet, requiredThrough: [:])
        XCTAssertEqual(scan.total, 8_000)
        XCTAssertEqual(Set(scan.addresses.filter { !$0.state.unspent.isEmpty }.map(\.address.scriptHash)), Set(replies.keys))
    }

    func testHundredUsedBitcoinAddressesIncludingSpentAndLateFunds() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = try XCTUnwrap(wallet.branches.first { $0.type == .nativeSegwit && $0.change == 0 })
        var replies = [String: BitcoinAddressState]()
        for address in try BitcoinKeys.addresses(branch: branch, range: 0..<100) {
            let txid = String(format: "%064x", address.index + 1)
            let funded = address.index == 80 || address.index == 81
            replies[address.scriptHash] = .init(confirmed: funded ? 2_500 : 0, unconfirmed: 0,
                history: [.init(txid: txid, height: 100)],
                unspent: funded ? [.init(txid: txid, vout: 0, value: 2_500, height: 100)] : [])
        }
        await query.configure(replies)
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        try scan.validate(wallet: wallet, requiredThrough: [:])
        XCTAssertEqual(scan.total, 5_000)
        XCTAssertEqual(scan.addresses.filter { !$0.state.history.isEmpty }.count, 100)
    }

    func testBitcoinKeepsFundedAddressAlreadyFetchedBeyondAnEarlierGap() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let addresses = try BitcoinKeys.addresses(branch: wallet.branches[0], range: 0..<82)
        let spent = BitcoinAddressState(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "a", count: 64), height: 100)], unspent: [])
        let txid = String(repeating: "b", count: 64)
        await query.configure([addresses[0].scriptHash: spent, addresses[19].scriptHash: spent,
            addresses[81].scriptHash: .init(confirmed: 4_000, unconfirmed: 0, history: [.init(txid: txid, height: 100)],
                unspent: [.init(txid: txid, vout: 0, value: 4_000, height: 100)])])
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        let requested = await query.requested
        XCTAssertTrue(requested.contains(addresses[81].scriptHash))
        XCTAssertEqual(scan.total, 4_000)
        try scan.validate(wallet: wallet, requiredThrough: [:])
    }

    func testAccountSearchFindsSpentChangeAtIndex81() async throws {
        struct HistoryPeer: ElectrumTransport {
            let target: String
            func close() {}
            func exchange(_ data: Data, timeout: TimeInterval) async throws -> Data {
                let requests = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: data).array)
                if requests.first?["method"]?.string == "server.version" {
                    return try await StubTransport(.empty).exchange(data, timeout: timeout)
                }
                let replies = try requests.map { request -> JSONValue in
                    XCTAssertEqual(request["method"]?.string, "blockchain.scripthash.get_history")
                    let hash = try XCTUnwrap(request["params"]?.array?.first?.string)
                    let entry: JSONValue = .object(["tx_hash": .string(target), "height": .integer(123)])
                    return .object(["id": try XCTUnwrap(request["id"]), "result": .array(hash == target ? [entry] : [])])
                }
                return try JSONEncoder().encode(replies)
            }
        }
        let wallet = try BitcoinKeysTests.wallet()
        let change = try XCTUnwrap(wallet.branches.first { $0.type == .legacy && $0.change == 1 })
        let target = try BitcoinKeys.addresses(branch: change, range: 81..<82)[0].scriptHash
        let pool = ElectrumPool(servers: [.init("fixture")]) { _ in HistoryPeer(target: target) }
        let found = try await pool.hasAccountHistory(wallet)
        await pool.close()
        XCTAssertTrue(found)
    }

    func testBitcoinRetainsHistoryAfterAFullGapInsidePrefetchedRange() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = wallet.branches[0]
        let address = try BitcoinKeys.addresses(branch: branch, range: 150..<151)[0]
        let txid = String(repeating: "a", count: 64)
        await query.configure([address.scriptHash: .init(confirmed: 1_200, unconfirmed: 0,
            history: [.init(txid: txid, height: 100)], unspent: [.init(txid: txid, vout: 0, value: 1_200, height: 100)])])
        // A formerly used address is now empty. An early gap must not truncate
        // the 200 addresses already requested for this branch.
        let prior: [String: UInt32] = [branch.id: 99]
        let scan = try await BitcoinDiscovery(query: query).scan(wallet, requiredThrough: prior, lastUsed: prior)
        try scan.validate(wallet: wallet, requiredThrough: prior)
        XCTAssertEqual(scan.total, 1_200)
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 260)
    }

    func testBitcoinScansHundredOnBothBranchesAndEveryType() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        let query = QueryFixture()
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        XCTAssertEqual(scan.addresses.count, 800)
        XCTAssertEqual(scan.total, 0)
        for branch in wallet.branches { XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 100) }
        let batches = await query.batchSizes
        XCTAssertEqual(batches, [800], "All script/change frontiers should fill the same network batch")
    }
    func testSpentHistoryExtendsGapAtBoundaryIncludingChange() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        let branch = try XCTUnwrap(wallet.branches.first { $0.type == .taproot && $0.change == 1 })
        let address = try BitcoinKeys.addresses(branch: branch, range: 19..<20)[0]
        let query = QueryFixture()
        await query.configure([address.scriptHash: .init(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "1", count: 64), height: 100)], unspent: [])])
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 120)
        XCTAssertEqual(scan.addresses.count, 820)
    }
    func testPriorIssuedAddressIsNotForgottenAfterRestart() async throws {
        let wallet = try BitcoinKeysTests.wallet(); let branch = wallet.branches[0]
        let scan = try await BitcoinDiscovery(query: QueryFixture()).scan(wallet, requiredThrough: [branch.id: 155])
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 160)
    }
    func testKnownSpentAddressPrefetchesOnlyTheTrailingGapInOnePass() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = wallet.branches[0], change = wallet.branches[1]
        let spent = try BitcoinKeys.addresses(branch: branch, range: 19..<20)[0]
        await query.configure([spent.scriptHash: .init(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "a", count: 64), height: 100)], unspent: [])])
        let required: [String: UInt32] = [branch.id: 19, change.id: 0]
        let scan = try await BitcoinDiscovery(query: query).scan(wallet, requiredThrough: required, lastUsed: [branch.id: 19])
        let batches = await query.batchSizes
        XCTAssertEqual(batches, [820])
        XCTAssertEqual(scan.addresses.count, 820)
        try scan.validate(wallet: wallet, requiredThrough: required)
    }
    func testKnownUsageIsOnlyAHintAndRespectsCapAndNewHistory() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = wallet.branches[0]
        let addresses = try BitcoinKeys.addresses(branch: branch, range: 0..<40)
        let required: [String: UInt32] = [branch.id: 0]
        let stale = try await BitcoinDiscovery(query: query, maximumIndex: 100).scan(wallet,
            requiredThrough: required, lastUsed: required)
        XCTAssertEqual(stale.addresses.count, 800)
        let spent = BitcoinAddressState(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "b", count: 64), height: 100)], unspent: [])
        await query.configure([addresses[0].scriptHash: spent, addresses[39].scriptHash: spent])
        let scan = try await BitcoinDiscovery(query: query).scan(wallet, requiredThrough: required, lastUsed: required)
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 140)
        try scan.validate(wallet: wallet, requiredThrough: required)
    }
    func testKnownDeepRangesAreQueriedTogetherAcrossEveryType() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let required = Dictionary(uniqueKeysWithValues: wallet.branches.map { ($0.id, UInt32(999)) })
        let scan = try await BitcoinDiscovery(query: query).scan(wallet, requiredThrough: required)
        XCTAssertEqual(scan.addresses.count, 8_000)
        let batches = await query.batchSizes
        XCTAssertEqual(batches, [8_000], "Replace 400 serial 20-address branch queries with full batches")
        XCTAssertNoThrow(try scan.validate(wallet: wallet, requiredThrough: required))
    }
    func testSparseBranchFetchesOnlyOneExtraGapForFirstDeposit() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let address = try BitcoinKeys.addresses(branch: wallet.branches[0], range: 0..<1)[0]
        await query.configure([address.scriptHash: .init(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "1", count: 64), height: 100)], unspent: [])])
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        let batches = await query.batchSizes
        XCTAssertEqual(batches, [800, 20])
        try scan.validate(wallet: wallet, requiredThrough: [:])
    }
    func testSpentChangeBeyondFirstHundredRestartsRecoveryGap() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = wallet.branches.last!
        let addresses = try BitcoinKeys.addresses(branch: branch, range: 0..<120)
        let spent = BitcoinAddressState(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "1", count: 64), height: 100)], unspent: [])
        // The payment at 19 extends discovery past 99. Even if already spent,
        // the payment at 100 must extend the search by another full gap.
        await query.configure([addresses[0].scriptHash: spent, addresses[19].scriptHash: spent, addresses[100].scriptHash: spent])
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 220)
        let batches = await query.batchSizes
        XCTAssertEqual(batches, [800, 20, 100])
        XCTAssertNoThrow(try scan.validate(wallet: wallet, requiredThrough: [:]))
    }
    func testDeepIssuedAddressWithHistoryExtendsUntilFullUnusedGap() async throws {
        let wallet = try BitcoinKeysTests.wallet(), query = QueryFixture()
        let branch = wallet.branches[0]
        let address = try BitcoinKeys.addresses(branch: branch, range: 999..<1000)[0]
        await query.configure([address.scriptHash: .init(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "2", count: 64), height: 100)], unspent: [])])
        let required: [String: UInt32] = [branch.id: 999]
        let scan = try await BitcoinDiscovery(query: query).scan(wallet, requiredThrough: required)
        XCTAssertEqual(scan.addresses.filter { $0.address.branchID == branch.id }.count, 1100)
        XCTAssertNoThrow(try scan.validate(wallet: wallet, requiredThrough: required))
    }
    func testBalancesAndOutputsFromEveryScriptAreCombined() async throws {
        let wallet = try BitcoinKeysTests.wallet(); let query = QueryFixture()
        var replies: [String: BitcoinAddressState] = [:]
        for (i, branch) in wallet.branches.enumerated() {
            let address = try BitcoinKeys.addresses(branch: branch, range: 0..<1)[0]
            let txid = String(repeating: String(i + 1), count: 64)
            replies[address.scriptHash] = .init(confirmed: 100, unconfirmed: -10,
                history: [.init(txid: txid, height: 100)], unspent: [.init(txid: txid, vout: 0, value: 90, height: 100)])
        }
        await query.configure(replies)
        let scan = try await BitcoinDiscovery(query: query).scan(wallet)
        XCTAssertEqual(scan.confirmed, 800); XCTAssertEqual(scan.unconfirmed, -80); XCTAssertEqual(scan.total, 720)
        XCTAssertEqual(scan.addresses.flatMap { $0.state.unspent }.count, 8)
    }
    func testFinitePrivateKeyScanDoesNotInventTwentyAddresses() async throws {
        for compressed in [true, false] {
            let wallet = try BitcoinKeys.singleKey(bytes: Data(repeating: 0, count: 31) + Data([1]), compressed: compressed)
            let scan = try await BitcoinDiscovery(query: QueryFixture()).scan(wallet)
            XCTAssertEqual(scan.addresses.count, compressed ? 4 : 1)
        }
    }
    func testPersistenceValidationRejectsPartialGapAndForgedAddress() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        let scan = try await BitcoinDiscovery(query: QueryFixture()).scan(wallet)
        XCTAssertNoThrow(try scan.validate(wallet: wallet, requiredThrough: [:]))

        let missingBranch = BitcoinScan(addresses: scan.addresses.filter {
            $0.address.branchID != wallet.branches[0].id
        }, completedAt: scan.completedAt)
        XCTAssertThrowsError(try missingBranch.validate(wallet: wallet, requiredThrough: [:]))
        let truncatedGap = BitcoinScan(addresses: Array(scan.addresses.dropLast()), completedAt: scan.completedAt)
        XCTAssertThrowsError(try truncatedGap.validate(wallet: wallet, requiredThrough: [:]))
        XCTAssertThrowsError(try scan.validate(wallet: wallet, requiredThrough: [wallet.branches[0].id: 100]))
        let shallow = BitcoinScan(addresses: scan.addresses.filter { $0.address.index < 20 }, completedAt: scan.completedAt)
        XCTAssertThrowsError(try shallow.validate(wallet: wallet, requiredThrough: [:]))

        // The claimed script/hash remains unchanged, but the address displayed
        // to a user no longer belongs to that script. Never persist this record.
        let original = scan.addresses[0]
        let address = original.address
        let forged = BitcoinDerivedAddress(branchID: address.branchID, type: address.type,
            change: address.change, index: address.index, path: address.path,
            address: scan.addresses[1].address.address, script: address.script, scriptHash: address.scriptHash)
        let altered = BitcoinScan(addresses: [.init(address: forged, state: original.state)] + scan.addresses.dropFirst(),
                                  completedAt: scan.completedAt)
        XCTAssertThrowsError(try altered.validate(wallet: wallet, requiredThrough: [:]))
    }
    func testOneFailedTypeNeverReturnsPartialZero() async throws {
        let wallet = try BitcoinKeysTests.wallet(); let query = QueryFixture()
        let address = try BitcoinKeys.addresses(branch: wallet.branches.last!, range: 81..<82)[0]
        await query.configure([:], failure: address.scriptHash)
        do { _ = try await BitcoinDiscovery(query: query).scan(wallet); XCTFail("Partial scan accepted") }
        catch { XCTAssertEqual(error as? BitcoinError, .disconnected) }
    }
    func testPersistenceRejectsContradictoryPendingOutputHeights() async throws {
        for network in UTXONetwork.allCases {
            let wallet = try network.wallet(seed: Data(0..<32))
            let address = try BitcoinKeys.addresses(branch: wallet.branches[0], range: 0..<1)[0]
            let txid = String(repeating: "1", count: 64)
            let query = QueryFixture()
            await query.configure([address.scriptHash: .init(confirmed: 0, unconfirmed: 20_000,
                history: [.init(txid: txid, height: -1)], unspent: [.init(txid: txid, vout: 0, value: 20_000, height: 100)])])
            let scan = try await BitcoinDiscovery(query: query).scan(wallet)
            XCTAssertThrowsError(try scan.validate(wallet: wallet, requiredThrough: [:])) {
                XCTAssertEqual($0 as? BitcoinError, .inconsistentSnapshot)
            }
        }
    }
    func testDiscoveryLimitIsExplicitFailure() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        do { _ = try await BitcoinDiscovery(query: QueryFixture(), maximumIndex: 100).scan(wallet, requiredThrough: [wallet.branches[0].id: 101]); XCTFail("Truncated scan accepted") }
        catch { XCTAssertEqual(error as? BitcoinError, .discoveryLimit) }
    }
    func testDefaultWindowPreservesThePreviouslyIssuedAddressCeiling() {
        for network in UTXONetwork.allCases {
            let gap = BitcoinDiscovery.historyGap(for: network)
            let cap = BitcoinDiscovery.scanAddressCountLimit(for: network)
            XCTAssertEqual(cap, network == .bitcoin ? 100_080 : 100_000)
            XCTAssertEqual(cap - gap - 1, 99_979)
        }
    }
    func testAPaidAddressAtTheWindowBoundaryCanStillCompleteDiscovery() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        let branch = wallet.branches[0]
        let gap = BitcoinDiscovery.historyGap(for: wallet.network)
        let boundary = try BitcoinKeys.addresses(branch: branch, range: (gap - 1)..<(gap + 1))
        let paid = BitcoinAddressState(confirmed: 0, unconfirmed: 0,
            history: [.init(txid: String(repeating: "1", count: 64), height: 1)], unspent: [])
        for address in boundary {
            let query = QueryFixture()
            await query.configure([address.scriptHash: paid])
            let discovery = BitcoinDiscovery(query: query, maximumIndex: gap * 2)
            let required = [branch.id: address.index]
            if address.index == gap - 1 {
                let scan = try await discovery.scan(wallet, requiredThrough: required)
                try scan.validate(wallet: wallet, requiredThrough: required)
            } else {
                do { _ = try await discovery.scan(wallet, requiredThrough: required); XCTFail("Paid address lacks the full trailing gap") }
                catch { XCTAssertEqual(error as? BitcoinError, .discoveryLimit) }
            }
        }
    }

    func testCancellationDoesNotCompleteDiscovery() async throws {
        let wallet = try BitcoinKeysTests.wallet()
        let task = Task { try await BitcoinDiscovery(query: QueryFixture()).scan(wallet) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled scan returned") } catch is CancellationError { }
    }
}
