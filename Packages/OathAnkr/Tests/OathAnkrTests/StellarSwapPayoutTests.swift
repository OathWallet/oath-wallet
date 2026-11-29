import XCTest
import stellarsdk
@testable import OathAnkr

final class StellarSwapPayoutTests: XCTestCase {
    let owner = "GBEBCRCJ5VX7GERSGJ5XGJX7K2CHNVQB67K2KGCX7RFGMCBIIZQ5E4GY"

    func testFinalizedMetadataCoversNativeClassicAndContractCredits() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "events", withExtension: "json", subdirectory: "Fixtures/Stellar"))
        let rows = try JSONDecoder().decode(StellarJSON.self, from: Data(contentsOf: url))["result"]["events"].array!
        for row in [rows[0], rows[2]] {
            let parsed = try XCTUnwrap(StellarDecoding.event(row, owner: owner))
            let value = try receipt([row], hash: parsed.hash)
            XCTAssertTrue(try StellarSwapPayout.matches(value, hash: parsed.hash, recipient: owner, reference: parsed.reference, amount: parsed.amount))
            XCTAssertFalse(try StellarSwapPayout.matches(value, hash: parsed.hash, recipient: owner, reference: parsed.reference, amount: "1"))
            XCTAssertFalse(try StellarSwapPayout.matches(value, hash: String(repeating: "a", count: 64), recipient: owner, reference: parsed.reference, amount: parsed.amount))
            var failed = value.fields!; failed["status"] = .string("FAILED")
            XCTAssertFalse(try StellarSwapPayout.matches(.object(failed), hash: parsed.hash, recipient: owner, reference: parsed.reference, amount: parsed.amount))
            var malformed = value.fields!
            malformed["resultMetaXdr"] = .string((Data(base64Encoded: value["resultMetaXdr"].string!)! + Data([0])).base64EncodedString())
            XCTAssertThrowsError(try StellarSwapPayout.matches(.object(malformed), hash: parsed.hash, recipient: owner, reference: parsed.reference, amount: parsed.amount))
        }
        let split = Array(rows[3...5]), parsed = try split.compactMap { try StellarDecoding.event($0, owner: owner) }
        let total = parsed.reduce("0") { StellarIdentity.sum($0, $1.amount) }
        let value = try receipt(split, hash: parsed[0].hash)
        XCTAssertTrue(try StellarSwapPayout.matches(value, hash: parsed[0].hash, recipient: owner, reference: parsed[0].reference, amount: total))
        XCTAssertFalse(try StellarSwapPayout.matches(value, hash: parsed[0].hash, recipient: owner, reference: "native", amount: total))
    }

    private func receipt(_ rows: [StellarJSON], hash: String) throws -> StellarJSON {
        let events = try rows.map { row -> ContractEventXDR in
            var contract = WrappedData32(); contract.wrapped = Data(try StellarIdentity.bytes(row["contractId"].string!, version: 16))
            let topics = try row["topic"].array!.map { try XDRDecoder.decode(SCValXDR.self, data: Data(base64Encoded: $0.string!)!) }
            let value = try XDRDecoder.decode(SCValXDR.self, data: Data(base64Encoded: row["value"].string!)!)
            return ContractEventXDR(ext: .void, hash: contract, type: ContractEventType.contract.rawValue,
                body: .v0(ContractEventBodyV0XDR(topics: topics, data: value)))
        }
        let empty = LedgerEntryChangesXDR(LedgerEntryChanges: [])
        let meta = TransactionMetaXDR.transactionMetaV4(TransactionMetaV4XDR(ext: .void, txChangesBefore: empty,
            operations: [OperationMetaV2XDR(ext: .void, changes: empty, events: events)], txChangesAfter: empty,
            events: [], diagnosticEvents: []))
        return .object(["status": .string("SUCCESS"), "txHash": .string(hash), "ledger": .number("60345653"),
            "createdAt": .string("1766000000"), "resultMetaXdr": .string(Data(try XDREncoder.encode(meta)).base64EncodedString())])
    }
}
