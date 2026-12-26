import Foundation

/// Local feedback for a swap quote. Only an explicit Max action may try a lower input.
public struct SolanaSwapFundingShortfall: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case amount, networkFee, additionalCosts, minimumBalance }
    public let reason: Reason
    public let suggestedInput: UInt64
}

public struct SolanaSwapSpend: Sendable {
    /// Only these reviewed Solana programs can fund an order and its escrow.
    public enum Bridge: String, Sendable {
        case swiftV2 = "mayan"
        case fastMCTP = "mayanFastMCTP"

        var account: (program: String, size: Int) {
            switch self {
            case .swiftV2: ("mayan34VedncxdK2XobtvWFDXQASUTBXhUVzt2kKgny", 10)
            case .fastMCTP: ("Gx9rivpS3YR8pBFwMuP6omYqVxunpLvLkNn7ubNyuZZ5", 213)
            }
        }
    }

    let input: UInt64
    let additionalSOL: UInt64
    let retainedForRoute: UInt64
    let maximum: Bool
    let bridge: Bridge?

    public init(nativeInput: UInt64, additionalSOL: UInt64, maximum: Bool, retainedForRoute: UInt64 = 0,
                bridge: Bridge? = nil) {
        self.input = nativeInput
        self.additionalSOL = additionalSOL
        self.retainedForRoute = retainedForRoute
        self.maximum = maximum
        self.bridge = bridge
    }

    private func remaining(_ balance: UInt64, after debit: UInt64) -> UInt64 {
        balance > debit ? balance - debit : 0
    }

    func check(balance: UInt64, fee: UInt64, retainedRent: UInt64) throws {
        let afterFee = remaining(balance, after: fee)
        let afterCosts = remaining(afterFee, after: additionalSOL)
        let available = remaining(afterCosts, after: retainedRent)
        let reason: SolanaSwapFundingShortfall.Reason
        if input > balance { reason = .amount }
        else if fee > balance || input > afterFee { reason = .networkFee }
        else if additionalSOL > afterFee || input > afterCosts { reason = .additionalCosts }
        else if retainedRent > afterCosts || input > available { reason = .minimumBalance }
        else { return }
        // Leave one quoted fee of headroom for the fresh blockhash and priority fee at confirmation.
        throw SolanaSwapFundingShortfall(reason: reason, suggestedInput: remaining(available, after: fee))
    }

    func shortfall(_ error: SolanaJSON, logs: SolanaJSON, inner: SolanaJSON = .null,
                   transaction: WalletConnectSolanaTransaction,
                   keys: [String], owner: String, retainedRent: UInt64) -> SolanaSwapFundingShortfall? {
        if error.string == "InsufficientFundsForFee", transaction.feePayer == owner {
            return .init(reason: .networkFee, suggestedInput: 0)
        }
        if let index = error["InsufficientFundsForRent"]["account_index"].integer,
           index < UInt64(keys.count), keys[Int(index)] == owner {
            return .init(reason: .minimumBalance, suggestedInput: remaining(input, after: retainedRent))
        }
        // A program's custom error 1 has many meanings. Attribute a System transfer failure
        // only to a transfer instruction debiting this account and the runtime's own shortfall.
        guard let instructionError = error["InstructionError"].array, instructionError.count == 2,
              let index = instructionError[0].integer, index < UInt64(transaction.instructions.count),
              instructionError[1]["Custom"].integer == 1 else { return nil }
        let instruction = transaction.instructions[Int(index)]
        guard keys.indices.contains(instruction.program), let lines = logs.array else { return nil }
        let system = SolanaSendCrypto.system
        let nested = keys[instruction.program] != system
        let amount: UInt64?
        if nested {
            // The runtime reports the outer instruction's index. Match the last CPI
            // from that instruction, with the signer among its supplied accounts.
            guard instruction.accounts.contains(where: { keys.indices.contains($0) && keys[$0] == owner }),
                  let group = inner.array?.last, group["index"].integer == index,
                  let call = group["instructions"].array?.last else { return nil }
            amount = Self.innerDebit(call, keys: keys, owner: owner)
        } else {
            guard let from = instruction.accounts.first, keys.indices.contains(from), keys[from] == owner else { return nil }
            amount = Self.systemDebit(instruction.data)
        }
        guard let amount, amount > 0 else { return nil }
        let prefix = "Transfer: insufficient lamports "
        for (i, log) in lines.enumerated().reversed() {
            guard let line = log.string, line.utf8.count <= 100, line.hasPrefix(prefix) else { continue }
            if nested {
                guard i > 0, i + 1 < lines.count,
                      lines[i-1].string?.hasPrefix("Program \(system) invoke [") == true,
                      lines[i+1].string == "Program \(system) failed: custom program error: 0x1" else { return nil }
            }
            let halves = line.dropFirst(prefix.count).components(separatedBy: ", need ")
            guard halves.count == 2, let available = UInt64(halves[0]), let required = UInt64(halves[1]),
                  required == amount, required > available else { return nil }
            return .init(reason: .additionalCosts, suggestedInput: remaining(remaining(input, after: required - available), after: retainedRent))
        }
        return nil
    }

    private static func innerDebit(_ call: SolanaJSON, keys: [String], owner: String) -> UInt64? {
        if let program = call["programId"].string {
            let parsed = call["parsed"]
            guard program == SolanaSendCrypto.system, let type = parsed["type"].string,
                  type == "transfer" || type == "createAccount", parsed["info"]["source"].string == owner else { return nil }
            return parsed["info"]["lamports"].integer
        }
        // Compiled RPC responses index the full, lookup-table-expanded key list.
        guard let program = call["programIdIndex"].integer, program < UInt64(keys.count),
              keys[Int(program)] == SolanaSendCrypto.system,
              let from = call["accounts"].array?.first?.integer, from < UInt64(keys.count), keys[Int(from)] == owner,
              let encoded = call["data"].string, let data = try? SolanaSendCrypto.decode(encoded) else { return nil }
        return systemDebit(data)
    }

    private static func systemDebit(_ data: Data) -> UInt64? {
        // System Transfer and CreateAccount both start with a u32 tag and u64 lamports.
        guard (data.count == 12 && data.starts(with: [2, 0, 0, 0])) ||
              (data.count == 52 && data.starts(with: [0, 0, 0, 0])) else { return nil }
        return data.dropFirst(4).prefix(8).reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
