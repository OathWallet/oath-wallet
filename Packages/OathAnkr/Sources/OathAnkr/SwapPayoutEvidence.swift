import Foundation

/// Transaction-scoped credit evidence. Never infer delivery from a wallet balance,
/// a quote, or a confirmed source deposit. Amounts remain exact atomic integers.
public enum SwapPayoutEvidence {
    public static func tron(_ transaction: TronTransaction, hash: String, recipient: String,
                            reference: String, amount: String) throws -> Bool {
        guard transaction.hash == hash, transaction.confirmed, !transaction.failed else { return false }
        let owner = try TronIdentity.address(recipient)
        let token = reference == "native" || TronIdentity.isTRC10(reference) ? reference : try TronIdentity.address(reference)
        let credits = transaction.events.filter { $0.reference == token && $0.to == owner }.map(\.amount)
        let debits = transaction.events.filter { $0.reference == token && $0.from == owner }.map(\.amount)
        return try matches(credits: credits, debits: debits, amount: amount)
    }

    public static func solana(_ transaction: SolanaTransaction, hash: String, reference: String,
                              decimals: Int, amount: String) throws -> Bool {
        guard transaction.signature == hash, !transaction.failed else { return false }
        let changes = transaction.changes.filter { $0.mint == reference && $0.decimals == decimals }
        return try matches(credits: changes.filter { $0.direction == "incoming" }.map(\.amount),
                           debits: changes.filter { $0.direction == "outgoing" }.map(\.amount), amount: amount)
    }

    public static func sui(_ transaction: SuiTransaction, hash: String, recipient: String,
                           reference: String, amount: String) throws -> Bool {
        guard transaction.hash == hash, !transaction.failed, transaction.checkpoint > 0,
              transaction.owner == (try SuiIdentity.address(recipient)) else { return false }
        let token = try SuiIdentity.reference(reference)
        let changes = transaction.movements.filter { $0.reference == token }
        return try matches(credits: changes.filter { $0.direction == "incoming" }.map(\.amount),
                           debits: changes.filter { $0.direction == "outgoing" }.map(\.amount), amount: amount)
    }

    public static func matches(credits: [String], debits: [String], amount: String) throws -> Bool {
        let expected = try TronIdentity.quantity(.string(amount))
        guard expected != "0", credits.count <= 100_000, debits.count <= 100_000 else { return false }
        var net = "0"
        for credit in credits { net = StellarIdentity.sum(net, try TronIdentity.quantity(.string(credit))) }
        for debit in debits { net = StellarIdentity.sum(net, "-" + (try TronIdentity.quantity(.string(debit)))) }
        return net == expected
    }
}
