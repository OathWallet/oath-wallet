import Foundation
import stellarsdk

enum StellarSwapPayout {
    /// Read protocol events from finalized metadata, not optional diagnostic logs.
    /// v4 also emits these events for classic assets and native XLM.
    static func matches(_ value: StellarJSON, hash: String, recipient: String, reference: String, amount: String) throws -> Bool {
        let credit = try Self.credit(value, hash: hash, recipient: recipient, reference: reference, amount: amount)
        return SwapPayoutEvidence.isExactCredit(credit, amount: amount)
    }

    static func credit(_ value: StellarJSON, hash: String, recipient: String, reference: String, amount: String, decimals: Int? = nil) throws -> String? {
        guard value["status"].string == "SUCCESS", value["txHash"].string == hash,
              let ledger = value["ledger"].integer, ledger > 0,
              let timestamp = value["createdAt"].string.flatMap(TimeInterval.init), timestamp > 0,
              let encoded = value["resultMetaXdr"].string, let bytes = Data(base64Encoded: encoded),
              bytes.count <= 2_000_000 else { return nil }
        let metadata = try XDRDecoder.decode(TransactionMetaXDR.self, data: bytes)
        guard try Data(XDREncoder.encode(metadata)) == bytes else { throw StellarSendError.malformed }
        let events: [ContractEventXDR]
        switch metadata {
        case .transactionMetaV4(let meta): events = meta.operations.flatMap(\.events)
        case .transactionMetaV3(let meta): events = meta.sorobanMeta?.events ?? []
        default: return nil // Older classic receipts use indexed history.
        }
        let owner = try StellarIdentity.address(recipient)
        let token = try StellarIdentity.reference(reference)
        var credits: [String] = [], debits: [String] = []
        guard events.count <= 10_000 else { throw StellarSendError.malformed }
        for event in events where event.type == ContractEventType.contract.rawValue {
            guard let contract = event.hash,
                  try StellarIdentity.reference(StellarIdentity.encode(Array(contract.wrapped), version: 16)) == token,
                  case .v0(let body) = event.body else { continue }
            let topics = try body.topics.map { StellarJSON.string(Data(try XDREncoder.encode($0)).base64EncodedString()) }
            guard let first = topics.first, let kind = try? StellarDecoding.scText(first), ["transfer", "mint", "burn", "clawback"].contains(kind) else { continue }
            // An unrelated event in the same batch is not a malformed payout.
            guard topics.dropFirst().contains(where: { (try? StellarDecoding.scAddress($0)) == owner }) else { continue }
            let row: StellarJSON = .object([
                "topic": .array(topics), "contractId": .string(StellarIdentity.encode(Array(contract.wrapped), version: 16)),
                "id": .string(String(credits.count + debits.count)), "txHash": .string(hash),
                "ledger": .number(String(ledger)), "ledgerClosedAt": .string(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: timestamp))),
                "inSuccessfulContractCall": .bool(true), "value": .string(Data(try XDREncoder.encode(body.data)).base64EncodedString())
            ])
            if let parsed = try StellarDecoding.event(row, owner: owner) {
                if parsed.direction == "incoming" { credits.append(parsed.amount) }
                if parsed.direction == "outgoing" { debits.append(parsed.amount) }
            }
        }
        return try SwapPayoutEvidence.netCredit(credits: credits, debits: debits, amount: amount, decimals: decimals)
    }
}
