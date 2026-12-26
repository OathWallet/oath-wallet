import GRDB
import XCTest
@testable import OathAnkr
@testable import OathDatabase

private func updating<P: Codable>(_ plan: P, _ field: String, _ value: Any) throws -> P {
    var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
    fields[field] = value
    return try JSONDecoder().decode(P.self, from: JSONSerialization.data(withJSONObject: fields))
}

extension EVMSendJournalTests {
    func testSignedBaseSwapReservesTokenAndFeeAcrossReopenWithoutLockingSender() async throws {
        let (db, folder, p) = try await fixture(network: .base)
        defer { try? FileManager.default.removeItem(at: folder) }
        let token = "0x" + String(repeating: "a", count: 40)
        let first = EVMSendPlan(network: .base, sender: p.sender, recipient: p.recipient, reference: "native",
            decimals: 18, requestedAmount: "0", amount: "0", assetBalance: p.nativeBalance, nativeBalance: p.nativeBalance,
            nonce: p.nonce, gasLimit: 50000, maxFeePerGas: p.maxFeePerGas, maxPriorityFeePerGas: p.maxPriorityFeePerGas,
            blockHeight: p.blockHeight, call: try EVMContractCall(hex: "0x12345678"),
            pendingState: .init(confirmedNonce: p.nonce, reservations: []), swapSpend: .token(reference: token, amount: "123"))
        let id = "swap:" + String(repeating: "c", count: 64)
        try await draft(id, plan: first, db: db)
        do { try await db.queueEVMSend(sendID: id, plan: first); XCTFail("Untracked contract call") }
        catch { XCTAssertEqual(error as? EVMSendError, .changed) }
        try await db.trackNativeSwap(id: id, walletID: "w1", accountID: "a1", network: "base", source: 8453,
                                     destination: 8453, tool: "fixture", stage: "swap", pay: "cbETH", receive: "USDC",
                                     payReference: token)
        try await db.queueEVMSend(sendID: id, plan: first)
        try await db.journalEVMSignature(sendID: id, signed: EVMSendCrypto.sign(first, privateKey: key))
        let reopened = try await OathDatabase.open(at: folder.appendingPathComponent("db.sqlite"))
        let rows = try await reopened.evmSendReservations(network: .base, sender: p.sender)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.reference, token)
        XCTAssertEqual(row.amount, "123")
        XCTAssertFalse(row.requiresPendingState)
        XCTAssertEqual(row.nativeCost, String(first.fee))
        let balance = try EVMSendAmount.subtract(p.nativeBalance, row.nativeCost)
        let next = EVMSendPlan(network: .base, sender: p.sender, recipient: p.recipient, reference: "native",
            decimals: 18, requestedAmount: p.amount, amount: p.amount, assetBalance: balance, nativeBalance: balance,
            nonce: p.nonce + 1, gasLimit: p.gasLimit, maxFeePerGas: p.maxFeePerGas, maxPriorityFeePerGas: p.maxPriorityFeePerGas,
            blockHeight: p.blockHeight, pendingState: .init(confirmedNonce: p.nonce, reservations: rows))
        try await draft("second", wallet: 2, plan: next, db: reopened)
        try await reopened.queueEVMSend(sendID: "second", plan: next)
        try await reopened.journalEVMSignature(sendID: "second", signed: EVMSendCrypto.sign(next, privateKey: key))
        let both = try await reopened.evmSendReservations(network: .base, sender: p.sender)
        XCTAssertEqual(both.map(\.nonce), [p.nonce, p.nonce + 1])
    }

    func testOnlyExpiredUnsignedReservationCanBeReclaimed() async throws {
        let (db, folder, p) = try await fixture(network: .base)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await draft("stale", plan: p, db: db)
        try await db.queueEVMSend(sendID: "stale", plan: p)
        let expired = try updating(p, "createdAt", Date.now.addingTimeInterval(-120).timeIntervalSinceReferenceDate)
        try await db.pool.write { connection in
            try connection.execute(sql: "UPDATE evmSendPlans SET plan=? WHERE sendID='stale'",
                                   arguments: [try JSONEncoder().encode(expired)])
        }
        let reservations = try await db.evmSendReservations(network: .base, sender: p.sender)
        XCTAssertTrue(reservations.isEmpty)
        try await draft("fresh", wallet: 2, plan: p, db: db)
        try await db.queueEVMSend(sendID: "fresh", plan: p)
        let old = try await db.send("stale")
        XCTAssertEqual(old?.state, "cancelled")
    }
}

