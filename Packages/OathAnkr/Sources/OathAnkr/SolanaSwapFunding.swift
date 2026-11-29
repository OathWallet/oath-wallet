import Foundation

/// Local feedback for a swap quote. Only an explicit Max action may try a lower input.
public struct SolanaSwapFundingShortfall: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case amount, networkFee, additionalCosts, minimumBalance }
    public let reason: Reason
    public let suggestedInput: UInt64
}

public struct SolanaSwapSpend: Sendable {
    let input: UInt64
    let additionalSOL: UInt64
    let retainedForRoute: UInt64
    let maximum: Bool

    public init(nativeInput: UInt64, additionalSOL: UInt64, maximum: Bool, retainedForRoute: UInt64 = 0) {
        self.input = nativeInput
        self.additionalSOL = additionalSOL
        self.retainedForRoute = retainedForRoute
        self.maximum = maximum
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

    func shortfall(_ error: SolanaJSON, logs: SolanaJSON, transaction: WalletConnectSolanaTransaction,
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
        guard keys[instruction.program] == SolanaSendCrypto.system,
              instruction.data.starts(with: [2, 0, 0, 0]),
              let from = instruction.accounts.first, keys[from] == owner else { return nil }
        let prefix = "Transfer: insufficient lamports "
        for log in logs.array ?? [] {
            guard let line = log.string, line.utf8.count <= 100, line.hasPrefix(prefix) else { continue }
            let halves = line.dropFirst(prefix.count).components(separatedBy: ", need ")
            guard halves.count == 2, let available = UInt64(halves[0]), let required = UInt64(halves[1]),
                  required > available else { continue }
            return .init(reason: .additionalCosts, suggestedInput: remaining(remaining(input, after: required - available), after: retainedRent))
        }
        return nil
    }
}
