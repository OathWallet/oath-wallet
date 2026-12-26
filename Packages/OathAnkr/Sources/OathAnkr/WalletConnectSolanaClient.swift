import Foundation
import OathDiagnostics

public struct WalletConnectSolanaReview: Sendable, Equatable {
    public struct Change: Sendable, Equatable {
        public let reference: String, before: UInt64, after: UInt64, decimals: Int?
        public var increase: Bool { after > before }
        public var amount: UInt64 { increase ? after - before : before - after }
    }
    public let fee: UInt64, programs: [String], changes: [Change], slot: UInt64
    public let delegations: [Delegation]
    public let inspectedAccounts: Int, totalWritableAccounts: Int
    public let newTokenAccountRent: UInt64
    public let bridgeAccountRent: UInt64
    init(fee: UInt64, programs: [String], changes: [Change], slot: UInt64,
         delegations: [Delegation] = [], inspectedAccounts: Int, totalWritableAccounts: Int,
         newTokenAccountRent: UInt64 = 0, bridgeAccountRent: UInt64 = 0) {
        self.fee = fee
        self.programs = programs
        self.changes = changes
        self.slot = slot
        self.delegations = delegations
        self.inspectedAccounts = inspectedAccounts
        self.totalWritableAccounts = totalWritableAccounts
        self.newTokenAccountRent = newTokenAccountRent
        self.bridgeAccountRent = bridgeAccountRent
    }

    public var incomplete: Bool { inspectedAccounts < totalWritableAccounts }

    /// Slot advancement alone does not change consent. Permissions do, even
    /// when the transaction's balances, fee and top-level programs are identical.
    public func matchesConsent(_ other: Self) -> Bool {
        fee == other.fee && programs == other.programs && changes == other.changes &&
        delegations == other.delegations && inspectedAccounts == other.inspectedAccounts &&
        totalWritableAccounts == other.totalWritableAccounts && newTokenAccountRent == other.newTokenAccountRent && bridgeAccountRent == other.bridgeAccountRent
    }
}

extension SolanaSendClient {
    /// Same network-verified transport as native sends. No URL supplied by a
    /// peer is accepted and there is no fallback between Solana clusters.
    public func walletConnectReview(_ request: WalletConnectSolanaRequest, measureAccountRent: Bool = false,
                                    swapSpend: SolanaSwapSpend? = nil) async throws -> [WalletConnectSolanaReview] {
        guard network == request.network else { throw SolanaSendError.wrongNetwork }
        var reviews = [WalletConnectSolanaReview]()
        for transaction in request.transactions {
            reviews.append(try await walletConnectReview(transaction, owner: request.account, minimumSlot: request.minContextSlot,
                                                          measureAccountRent: measureAccountRent, swapSpend: swapSpend))
        }
        return reviews
    }
    private func walletConnectFee(_ tx: WalletConnectSolanaTransaction, slot: UInt64) async throws -> UInt64 {
        let response = try await rpc("getFeeForMessage", [.string(tx.message.base64EncodedString()), config(slot)])
        guard case .object(let fields) = response, let raw = fields["value"] else { throw SolanaSendError.malformed }
        guard !raw.isNull else { throw SolanaSendError.expired }
        guard let fee = try value(response, slot: slot).integer, fee > 0, fee <= 10_000_000 else { throw SolanaSendError.feeTooHigh }
        return fee
    }

    private func minimumRent(_ size: Int, slot: UInt64, rentForSize: inout [Int: UInt64]) async throws -> UInt64 {
        if let rent = rentForSize[size] { return rent }
        let response = try await rpc("getMinimumBalanceForRentExemption", [.number(String(size)), config(slot)])
        guard let minimum = response.integer, minimum > 0 else { throw SolanaSendError.malformed }
        rentForSize[size] = minimum
        return minimum
    }

    /// An unfunded later leg cannot be simulated yet. Reserve the ledger and
    /// escrow, and one possible intermediary token account for native input.
    /// This ceiling never substitutes for verifying the accounts at execution.
    public func deferredBridgeRent(_ bridge: SolanaSwapSpend.Bridge, nativeInput: Bool) async throws -> UInt64 {
        guard network == .mainnet else { throw SolanaSendError.wrongNetwork }
        var rents: [Int: UInt64] = [:]
        let ledger = try await minimumRent(bridge.account.size, slot: 0, rentForSize: &rents)
        let token = try await minimumRent(165, slot: 0, rentForSize: &rents)
        guard ledger <= 100_000_000, token <= 100_000_000 else { throw SolanaSendError.feeTooHigh }
        return ledger + token * (nativeInput ? 2 : 1)
    }

