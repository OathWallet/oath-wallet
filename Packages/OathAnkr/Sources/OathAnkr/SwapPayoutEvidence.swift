import Foundation

/// Transaction-scoped credit evidence. Never infer delivery from a wallet balance,
/// a quote, or a confirmed source deposit. Amounts remain exact atomic integers.
public enum SwapPayoutEvidence {
    /// LI.FI can serialize a confirmed payout rounded to 16 or 17 significant
    /// digits. Match only those decimal representations of the proven net credit.
    /// Callers persist the original ledger integer, including its low digits.
    public static func matchesReportedAmount(_ reported: String, actual: String, decimals: Int? = nil) -> Bool {
        guard actual.first != "0", !actual.isEmpty, actual.utf8.count <= 78,
              actual.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        if actual == reported { return true }
        for precision in 16...17 where actual.count > precision {
            let tail = actual.dropFirst(precision)
            let leading = String(actual.prefix(precision))
            let rounded = tail.first! >= "5" ? AptosIdentity.add(leading, "1") : leading
            if rounded + String(repeating: "0", count: tail.count) == reported { return true }
        }
        // Some trackers format a floating-point value in whole-token units
        // before converting it back to atoms (e.g. a Layerswap CELO payout).
        // Reproduce only that exact string. Settlement always uses ledger atoms.
        guard actual.count > 15, reported.last == "0", let decimals, (0...38).contains(decimals),
              let units = Double(actual + "e-" + String(decimals)),
              let displayed = Decimal(string: String(units), locale: Locale(identifier: "en_US_POSIX")) else { return false }
        let atoms = Decimal(sign: .plus, exponent: decimals, significand: displayed)
        return NSDecimalNumber(decimal: atoms).stringValue == reported
    }

    public static func tron(_ transaction: TronTransaction, hash: String, recipient: String,
                            reference: String, amount: String) throws -> Bool {
        let credit = try tronCredit(transaction, hash: hash, recipient: recipient, reference: reference, amount: amount)
        return SwapPayoutEvidence.isExactCredit(credit, amount: amount)
    }

    public static func tronCredit(_ transaction: TronTransaction, hash: String, recipient: String,
                            reference: String, amount: String, decimals: Int? = nil) throws -> String? {
        guard transaction.hash == hash, transaction.confirmed, !transaction.failed else { return nil }
        let owner = try TronIdentity.address(recipient)
        let token = reference == "native" || TronIdentity.isTRC10(reference) ? reference : try TronIdentity.address(reference)
        let credits = transaction.events.filter { $0.reference == token && $0.to == owner }.map(\.amount)
        let debits = transaction.events.filter { $0.reference == token && $0.from == owner }.map(\.amount)
        return try netCredit(credits: credits, debits: debits, amount: amount, decimals: decimals)
    }

    /// A completed bridge can pay more than its tracker reports. For a direct
    /// TRC-20 payment, independently bind the sole transfer log to the signed
    /// contract call, its recipient and its exact amount before accepting it.
    static func directTronCredit(_ transaction: TronTransaction, body: TronJSON, recipient: String,
                                 reference: String, minimum: String) throws -> String? {
        guard try EVMSendAmount.checked(minimum) != "0", transaction.confirmed, !transaction.failed, body["txID"].string == transaction.hash,
              let calls = body["raw_data"]["contract"].array, calls.count == 1,
              calls[0]["type"].string == "TriggerSmartContract",
              reference != "native", !TronIdentity.isTRC10(reference) else { return nil }
        let call = calls[0]["parameter"]["value"]
        let owner = try TronIdentity.address(recipient)
        let token = try TronIdentity.address(reference)
        let movements = transaction.events.filter { $0.amount != "0" }
        guard let emitter = call["contract_address"].string, try TronIdentity.address(emitter) == token,
              let data = call["data"].string, movements.count == 1, let credit = movements.first,
              credit.reference == token, credit.from == transaction.payer, credit.from != owner, credit.to == owner,
              !EVMSendAmount.less(credit.amount, minimum),
              try TronSendCrypto.hex(TronSendCrypto.transferData(recipient: owner, amount: credit.amount)) == data.lowercased()
        else { return nil }
        return credit.amount
    }

    public static func solana(_ transaction: SolanaTransaction, hash: String, reference: String,
                              decimals: Int, amount: String) throws -> Bool {
        let credit = try solanaCredit(transaction, hash: hash, reference: reference, decimals: decimals, amount: amount)
        return SwapPayoutEvidence.isExactCredit(credit, amount: amount)
    }

    public static func solanaCredit(_ transaction: SolanaTransaction, hash: String, reference: String,
                              decimals: Int, amount: String) throws -> String? {
        guard transaction.signature == hash, !transaction.failed else { return nil }
        let changes = transaction.changes.filter { $0.mint == reference && $0.decimals == decimals }
        return try netCredit(credits: changes.filter { $0.direction == "incoming" }.map(\.amount),
                           debits: changes.filter { $0.direction == "outgoing" }.map(\.amount), amount: amount, decimals: decimals)
    }

    public static func sui(_ transaction: SuiTransaction, hash: String, recipient: String,
                           reference: String, amount: String) throws -> Bool {
        let credit = try suiCredit(transaction, hash: hash, recipient: recipient, reference: reference, amount: amount)
        return SwapPayoutEvidence.isExactCredit(credit, amount: amount)
    }

    public static func suiCredit(_ transaction: SuiTransaction, hash: String, recipient: String,
                           reference: String, amount: String, decimals: Int? = nil) throws -> String? {
        guard transaction.hash == hash, !transaction.failed, transaction.checkpoint > 0,
              transaction.owner == (try SuiIdentity.address(recipient)) else { return nil }
        let token = try SuiIdentity.reference(reference)
        let changes = transaction.movements.filter { $0.reference == token }
        return try netCredit(credits: changes.filter { $0.direction == "incoming" }.map(\.amount),
                           debits: changes.filter { $0.direction == "outgoing" }.map(\.amount), amount: amount, decimals: decimals)
    }

    public static func matches(credits: [String], debits: [String], amount: String) throws -> Bool {
        let credit = try netCredit(credits: credits, debits: debits, amount: amount)
        return SwapPayoutEvidence.isExactCredit(credit, amount: amount)
    }

    static func isExactCredit(_ credit: String?, amount: String) -> Bool {
        guard let credit else { return false }
        return credit == amount.drop(while: { $0 == "0" })
    }

    public static func netCredit(credits: [String], debits: [String], amount: String, decimals: Int? = nil) throws -> String? {
        let expected = try TronIdentity.quantity(.string(amount))
        guard expected != "0", credits.count <= 100_000, debits.count <= 100_000 else { return nil }
        var net = "0"
        for credit in credits { net = StellarIdentity.sum(net, try TronIdentity.quantity(.string(credit))) }
        for debit in debits { net = StellarIdentity.sum(net, "-" + (try TronIdentity.quantity(.string(debit)))) }
        return matchesReportedAmount(expected, actual: net, decimals: decimals) ? net : nil
    }
}