extension ArcSendJournalTests {
    func testNativeArcSendSharesPendingNonceWithEVMAdapter() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await draft("arc", plan: p, db: db)
        try await db.queueArcSend(sendID: "arc", plan: p)
        try await db.journalArcSignature(sendID: "arc", signed: ArcSendCrypto.sign(p, privateKey: key))
        let rows = try await db.evmSendReservations(network: .arc, sender: p.sender)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.nonce, p.nonce)
        XCTAssertEqual(row.nativeCost, try EVMSendAmount.add(p.amount, String(p.fee)))
        let state = EVMSendPendingState(confirmedNonce: p.nonce, reservations: rows)
        XCTAssertEqual(try state.nextNonce(confirmed: p.nonce, pending: p.nonce), p.nonce + 1)
    }
}

extension AptosSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "sequence", p.sequence + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueAptosSend(sendID: "first", plan: p)
        try await db.journalAptosSignature(sendID: "first", signed: AptosSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueAptosSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension ThorchainSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "sequence", p.sequence + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueThorchainSend(sendID: "first", plan: p)
        try await db.journalThorchainSignature(sendID: "first", signed: ThorchainSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueThorchainSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension StellarSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "sequence", p.sequence + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueStellarSend(sendID: "first", plan: p)
        try await db.journalStellarSignature(sendID: "first", signed: StellarSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueStellarSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension TonSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "sequence", p.sequence + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueTonSend(sendID: "first", plan: p)
        try await db.journalTonSignature(sendID: "first", signed: TonSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueTonSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension XrplSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "sequence", p.sequence + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueXrplSend(sendID: "first", plan: p)
        try await db.journalXrplSignature(sendID: "first", signed: XrplSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueXrplSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension NearSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "nonce", p.nonce + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueNearSend(sendID: "first", plan: p)
        try await db.journalNearSignature(sendID: "first", signed: NearSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueNearSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension PolkadotSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "nonce", p.nonce + 1)
        try await draft("first", plan: p, db: db)
        try await db.queuePolkadotSend(sendID: "first", plan: p)
        try await db.journalPolkadotSignature(sendID: "first", signed: PolkadotSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queuePolkadotSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension SolanaSendJournalTests {
    func testSPLPaymentsReserveOnlyTheSourceBalanceTheySpend() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mint = try SolanaSendCrypto.address(privateKey: Data(repeating: 6, count: 32))
        let source = try SolanaSendCrypto.address(privateKey: Data(repeating: 7, count: 32))
        let id = "solana:" + mint
        try await db.seed(networks: [], assets: [.init(id: id, networkID: "solana", reference: mint, name: "Token",
                                                     symbol: "TEST", decimals: 6)])
        func queue(_ name: String, amount: UInt64, hash: UInt8) async throws -> SolanaSendPlan {
            let plan = SolanaSendPlan(network: .mainnet, sender: p.sender, recipient: p.recipient, reference: mint,
                program: SolanaIdentity.tokenProgram, decimals: 6, requestedAmount: amount, amount: amount,
                assetBalance: 1000, nativeBalance: p.nativeBalance, blockhash: SolanaSendCrypto.encode(Data(repeating: hash, count: 32)),
                lastValidBlockHeight: 500, slot: p.slot, transactionFee: 5000,
                sources: [.init(address: source, amount: amount, balance: 100)])
            let now = Date.now.timeIntervalSince1970
            try await db.saveDraft(.init(id: name, walletID: "w1", accountID: "a1", networkID: "solana", assetID: id,
                idempotencyKey: name, recipient: p.recipient, amountAtomic: String(amount), state: "draft", createdAt: now, updatedAt: now))
            try await db.queueSolanaSend(sendID: name, plan: plan)
            return plan
        }
        let first = try await queue("first", amount: 60, hash: 3)
        try await db.journalSolanaSignature(sendID: "first", signed: SolanaSendCrypto.sign(first, privateKey: key))
        do { _ = try await queue("over", amount: 41, hash: 4); XCTFail("Spent more than the shared account holds") }
        catch { XCTAssertEqual(error as? SolanaSendError, .insufficientFunds) }
        _ = try await queue("second", amount: 40, hash: 5)
    }

    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "blockhash", SolanaSendCrypto.encode(Data(repeating: 4, count: 32)))
        try await draft("first", plan: p, db: db)
        try await db.queueSolanaSend(sendID: "first", plan: p)
        try await db.journalSolanaSignature(sendID: "first", signed: SolanaSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueSolanaSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension TronSendJournalTests {
    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let next = try updating(p, "timestamp", p.timestamp + 1)
        try await draft("first", plan: p, db: db)
        try await db.queueTronSend(sendID: "first", plan: p)
        try await db.journalTronSignature(sendID: "first", signed: TronSendCrypto.sign(p, privateKey: key))
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueTronSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}

extension SuiSendJournalTests {
    func testAddressFundsReserveBothPaymentsAndGas() async throws {
        let (db, folder, p) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await draft("first", plan: p, db: db)
        try await db.queueSuiSend(sendID: "first", plan: p)
        try await db.journalSuiSignature(sendID: "first", signed: SuiSendCrypto.sign(p, privateKey: key))
        let funds = SuiSendFunds(coins: [], addressBalance: p.nativeBalance)
        let over = try SuiSendPlan.make(network: .mainnet, sender: p.sender, recipient: p.recipient, reference: "native",
            amount: p.nativeBalance - p.amount - p.gasBudget, native: funds, asset: funds, gasPrice: p.gasPrice,
            gasBudget: p.gasBudget, epoch: p.epoch, nonce: p.nonce &+ 1)
        try await draft("over", plan: over, db: db)
        do { try await db.queueSuiSend(sendID: "over", plan: over); XCTFail("Spent pending gas") }
        catch { XCTAssertEqual(error as? SuiSendError, .insufficientFunds) }
        let next = try updating(p, "nonce", p.nonce &+ 1)
        try await draft("next", wallet: 2, plan: next, db: db)
        try await db.queueSuiSend(sendID: "next", plan: next)
    }

    func testIndependentSuccessorKeepsFirstSignaturePending() async throws {
        let (db, folder, base) = try await fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        func payment(_ id: String) throws -> SuiSendPlan {
            let coin = SuiSendCoin(id: try SuiIdentity.address(id), digest: SuiSendCrypto.base58(Data(repeating: 5, count: 32)),
                                   version: 1, balance: 1_000_000_000)
            let funds = SuiSendFunds(coins: [coin], addressBalance: 0)
            return try SuiSendPlan.make(network: .mainnet, sender: base.sender, recipient: base.recipient, reference: "native",
                amount: 1_000_000, native: funds, asset: funds, gasPrice: 1000, gasBudget: 5_000_000, estimatedFee: 2_000_000, epoch: 1000)
        }
        let p = try payment("0x123"), next = try payment("0x456")
        try await draft("first", plan: p, db: db)
        try await db.queueSuiSend(sendID: "first", plan: p)
        try await db.journalSuiSignature(sendID: "first", signed: SuiSendCrypto.sign(p, privateKey: key))
        let unavailable = try await db.pendingSuiCoins(sender: p.sender)
        XCTAssertEqual(unavailable, Set(p.gasCoins.map(\.id)))
        let overlap = try payment("0x123")
        try await draft("conflict", wallet: 2, plan: overlap, db: db)
        do { try await db.queueSuiSend(sendID: "conflict", plan: overlap); XCTFail("Reused the gas coin") }
        catch { XCTAssertEqual(error as? SuiSendError, .busy) }
        try await draft("second", wallet: 2, plan: next, db: db)
        try await db.queueSuiSend(sendID: "second", plan: next)
        let first = try await db.send("first")
        XCTAssertEqual(first?.state, "signed")
        XCTAssertNotNil(first?.signedPayload)
    }
}
