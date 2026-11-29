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
        XCTAssertFalse(try SwapPayoutEvidence.matches(credits: ["0"], debits: [], amount: "0"))
        XCTAssertThrowsError(try SwapPayoutEvidence.matches(credits: ["1.5"], debits: [], amount: "1"))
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