    private func walletConnectReview(_ tx: WalletConnectSolanaTransaction, owner: String, minimumSlot: UInt64,
                                     measureAccountRent: Bool, swapSpend: SolanaSwapSpend?) async throws -> WalletConnectSolanaReview {
        guard try await walletConnectTransactionValid(tx, minimumSlot: minimumSlot) else { throw SolanaSendError.expired }
        var keys = tx.keys, loadedWritable = [String](), loadedReadonly = [String]()
        for lookup in tx.lookups {
            let result = try await rpc("getAccountInfo", [.string(lookup.address), .object(["encoding": .string("base64"), "commitment": .string("confirmed"), "minContextSlot": .number(String(minimumSlot))])])
            let value = try self.value(result, slot: minimumSlot)
            guard value["owner"].string == "AddressLookupTab1e1111111111111111111111111", let bytes = Self.walletConnectAccountBytes(value),
                  bytes.count >= 56, (bytes.count - 56) % 32 == 0, bytes.prefix(4) == Data([1,0,0,0]) else { throw SolanaSendError.malformed }
            for (indices, write) in [(lookup.writable, true), (lookup.readonly, false)] {
                for index in indices {
                    guard index < (bytes.count - 56) / 32 else { throw SolanaSendError.malformed }
                    let key = SolanaSendCrypto.encode(bytes.subdata(in: 56+index*32..<56+(index+1)*32))
                    if write { loadedWritable.append(key) } else { loadedReadonly.append(key) }
                }
            }
        }
        keys += loadedWritable + loadedReadonly
        guard Set(keys).count == keys.count else { throw SolanaSendError.malformed }
        // Stake instructions can transfer withdrawal authority without changing
        // the connected wallet's balance. They require a dedicated review.
        guard !tx.instructions.contains(where: { keys[$0.program] == Self.walletConnectStakeProgram }) else {
            throw SolanaSendError.unsupportedToken
        }
        let allWritable = tx.writable.sorted().map { keys[$0] } + loadedWritable
        // Never silently omit a writable account: a CPI can change its delegate
        // without moving tokens or naming the Token Program at the top level.
        let addresses = [owner] + allWritable.filter { $0 != owner }
        guard addresses.count <= 64 else { throw SolanaSendError.unsupportedToken }
        let before = try await rpc("getMultipleAccounts", [.array(addresses.map(SolanaJSON.string)), .object(["encoding": .string("base64"), "commitment": .string("confirmed"), "minContextSlot": .number(String(minimumSlot))])])
        guard let slot = before["context"]["slot"].integer, slot >= minimumSlot, let accounts = before["value"].array, accounts.count == addresses.count else { throw SolanaSendError.malformed }
        var quotedFee: UInt64?
        var retainedRent: UInt64 = 0
        if let swapSpend {
            guard let balance = accounts[0].isNull ? 0 : accounts[0]["lamports"].integer else { throw SolanaSendError.malformed }
            if swapSpend.maximum {
                let rent = try await rpc("getMinimumBalanceForRentExemption", [.number("0"), config(slot)])
                guard let minimum = rent.integer, minimum > 0, minimum <= 100_000_000 else { throw SolanaSendError.malformed }
                let retained = minimum.addingReportingOverflow(swapSpend.retainedForRoute)
                guard !retained.overflow else { throw SolanaSendError.malformed }
                retainedRent = retained.partialValue
            }
            let fee = try await walletConnectFee(tx, slot: slot)
            quotedFee = fee
            try swapSpend.check(balance: balance, fee: tx.feePayer == owner ? fee : 0, retainedRent: retainedRent)
        }
        var options: [String: SolanaJSON] = [
            "encoding": .string("base64"), "commitment": .string("confirmed"), "sigVerify": .bool(false),
            "replaceRecentBlockhash": .bool(false), "minContextSlot": .number(String(slot)),
            "accounts": .object(["encoding": .string("base64"), "addresses": .array(addresses.map(SolanaJSON.string))])]
        // A bridge can debit SOL through a nested System instruction. Inspect it locally
        // even when the input is SPL. Never forward instructions or logs to diagnostics.
        if let swapSpend, swapSpend.input > 0 || swapSpend.bridge != nil { options["innerInstructions"] = .bool(true) }
        let simulation = try await rpc("simulateTransaction", [.string(tx.bytes.base64EncodedString()), .object(options)])
        // Each dependent response must report at least the requested slot.
        // Sending minContextSlot alone does not validate its response.
        let simulated = try value(simulation, slot: slot)
        guard let simulationSlot = simulation["context"]["slot"].integer else { throw SolanaSendError.malformed }
        guard case .object(let fields) = simulated, let error = fields["err"] else { throw SolanaSendError.malformed }
        if !error.isNull {
            if let shortfall = swapSpend?.shortfall(error, logs: fields["logs"] ?? .null,
                                                     inner: fields["innerInstructions"] ?? .null, transaction: tx,
                                                     keys: keys, owner: owner, retainedRent: retainedRent) {
                throw shortfall
            }
            OathDiagnostics.record(Self.simulationError(error), component: "solana_send", operation: "simulate",
                                   context: ["chain": "solana", "stage": "quote"])
            if error.string == "BlockhashNotFound" { throw SolanaSendError.expired }
            throw SolanaSendError.simulationFailed
        }
        guard let after = simulated["accounts"].array, after.count == addresses.count else { throw SolanaSendError.malformed }
        if let swapSpend, swapSpend.maximum {
            guard let left = after[0].isNull ? 0 : after[0]["lamports"].integer else { throw SolanaSendError.malformed }
            if left < retainedRent {
                let missing = retainedRent - left
                throw SolanaSwapFundingShortfall(reason: .minimumBalance, suggestedInput: swapSpend.input > missing ? swapSpend.input - missing : 0)
            }
        }
        // Also cover stake changes performed through another program (CPI).
        // Checking top-level program identifiers alone cannot establish consent.
        try Self.walletConnectValidateStakeSnapshots(before: accounts, after: after)
        let preTokens = try accounts.map(Self.walletConnectTokenState)
        let postTokens = try after.map(Self.walletConnectTokenState)
        let delegations = try WalletConnectSolanaReview.reviewDelegations(transaction: tx, keys: keys,
            addresses: addresses, before: preTokens, after: postTokens)
        let fee: UInt64
        if let quotedFee { fee = quotedFee } else { fee = try await walletConnectFee(tx, slot: simulationSlot) }
        var totals: [String: (UInt64, UInt64)] = [:]
        var newTokenAccountRent: UInt64 = 0
        var rentForSize: [Int: UInt64] = [:]
        func add(_ value: UInt64, to existing: UInt64) throws -> UInt64 {
            let sum = value.addingReportingOverflow(existing); guard !sum.overflow else { throw SolanaSendError.malformed }; return sum.partialValue
        }
        for i in addresses.indices {
            if addresses[i] == owner {
                // A sponsored transaction may involve a signer whose native
                // account does not exist yet. Null is an observed zero here,
                // unlike a missing/malformed balance in a returned account.
                let start = accounts[i].isNull ? 0 : accounts[i]["lamports"].integer
                guard let start else { throw SolanaSendError.malformed }
                let end = after[i].isNull ? 0 : after[i]["lamports"].integer
                guard let end else { throw SolanaSendError.malformed }; totals["native"] = (start, end)
            }
            // Bridge escrow rent is verified separately below. This amount
            // covers only newly created token accounts owned by the signer.
            if measureAccountRent, accounts[i].isNull, postTokens[i]?.owner == owner,
               let size = Self.walletConnectAccountBytes(after[i])?.count {
                let rent = try await minimumRent(size, slot: simulationSlot, rentForSize: &rentForSize)
                guard let lamports = after[i]["lamports"].integer else { throw SolanaSendError.malformed }
                newTokenAccountRent = try add(min(rent, lamports), to: newTokenAccountRent)
            }
            if let pre = preTokens[i], pre.owner == owner {
                var t = totals[pre.mint, default: (0,0)]; t.0 = try add(pre.amount, to: t.0); totals[pre.mint] = t
            }
            if let post = postTokens[i], post.owner == owner {
                var t = totals[post.mint, default: (0,0)]; t.1 = try add(post.amount, to: t.1); totals[post.mint] = t
            }
        }
        var precisions: [String: Int] = ["native": 9]
        let changedMints = totals.keys.filter { totals[$0]!.0 != totals[$0]!.1 }
        for mint in Set(changedMints + delegations.map(\.mint)).sorted() where mint != "native" {
            let response = try await rpc("getAccountInfo", [.string(mint), .object(["encoding": .string("base64"), "commitment": .string("confirmed"), "minContextSlot": .number(String(simulationSlot))])])
            let account = try value(response, slot: simulationSlot)
            if let decimals = Self.walletConnectMintDecimals(account) { precisions[mint] = decimals }
        }
        var bridgeAccountRent: UInt64 = 0
        if let bridge = swapSpend?.bridge, measureAccountRent,
           network == .mainnet, tx.feePayer == owner,
           let pair = try Self.bridgeAccounts(bridge, owner: owner, addresses: addresses, before: accounts,
                                             after: after, inner: simulated["innerInstructions"] ?? .null),
           try await minimumRent(bridge.account.size, slot: simulationSlot, rentForSize: &rentForSize) == pair.state,
           try await minimumRent(165, slot: simulationSlot, rentForSize: &rentForSize) == pair.escrow {
            bridgeAccountRent = try add(pair.state, to: pair.escrow)
        }
        var changes = [WalletConnectSolanaReview.Change]()
        for mint in totals.keys.sorted() {
            let value = totals[mint]!
            guard value.0 != value.1 else { continue }
            changes.append(.init(reference: mint, before: value.0, after: value.1, decimals: precisions[mint]))
        }
        return .init(fee: fee, programs: Array(Set(tx.instructions.map { keys[$0.program] })).sorted(), changes: changes,
                     slot: simulationSlot, delegations: delegations.map { $0.withDecimals(precisions[$0.mint]) },
                     inspectedAccounts: allWritable.count, totalWritableAccounts: allWritable.count,
                     newTokenAccountRent: newTokenAccountRent, bridgeAccountRent: bridgeAccountRent)
    }

