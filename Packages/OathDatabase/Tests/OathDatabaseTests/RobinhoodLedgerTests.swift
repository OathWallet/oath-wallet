import XCTest
import OathAnkr
import GRDB
@testable import OathDatabase

@MainActor final class RobinhoodLedgerTests: XCTestCase {
    private let owner = "0x1111111111111111111111111111111111111111"
    private let other = "0x2222222222222222222222222222222222222222"
    private let token = "0x3333333333333333333333333333333333333333"
    private func fixture() async throws -> (OathDatabase,URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Robinhood-"+UUID().uuidString).appendingPathComponent("test.sqlite")
        let db = try await OathDatabase.open(at:url)
        try await db.seed(networks:[.init(id:"robinhood",name:"Robinhood Chain",family:"evm",symbol:"ETH",decimals:18,derivationPath:"m/44'/60'/0'/0/0",logo:"local",sortOrder:0)],
            assets:[.init(id:"robinhood:native",networkID:"robinhood",reference:"native",name:"Robinhood Chain",symbol:"ETH",decimals:18,logo:"local")])
        for id in ["wallet","second"] {
            try await db.importWalletIfNeeded(.init(id:id,name:id,kind:"hd",vaultReference:id,createdAt:1),
                accounts:[.init(id:id+":robinhood",walletID:id,networkID:"robinhood",address:owner,derivationPath:"m/44'/60'/0'/0/0")])
        }
        return (db,url)
    }
    private func inventory(amount:String? = "9007199254740993", complete:Bool = true, block:Int = 100) throws -> RobinhoodInventory {
        func holding(_ reference:String,_ units:String?,_ decimals:Int)->[String:Any] {
            ["token":["reference":reference,"name":reference == "native" ? "ETH":"Token","symbol":"TKN","decimals":decimals],"amount":units as Any? ?? NSNull()]
        }
        let data = try JSONSerialization.data(withJSONObject:["owner":owner,"block":block,"blockHash":"0x"+String(repeating:"a",count:64),
            "observedAt":Date().timeIntervalSinceReferenceDate,"holdings":[holding("native","1000000000000000000",18),holding(token,amount,6)],"complete":complete,"raw":Data("{\"index\":[]}".utf8).base64EncodedString()])
        return try JSONDecoder().decode(RobinhoodInventory.self,from:data)
    }
    func testPersistencePortfolioExactUnitsPricesAndWalletIsolation() async throws {
        let (db,url) = try await fixture(), ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        try await db.commitRobinhoodInventory(inventory(),ticket:ticket,catalog:.init(ids:[token:"fixture"]))
        try await db.savePrices([.init(assetID:"robinhood:native",currency:"USD",value:"2500",observedAt:Date().timeIntervalSince1970,source:"Coinbase")])
        let reopened = try await OathDatabase.open(at:url), snapshot = try await reopened.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertEqual(snapshot.holdings.first{$0.reference == token}?.amountAtomic,"9007199254740993")
        XCTAssertEqual(snapshot.holdings.first{$0.reference == "native"}?.name,"Robinhood Chain")
        XCTAssertEqual(snapshot.totalFiat,2500)
        let second = try await reopened.snapshot(walletID:"second",currency:"USD")
        XCTAssertNil(second.holdings.first?.amountAtomic)
        let balance = try await reopened.balance(accountID:"wallet:robinhood",assetID:"robinhood:"+token)
        XCTAssertEqual(balance?.amountAtomic,"9007199254740993")
    }
    func testPartialInventoryPreservesCachedTokenAndSuccessfulZeroReplacesIt() async throws {
        let (db,_) = try await fixture()
        var ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        try await db.commitRobinhoodInventory(inventory(),ticket:ticket,catalog:.init(ids:[token:"fixture"]))
        ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        try await db.commitRobinhoodInventory(inventory(amount:nil,complete:false,block:101),ticket:ticket,catalog:.empty)
        var snapshot = try await db.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertEqual(snapshot.holdings.first{$0.reference == token}?.amountAtomic,"9007199254740993")
        let complete = try await db.pool.read { try Int.fetchOne($0,sql:"SELECT complete FROM robinhoodSync WHERE accountID='wallet:robinhood'") }
        XCTAssertEqual(complete,0)
        ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        try await db.commitRobinhoodInventory(inventory(amount:"0",block:102),ticket:ticket,catalog:.init(ids:[token:"fixture"]))
        snapshot = try await db.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertEqual(snapshot.holdings.first{$0.reference == token}?.amountAtomic,"0")
    }
    func testPrecisionConflictDoesNotRollBackOtherBalances() async throws {
        let (db,_) = try await fixture()
        try await db.trackAsset(.init(id: "robinhood:" + token, networkID: "robinhood", reference: token,
            name: "Other precision", symbol: "FIX", decimals: 18), walletID: "second")
        let ticket = try await db.beginRobinhoodSync(accountID: "wallet:robinhood")
        let complete = try await db.commitRobinhoodInventory(inventory(), ticket: ticket, catalog: .empty)
        XCTAssertFalse(complete)
        let snapshot = try await db.snapshot(walletID: "wallet", currency: "USD")
        XCTAssertEqual(snapshot.holdings.first { $0.reference == "native" }?.amountAtomic, "1000000000000000000")
        let balance = try await db.balance(accountID: ticket.account.id, assetID: "robinhood:" + token)
        XCTAssertNil(balance?.amountAtomic)
    }
    func testHistoryContractsAreCandidatesOnlyForTheirOwnAccount() async throws {
        let (db,_) = try await fixture()
        let ticket = try await db.beginRobinhoodSync(accountID: "wallet:robinhood")
        let work = try await db.robinhoodHistoryWork(ticket)
        let cursor = try XCTUnwrap(work.first { $0.stream == "transfers" && $0.lane == "recent" })
        let row: [String:Any] = [
            "transaction_hash": "0x" + String(repeating: "a", count: 64), "block_number": 100, "log_index": 3,
            "timestamp": Date(timeIntervalSince1970: floor(cursor.endTime) - 1).ISO8601Format(),
            "from": ["hash":other], "to": ["hash":owner], "total": ["value":"1234", "decimals":"6"],
            "token": ["type":"ERC-20", "address_hash":token, "name":"Token", "symbol":"TKN", "decimals":"6"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["items":[row], "next_page_params":NSNull()])
        let page = try RobinhoodClient.decodeHistory(data, owner: owner, stream: .transfers, from: cursor.startTime, through: cursor.endTime)
        try await db.commitRobinhoodPage(page, cursor: cursor, ticket: ticket)
        let known = try await db.knownRobinhoodTokens(accountID: ticket.account.id)
        let otherAccount = try await db.knownRobinhoodTokens(accountID: "second:robinhood")
        XCTAssertEqual(known.map(\.reference), [token])
        XCTAssertTrue(otherAccount.isEmpty)
        let balance = try await db.balance(accountID: ticket.account.id, assetID: "robinhood:" + token)
        XCTAssertNil(balance?.amountAtomic)
    }
    func testUnlistedTokenHiddenUnlessExplicitlyAddedAndStaleRunRejected() async throws {
        let (db,_) = try await fixture()
        let old = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        let ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        do { try await db.commitRobinhoodInventory(inventory(),ticket:old,catalog:.empty); XCTFail() }
        catch { XCTAssertEqual(error as? StoreError,.staleSync) }
        try await db.commitRobinhoodInventory(inventory(),ticket:ticket,catalog:.empty)
        var snapshot = try await db.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertFalse(snapshot.holdings.contains{$0.reference == token})
        let stored = try await db.asset(networkID:"robinhood",reference:token)
        let asset = try XCTUnwrap(stored)
        try await db.trackAsset(asset,walletID:"wallet")
        snapshot = try await db.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertEqual(snapshot.holdings.first{$0.reference == token}?.amountAtomic,"9007199254740993")
    }
    func testHistoryCommitsCursorAndEventsTogetherThenResumesWithoutDuplicateActivity() async throws {
        let (db,url) = try await fixture(), ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        let cursors = try await db.robinhoodHistoryWork(ticket)
        let cursor = try XCTUnwrap(cursors.first{$0.stream == "transactions" && $0.lane == "recent"})
        let time = Date(timeIntervalSince1970:floor(cursor.endTime)-1).ISO8601Format(), hash = "0x"+String(repeating:"a",count:64)
        let row: [String:Any] = ["hash":hash,"block_number":100,"timestamp":time,"from":["hash":other],"to":["hash":owner],"status":"ok","value":"12345","fee":["value":"321"]]
        let raw = try JSONSerialization.data(withJSONObject:["items":[row],"next_page_params":["block_number":99]])
        let page = try RobinhoodClient.decodeHistory(raw,owner:owner,stream:.transactions,from:cursor.startTime,through:cursor.endTime)
        try await db.commitRobinhoodPage(page,cursor:cursor,ticket:ticket)
        let reopened = try await OathDatabase.open(at:url)
        let nextTicket = try await reopened.beginRobinhoodSync(accountID:"wallet:robinhood")
        let resumed = try await reopened.robinhoodHistoryWork(nextTicket)
        let next = try XCTUnwrap(resumed.first{$0.stream == "transactions" && $0.lane == "recent"})
        XCTAssertEqual(next.cursor,page.next); XCTAssertEqual(next.endTime,cursor.endTime)
        let final = try RobinhoodClient.decodeHistory(JSONSerialization.data(withJSONObject:["items":[row],"next_page_params":NSNull()]),owner:owner,stream:.transactions,from:next.startTime,through:next.endTime)
        try await reopened.commitRobinhoodPage(final,cursor:next,ticket:nextTicket)
        let history = try await reopened.assetHistory(walletID:"wallet",accountID:"wallet:robinhood",assetID:"robinhood:native")
        XCTAssertEqual(history.count,1); XCTAssertEqual(history.first?.amountAtomic,"12345")
        let counts = try await reopened.snapshot(walletID:"wallet",currency:"USD")
        XCTAssertEqual(counts.holdings.first?.transactionCount,1)
    }
    func testResetErasesRobinhoodWalletDataButPreservesPublicMarketCache() async throws {
        let (db,_) = try await fixture(), ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        try await db.commitRobinhoodInventory(inventory(),ticket:ticket,catalog:.init(ids:[token:"fixture"]))
        try await db.saveMarketCache(.init(key:"robinhood.catalog",source:"CoinGecko",payload:Data("{}".utf8),fetchedAt:Date().timeIntervalSince1970))
        let reset = try await db.beginWalletReset()
        try await db.eraseWalletData(resetID:reset); try await db.finishWalletReset(resetID:reset)
        let rows = try await db.pool.read { db in try ["robinhoodSync","robinhoodHoldings","robinhoodHistoryCursors","robinhoodEvents","robinhoodPages"].map { try Int.fetchOne(db,sql:"SELECT COUNT(*) FROM \($0)") ?? -1 } }
        XCTAssertEqual(rows,[0,0,0,0,0])
        let cache = try await db.marketCache(key:"robinhood.catalog"); XCTAssertNotNil(cache)
    }

    func testExpiredCursorRestartsOnlyItsWindowAndRejectsStaleRun() async throws {
        let (db,_) = try await fixture(), ticket = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        let initialWork = try await db.robinhoodHistoryWork(ticket)
        let initial = try XCTUnwrap(initialWork.first{$0.stream == "transfers" && $0.lane == "backfill"})
        let raw = try JSONSerialization.data(withJSONObject:["items":[],"next_page_params":["block_number":99]])
        let page = try RobinhoodClient.decodeHistory(raw,owner:owner,stream:.transfers,from:initial.startTime,through:initial.endTime)
        try await db.commitRobinhoodPage(page,cursor:initial,ticket:ticket)
        let continued = try await db.robinhoodHistoryWork(ticket)
        let saved = try XCTUnwrap(continued.first{$0.stream == initial.stream && $0.lane == initial.lane})
        XCTAssertNotNil(saved.cursor)
        try await db.restartRobinhoodHistory(saved,ticket:ticket)
        let restarted = try await db.robinhoodHistoryWork(ticket)
        let fresh = try XCTUnwrap(restarted.first{$0.stream == initial.stream && $0.lane == initial.lane})
        XCTAssertNil(fresh.cursor); XCTAssertEqual(fresh.startTime,initial.startTime); XCTAssertEqual(fresh.endTime,initial.endTime)
        XCTAssertEqual(restarted.filter{$0.stream != initial.stream}.map(\.cursor),initialWork.filter{$0.stream != initial.stream}.map(\.cursor))
        _ = try await db.beginRobinhoodSync(accountID:"wallet:robinhood")
        do { try await db.restartRobinhoodHistory(saved,ticket:ticket); XCTFail() }
        catch { XCTAssertEqual(error as? StoreError,.staleSync) }
    }

    func testLiveProductionSyncAndOfflineCache() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["OATH_ROBINHOOD_LIVE"] == "1" else { throw XCTSkip("Opt-in Robinhood public-account database test") }
        let config = try XCTUnwrap(environment["OATH_ANKR_CONFIG"])
        let secrets = try PropertyListDecoder().decode([String:String].self, from: Data(contentsOf: URL(fileURLWithPath: config)))
        // These public contracts hold listed tokens. Neither is pre-tracked.
        let samples = [
            (owner: "0x07ebb29a38fbcb41563817e5e19f2cec619c90d2", token: "0xb0788f5f65a9f4c0d8a634c45c391234f46221ab"),
            (owner: "0x316fa3ab9a8fd8d7567a823dedecf28d9fee2894", token: "0x316fa3ab9a8fd8d7567a823dedecf28d9fee2894")
        ]
        let (db,url) = try await fixture()
        defer { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
        let rpcOnly = environment["OATH_ROBINHOOD_RPC_ONLY"] == "1"
        let indexed = !rpcOnly && (secrets["BlockscoutAPIKey"]?.isEmpty == false || secrets["AlchemyAPIKey"]?.isEmpty == false)
        let service = try RobinhoodSynchronizer(database: db, apiKey: XCTUnwrap(secrets["AnkrAPIKey"]),
            blockscoutKey: rpcOnly ? nil : secrets["BlockscoutAPIKey"], alchemyAPIKey: rpcOnly ? nil : secrets["AlchemyAPIKey"])
        for (i,sample) in samples.enumerated() {
            let wallet = "public-\(i)"
            try await db.importWalletIfNeeded(.init(id:wallet,name:"Public fixture",kind:"watchOnly",vaultReference:wallet,createdAt:1),
                accounts:[.init(id:wallet+":robinhood",walletID:wallet,networkID:"robinhood",address:sample.owner,derivationPath:"")])
            let known = try await db.knownRobinhoodTokens(accountID: wallet + ":robinhood")
            XCTAssertTrue(known.isEmpty)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in samples.indices {
                group.addTask {
                    do { try await service.refresh(accountID: "public-\(i):robinhood") }
                    catch BalanceRefreshError.incomplete where !indexed { /* RPC-only coverage is partial. */ }
                }
            }
            try await group.waitForAll()
        }
        // Large account history is intentionally not drained by this bounded
        // balance/cache check. The separately gated index test checks history.
        await service.cancel()
        let reopened = try await OathDatabase.open(at:url)
        var pricedTokens = 0
        for (i,sample) in samples.enumerated() {
            let current = try await db.snapshot(walletID:"public-\(i)",currency:"USD")
            let token = try XCTUnwrap(current.holdings.first { $0.reference == sample.token })
            XCTAssertNotEqual(try XCTUnwrap(token.amountAtomic), "0")
            XCTAssertTrue(token.isVerifiedForHome)
            // A listed token may have no recent trade. Require units for both
            // fixtures and exercise live pricing without accepting stale quotes.
            if token.usdPrice != nil { pricedTokens += 1 }
            XCTAssertNotNil(current.holdings.first { $0.reference == "native" }?.amountAtomic)
            XCTAssertNotNil(current.holdings.first { $0.reference == "native" }?.usdPrice)
            let offline = try await reopened.snapshot(walletID:"public-\(i)",currency:"USD")
            XCTAssertEqual(current.holdings,offline.holdings)
        }
        XCTAssertGreaterThan(pricedTokens, 0)
        print("Robinhood production sync: \(samples.count) cold public accounts, \(pricedTokens) priced, verified balances and matching offline snapshots")
    }
}

private actor RobinhoodRefreshFeed: AnkrTransport {
    var round = 1
    let catalogUnavailable: Bool
    private var throttleFirstPage: Bool
    private(set) var indexCalls: [String] = []
    init(catalogUnavailable: Bool = false, throttleFirstPage: Bool = false) {
        self.catalogUnavailable = catalogUnavailable
        self.throttleFirstPage = throttleFirstPage
    }
    func advance() { round += 1 }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if catalogUnavailable, request.httpBody == nil { return (Data(), 429) }
        let result: Any
        if request.url?.host == "api.coinbase.com" { result = ["data": ["base": "ETH", "currency": "USD", "amount": "2"]] }
        else if let body = request.httpBody, let calls = try JSONSerialization.jsonObject(with: body) as? [[String: Any]] {
            result = calls.map { call -> [String: Any] in
                if let method = call["method"] as? String, method.hasPrefix("alchemy_") {
                    indexCalls.append(method)
                    if throttleFirstPage && method == "alchemy_getTokenBalances" {
                        throttleFirstPage = false
                        return ["jsonrpc": "2.0", "id": call["id"]!, "error": ["code": 429, "message": "rate limited"]]
                    }
                }
                let value: Any
                switch call["method"] as? String {
                case "eth_chainId": value = "0x1237"
                case "alchemy_getTokenBalances":
                    value = ["address": "0x1111111111111111111111111111111111111111",
                             "tokenBalances": [["contractAddress": "0xb0788f5f65a9f4c0d8a634c45c391234f46221ab"],
                                               ["contractAddress": "0x3333333333333333333333333333333333333333"]]]
                case "alchemy_getAssetTransfers": value = ["transfers": [Any]()]
                case "eth_getBlockByNumber": value = ["number": "0x" + String(100 + round, radix: 16), "hash": "0x" + String(repeating: "a", count: 64)]
                case "eth_getBalance": value = round == 1 ? "0xde0b6b3a7640000" : "0x1bc16d674ec80000"
                case "eth_call":
                    let params = call["params"] as! [Any]
                    value = (params[0] as! [String: Any])["data"] as? String == "0x313ce567" ? "0x6" : "0x" + String(round * 10, radix: 16)
                default: value = []
                }
                return ["jsonrpc": "2.0", "id": call["id"]!, "result": value]
            }
        } else { result = ["items": [Any](), "next_page_params": NSNull()] }
        return (try JSONSerialization.data(withJSONObject: result), 200)
    }
}
extension RobinhoodLedgerTests {
    func testThrottledDiscoveryRetriesBeforeBackgroundHistory() async throws {
        let (db, _) = try await fixture()
        let feed = RobinhoodRefreshFeed(catalogUnavailable: true, throttleFirstPage: true)
        let client = try RobinhoodClient(apiKey: "fixture", alchemyAPIKey: "fixture", transport: feed)
        let service = RobinhoodSynchronizer(database: db, client: client, markets: RobinhoodMarkets(transport: feed))
        try await service.refresh(accountID: "wallet:robinhood")
        await service.waitForHistory(accountID: "wallet:robinhood")
        let calls = await feed.indexCalls
        XCTAssertEqual(Array(calls.prefix(3)), ["alchemy_getTokenBalances", "alchemy_getTokenBalances", "alchemy_getAssetTransfers"])
        let snapshot = try await db.snapshot(walletID: "wallet", currency: "USD")
        XCTAssertEqual(snapshot.holdings.first { $0.reference == "0xb0788f5f65a9f4c0d8a634c45c391234f46221ab" }?.amountAtomic, "10")
        await service.cancel()
    }

