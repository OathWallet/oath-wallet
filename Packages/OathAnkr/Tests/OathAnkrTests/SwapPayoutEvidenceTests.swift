import XCTest
@testable import OathAnkr

final class SwapPayoutEvidenceTests: XCTestCase {
    func testLiveReportedTronPayoutReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["OATH_SWAP_PAYOUT_LIVE"] == "1" else { throw XCTSkip("Opt-in public mainnet receipt read; never signs or broadcasts") }
        let fixture = try live()
        let client = try TronSendClient(network: .mainnet)
        let verified = try await client.confirmedSwapPayout(hash: XCTUnwrap(fixture["transaction"]["txID"].string),
            recipient: XCTUnwrap(fixture["expected"]["recipient"].string), reference: "native", amount: "33639177")
        XCTAssertTrue(verified)
    }
    private func live() throws -> TronJSON {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bnb-tron-completed", withExtension: "json", subdirectory: "Fixtures/SwapPayout"))
        return try JSONDecoder().decode(TronJSON.self, from: Data(contentsOf: url))
    }
    private func replacing(_ value: TronJSON, _ key: String, _ replacement: TronJSON) -> TronJSON {
        var fields = value.fields ?? [:]; fields[key] = replacement; return .object(fields)
    }

    func testReportedBNBToTronPayoutUsesExecutedAmountNotEstimate() throws {
        let fixture = try live(), body = fixture["transaction"], info = fixture["receipt"]
        let hash = try XCTUnwrap(body["txID"].string), owner = try XCTUnwrap(fixture["expected"]["recipient"].string)
        let transaction = try TronDecoding.transaction(hash: hash, body: body, receipt: info)
        // Direct native transfers have no receipt.result=SUCCESS; their successful
        // contractRet plus solidified inclusion is the confirmation evidence.
        XCTAssertTrue(info["receipt"]["result"].isNull)
        XCTAssertTrue(try SwapPayoutEvidence.tron(transaction, hash: hash, recipient: owner, reference: "native", amount: "33639177"))
        XCTAssertFalse(try SwapPayoutEvidence.tron(transaction, hash: hash, recipient: owner, reference: "native", amount: "33636047"))
        XCTAssertFalse(try SwapPayoutEvidence.tron(transaction, hash: String(repeating: "b", count: 64), recipient: owner, reference: "native", amount: "33639177"))
        XCTAssertFalse(try SwapPayoutEvidence.tron(transaction, hash: hash, recipient: owner, reference: TronIdentity.usdt, amount: "33639177"))
        XCTAssertFalse(try SwapPayoutEvidence.tron(transaction, hash: hash, recipient: transaction.payer, reference: "native", amount: "33639177"))
        let pending = try TronDecoding.transaction(hash: hash, body: body, receipt: info, solidHeight: transaction.block - 1)
        XCTAssertFalse(try SwapPayoutEvidence.tron(pending, hash: hash, recipient: owner, reference: "native", amount: "33639177"))
        let failed = try TronDecoding.transaction(hash: hash, body: body, receipt: replacing(info, "result", .string("FAILED")))
        XCTAssertFalse(try SwapPayoutEvidence.tron(failed, hash: hash, recipient: owner, reference: "native", amount: "33639177"))
    }

    func testCompletedTronDirectPayoutCanExceedTheReportedAmount() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tron-direct-usdt", withExtension: "json", subdirectory: "Fixtures/SwapPayout"))
        let fixture = try JSONDecoder().decode(TronJSON.self, from: Data(contentsOf: url))
        let body = fixture["transaction"], info = fixture["receipt"]
        let hash = try XCTUnwrap(body["txID"].string)
        let owner = "TAB3SQEx67tFzXGpXd5L1Vgd2TdHGT6TyA"
        let tx = try TronDecoding.transaction(hash: hash, body: body, receipt: info)
        func credit(_ minimum: String, to address: String = owner, evidence: TronJSON = body) throws -> String? {
            try SwapPayoutEvidence.directTronCredit(tx, body: evidence, recipient: address, reference: TronIdentity.usdt, minimum: minimum)
        }
        XCTAssertEqual(try credit("1998029544"), "1998102791")
        XCTAssertNil(try credit("1998102792"))
        XCTAssertNil(try credit("0"))
        XCTAssertNil(try credit("1998029544", to: tx.payer))
        XCTAssertNil(try credit("1998029544", evidence: replacing(body, "raw_data", .object([:]))))
        XCTAssertNil(try SwapPayoutEvidence.tronCredit(tx, hash: hash, recipient: owner, reference: TronIdentity.usdt, amount: "1998029544"))
        XCTAssertEqual(try SwapPayoutEvidence.netCredit(credits: ["20936345858970948115"], debits: ["7"], amount: "20936345858970950000"), "20936345858970948108")
    }

    func testTronInternalNativeSplitCreditsRejectFailedCallsAndNetDebits() throws {
        let fixture = try live(), original = fixture["transaction"]
        let hash = try XCTUnwrap(original["txID"].string), owner = try XCTUnwrap(fixture["expected"]["recipient"].string)
        let from = original["raw_data"]["contract"].array![0]["parameter"]["value"]["owner_address"].string!
        func internalCall(_ to: String, _ amount: String, token: String? = nil, rejected: Bool = false) -> TronJSON {
            var value: [String: TronJSON] = ["callValue": .number(amount)]
            if let token { value["tokenId"] = .string(token) }
            return .object(["caller_address": .string(from), "transferTo_address": .string(to), "callValueInfo": .array([.object(value)]), "rejected": .bool(rejected)])
        }
        let contract: TronJSON = .object(["type": .string("TriggerSmartContract"), "parameter": .object(["value": .object([
            "owner_address": .string(from), "contract_address": .string(from)])])])
        let body = replacing(original, "raw_data", .object(["contract": .array([contract])]))
        let calls = [internalCall(owner, "100", token: ""), internalCall(owner, "200"), internalCall(owner, "900", rejected: true), internalCall(owner, "400", token: "1000001")]
        let info = replacing(fixture["receipt"], "internal_transactions", .array(calls))
        let decoded = try TronDecoding.transaction(hash: hash, body: body, receipt: info)
        XCTAssertTrue(try SwapPayoutEvidence.tron(decoded, hash: hash, recipient: owner, reference: "native", amount: "300"))
        XCTAssertTrue(try SwapPayoutEvidence.tron(decoded, hash: hash, recipient: owner, reference: "1000001", amount: "400"))
        XCTAssertFalse(try SwapPayoutEvidence.tron(decoded, hash: hash, recipient: owner, reference: "native", amount: "1600"))
    }

    func testExactIntegerNetCreditAcrossAssetsAndPrecisions() throws {
        for amount in ["1", "33639177", "10114230540401634716", String(repeating: "9", count: 77)] {
            XCTAssertTrue(try SwapPayoutEvidence.matches(credits: [amount, "7"], debits: ["7"], amount: amount))
            XCTAssertFalse(try SwapPayoutEvidence.matches(credits: [amount], debits: ["1"], amount: amount))
        }
        XCTAssertTrue(try SwapPayoutEvidence.matches(credits: ["5"], debits: [], amount: "005"))
        XCTAssertFalse(try SwapPayoutEvidence.matches(credits: ["0"], debits: [], amount: "0"))
        XCTAssertThrowsError(try SwapPayoutEvidence.matches(credits: ["1.5"], debits: [], amount: "1"))
    }

    func testReportedAmountMustBeAnExactOrRoundedRepresentationOfTheCredit() {
        XCTAssertTrue(SwapPayoutEvidence.matchesReportedAmount("99999999999999995", actual: "99999999999999995"))
        XCTAssertTrue(SwapPayoutEvidence.matchesReportedAmount("100000000000000000", actual: "99999999999999995"))
        XCTAssertTrue(SwapPayoutEvidence.matchesReportedAmount("20936345858970948000", actual: "20936345858970948108"))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("20936345858970948107", actual: "20936345858970948108"))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("20936345858971000000", actual: "20936345858970948108"))
        XCTAssertTrue(SwapPayoutEvidence.matchesReportedAmount("1623998685294755900", actual: "1623998685294755833", decimals: 18))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("1623998685294756001", actual: "1623998685294755833", decimals: 18))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("1623998685294755700", actual: "1623998685294755833", decimals: 18))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("100", actual: "99"))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("0", actual: "0"))
        XCTAssertFalse(SwapPayoutEvidence.matchesReportedAmount("-1", actual: "-1"))
    }

    func testSolanaFinalizedChangesKeepMintDecimalsAndCaseSensitiveSignature() throws {
        let tx = SolanaTransaction(signature: "CaseSensitive", slot: 2, timestamp: nil, failed: false, fee: "5000",
            changes: [.init(mint: "native", decimals: 9, amount: "33", direction: "incoming"),
                      .init(mint: "TokenMint", decimals: 6, amount: "15", direction: "incoming")], tokenAccounts: [], raw: Data())
        for (reference, decimals, amount) in [("native", 9, "33"), ("TokenMint", 6, "15")] {
            XCTAssertTrue(try SwapPayoutEvidence.solana(tx, hash: tx.signature, reference: reference, decimals: decimals, amount: amount))
            XCTAssertFalse(try SwapPayoutEvidence.solana(tx, hash: "casesensitive", reference: reference, decimals: decimals, amount: amount))
            XCTAssertFalse(try SwapPayoutEvidence.solana(tx, hash: tx.signature, reference: reference, decimals: decimals + 1, amount: amount))
        }
    }

    func testSuiRequiresSuccessfulCheckpointAndExactCoinTypeOwner() throws {
        let owner = try SuiIdentity.address("0x123")
        let tx = SuiTransaction(hash: "Digest", checkpoint: 10, timestamp: 1, failed: false, fee: nil, netGas: "0", sender: "sender", owner: owner,
            movements: [.init(reference: "native", token: nil, direction: "incoming", amount: "20"),
                        .init(reference: "0x3::usd::USD", token: nil, direction: "incoming", amount: "40")], raw: Data())
        XCTAssertTrue(try SwapPayoutEvidence.sui(tx, hash: "Digest", recipient: owner, reference: "0x2::sui::SUI", amount: "20"))
        XCTAssertTrue(try SwapPayoutEvidence.sui(tx, hash: "Digest", recipient: owner, reference: "0x3::usd::USD", amount: "40"))
        XCTAssertFalse(try SwapPayoutEvidence.sui(tx, hash: "Digest", recipient: "0x124", reference: "native", amount: "20"))
        XCTAssertFalse(try SwapPayoutEvidence.sui(tx, hash: "digest", recipient: owner, reference: "native", amount: "20"))
    }
}