    // Mayan creates an order or ledger and its associated token account. Neither belongs
    // to the signer. Only accept a single linked pair funded by this signer in the
    // simulation. Temporary accounts closed within the transaction don't count.
    private static func bridgeAccounts(_ bridge: SolanaSwapSpend.Bridge, owner: String, addresses: [String], before: [SolanaJSON],
                                       after: [SolanaJSON], inner: SolanaJSON) throws -> (state: UInt64, escrow: UInt64)? {
        let account = bridge.account
        let token = SolanaIdentity.tokenProgram
        var state: (address: String, rent: UInt64)?
        var tokens: [String: UInt64] = [:]
        for group in inner.array ?? [] {
            var parent: String?
            for instruction in group["instructions"].array ?? [] {
                let program = instruction["programId"].string
                let depth = instruction["stackHeight"].integer
                if depth == 2 { parent = program }
                let parsed = instruction["parsed"], info = parsed["info"]
                guard depth == 3, program == SolanaSendCrypto.system, parsed["type"].string == "createAccount",
                      info["source"].string == owner, let address = info["newAccount"].string,
                      let i = addresses.firstIndex(of: address), before[i].isNull,
                      let rent = info["lamports"].integer, rent == after[i]["lamports"].integer,
                      let programOwner = info["owner"].string, programOwner == after[i]["owner"].string,
                      let bytes = walletConnectAccountBytes(after[i]), info["space"].integer == UInt64(bytes.count)
                else { continue }
                if parent == account.program, programOwner == account.program, bytes.count == account.size {
                    guard state == nil else { return nil }
                    state = (address, rent)
                } else if parent == SolanaSendCrypto.associated, programOwner == token, bytes.count == 165 {
                    tokens[address] = rent
                }
            }
        }
        guard let state else { return nil }
        var escrow: UInt64?
        for (address, rent) in tokens {
            guard let i = addresses.firstIndex(of: address),
                  let escrowState = try walletConnectTokenState(after[i]), escrowState.owner == state.address,
                  try SolanaSendCrypto.associatedAddress(owner: state.address, mint: escrowState.mint, program: token) == address
            else { continue }
            guard escrow == nil else { return nil }
            escrow = rent
        }
        guard let escrow else { return nil }
        return (state.rent, escrow)
    }
    static func walletConnectAccountBytes(_ json: SolanaJSON) -> Data? {
        guard let parts = json["data"].array, parts.count == 2, parts[1].string == "base64", let value = parts[0].string else { return nil }
        return Data(base64Encoded: value)
    }
    public func walletConnectSubmit(_ bytes: Data, request: WalletConnectSolanaRequest) async throws -> String {
        guard network == request.network, request.broadcasts, request.transactions.count == 1 else { throw SolanaSendError.wrongNetwork }
        let transaction = request.transactions[0]
        try transaction.verifySigned(bytes, requireAll: true)
        let bytes = Data(bytes)
        let expected = SolanaSendCrypto.encode(bytes.subdata(in: transaction.signatureOffset..<transaction.signatureOffset+64))
        let result = try await rpc("sendTransaction", [.string(bytes.base64EncodedString()), .object([
            "encoding": .string("base64"), "skipPreflight": .bool(false), "preflightCommitment": .string("confirmed"),
            "maxRetries": .number("3"), "minContextSlot": .number(String(request.minContextSlot))])])
        guard result.string == expected else { throw SolanaSendError.malformed }; return expected
    }
    public func walletConnectBlockhashValid(_ blockhash: String) async throws -> Bool {
        guard SolanaIdentity.isAddress(blockhash) else { throw SolanaSendError.malformed }
        let result = try await rpc("isBlockhashValid", [.string(blockhash), .object(["commitment": .string("confirmed")])])
        guard case .bool(let valid) = try value(result, slot: 0) else { throw SolanaSendError.malformed }; return valid
    }
    public func walletConnectTransactionValid(_ transaction: WalletConnectSolanaTransaction, minimumSlot: UInt64 = 0, finalized: Bool = false) async throws -> Bool {
        let config: SolanaJSON = .object(["commitment": .string(finalized ? "finalized" : "confirmed"),
            "minContextSlot": .number(String(minimumSlot)), "encoding": .string("base64")])
        guard let nonce = try transaction.durableNonce() else {
            let result = try await rpc("isBlockhashValid", [.string(transaction.blockhash), config])
            guard case .bool(let valid) = try value(result, slot: minimumSlot) else { throw SolanaSendError.malformed }
            return valid
        }
        let result = try await rpc("getAccountInfo", [.string(nonce.address), config])
        // Only an explicit null proves absence. A missing value is not
        // evidence that a pending durable-nonce transaction has expired.
        let account = try value(result, slot: minimumSlot)
        if account.isNull { return false }
        guard account["owner"].string == SolanaSendCrypto.system,
              account["executable"] == .bool(false), let bytes = Self.walletConnectAccountBytes(account),
              bytes.count == 80 else { throw SolanaSendError.malformed }
        // Current version, initialized state. Legacy nonce values are not
        // accepted by the runtime's durable-nonce validation.
        guard bytes.prefix(8) == Data([1, 0, 0, 0, 1, 0, 0, 0]) else { return false }
        return SolanaSendCrypto.encode(bytes.subdata(in: 8..<40)) == nonce.authority &&
            SolanaSendCrypto.encode(bytes.subdata(in: 40..<72)) == transaction.blockhash
    }
    public func walletConnectStatus(_ signature: String) async throws -> SolanaSendReceipt.Outcome {
        guard SolanaIdentity.isSignature(signature) else { throw SolanaSendError.malformed }
        let result = try await rpc("getSignatureStatuses", [.array([.string(signature)]), .object(["searchTransactionHistory": .bool(true)])])
        guard let values = result["value"].array, values.count == 1 else { throw SolanaSendError.malformed }
        let value = values[0]; if value.isNull { return .unknown }
        guard case .object(let object) = value, let error = object["err"] else { throw SolanaSendError.malformed }
        if !error.isNull { return .failed }
        return ["confirmed", "finalized"].contains(value["confirmationStatus"].string ?? "") ? .confirmed : .accepted
    }
}