    func testColdStartRateLimitKeepsListedUnitsVisibleWithoutInventingAPrice() async throws {
        let (db, _) = try await fixture()
        let feed = RobinhoodRefreshFeed(catalogUnavailable: true)
        let client = try RobinhoodClient(apiKey: "fixture", alchemyAPIKey: "fixture", transport: feed)
        let service = RobinhoodSynchronizer(database: db, client: client, markets: RobinhoodMarkets(transport: feed))
        try await service.refresh(accountID: "wallet:robinhood")
        await service.cancel()
        let snapshot = try await db.snapshot(walletID: "wallet", currency: "USD")
        let listed = try XCTUnwrap(snapshot.holdings.first { $0.reference == "0xb0788f5f65a9f4c0d8a634c45c391234f46221ab" })
        XCTAssertEqual(listed.amountAtomic, "10")
        XCTAssertTrue(listed.isVerifiedForHome)
        XCTAssertNil(listed.usdPrice)
        XCTAssertFalse(snapshot.holdings.contains { $0.reference == token })
    }
    func testColdRPCFallbackPublishesListedTokenButRecordsPartialCoverage() async throws {
        let (db, url) = try await fixture()
        let catalog = RobinhoodCatalog(ids: [token: "fixture"])
        try await db.saveMarketCache(.init(key: "robinhood.catalog", source: "fixture",
            payload: JSONEncoder().encode(catalog), fetchedAt: Date().timeIntervalSince1970))
        let feed = RobinhoodRefreshFeed()
        let service = RobinhoodSynchronizer(database: db, client: try RobinhoodClient(apiKey: "fixture", transport: feed),
                                             markets: RobinhoodMarkets(transport: feed))
        do { try await service.refresh(accountID: "wallet:robinhood"); XCTFail("Missing index must stay partial") }
        catch BalanceRefreshError.incomplete {}
        await service.cancel()
        let reopened = try await OathDatabase.open(at: url)
        let snapshot = try await reopened.snapshot(walletID: "wallet", currency: "USD")
        XCTAssertEqual(snapshot.holdings.first { $0.reference == token }?.amountAtomic, "10")
        let failure = try await reopened.pool.read { try String.fetchOne($0, sql: "SELECT failure FROM robinhoodSync WHERE accountID='wallet:robinhood'") }
        XCTAssertEqual(failure, "incompleteInventory")
    }
    func testChangedNativeAndKnownTokenPublishWithoutReopening() async throws {
        let (db, _) = try await fixture()
        let ticket = try await db.beginRobinhoodSync(accountID: "wallet:robinhood")
        let catalog = RobinhoodCatalog(ids: [token: "fixture"])
        try await db.commitRobinhoodInventory(inventory(), ticket: ticket, catalog: catalog)
        try await db.saveMarketCache(.init(key: "robinhood.catalog", source: "fixture", payload: JSONEncoder().encode(catalog), fetchedAt: Date().timeIntervalSince1970))
        let feed = RobinhoodRefreshFeed()
        let service = RobinhoodSynchronizer(database: db, client: try RobinhoodClient(apiKey: "fixture", blockscoutKey: "fixture", transport: feed), markets: RobinhoodMarkets(transport: feed))
        let publication = RefreshPublicationProbe(db, wallet: "wallet")
        defer { publication.stop() }
        try await service.refresh(accountID: "wallet:robinhood")
        try await publication.expect(token, amount: "10", network: "robinhood")
        await feed.advance()
        try await service.refresh(accountID: "wallet:robinhood")
        try await publication.expect(amount: "2000000000000000000", network: "robinhood")
        try await publication.expect(token, amount: "20", network: "robinhood")
        await service.cancel()
    }
}
