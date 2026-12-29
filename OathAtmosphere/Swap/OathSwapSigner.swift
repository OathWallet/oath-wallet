import CryptoKit
import Foundation
import OathAnkr
import OathBitcoin
import OathDatabase
import OathDiagnostics

/// In-process adapters for the wallet's existing transaction parsers, vault and durable send journals.
enum OathSwapSigner {
    enum Stage: String { case resetAllowance, approve, swap }
    enum Plan: Sendable {
        case deposit(OathThorchainDeposit)
        case evm(OathEVMQuote)
        case solana(WalletConnectSolanaRequest, WalletConnectSolanaReview)
        case bitcoin(BitcoinConnectPlan)
        case stellar(WalletConnectStellarReview)
        case sui(WalletConnectSuiReview)
        case tron(WalletConnectTronReview)

        var fee: (amount: String, decimals: Int) {
            switch self {
            case .deposit(let q): q.fee
            case .evm(let q): (String(q.plan.fee), 18)
            case .solana(_, let q): (String(q.fee), 9)
            case .bitcoin(let q): (String(q.fee), 8)
            case .stellar(let q): (String(q.details.fee), 7)
            case .sui(let q): (String(q.gasBudget), 9)
            case .tron(let q): (String(q.maximumFee), 6)
            }
        }
    }

    struct Prepared: Sendable {
        let id: String
        let stage: Stage
        let quote: OathLiFiQuote
        let plan: Plan
        let approvalAmount: String
        /// Maximum native fee for every outstanding source-chain step, in catalog native units.
        let fundingFee: String
        let created: Date
    }

    static func prepare(_ order: OathSwapCheckout, quote: OathLiFiQuote, vault: OathWalletVault,
                        measuringMaximum: Bool = false, funds: OathSwapBudget? = nil) async throws -> Prepared {
        if let proof = quote.thorchain, !proof.isEVM {
            try quote.validate(order.intent.withMinimum(quote.estimate.toAmountMin))
            let deposit = try await OathThorchainDeposit.prepare(order, proof: proof, vault: vault,
                measuringMaximum: measuringMaximum, funds: funds)
            return Prepared(id: order.requestID(.swap), stage: .swap, quote: quote, plan: .deposit(deposit),
                approvalAmount: order.atomic, fundingFee: deposit.fee.amount, created: .now)
        }
        let owner = order.sender.address
        let extra = try quote.extraSourceCosts(order.source)
        let approvalAmount = try EVMSendAmount.add(order.atomic, extra.asset)
        var stage = Stage.swap
        let plan: Plan
        var remainingFee = "0"
        var sourceFee: String?
        switch order.source.network.family {
        case "EVM":
            let intent = order.intent.withMinimum(quote.estimate.toAmountMin)
            let swap, approval, reset: WalletConnectEVMRequest?
            let spend: EVMSwapSpend
            if quote.transactionRequest != nil {
                let calls = try OathLiFiEVMTransaction(quote: quote, intent: intent)
                (swap, approval, reset) = (calls.swap, calls.allowance, calls.reset)
                spend = calls.spend
            } else {
                try quote.validateRouteApproval(intent)
                swap = nil
                spend = .approval
                (approval, reset) = try OathLiFiEVMTransaction.approvals(quote: quote, intent: intent)
            }
            var call = swap
            if let approval, let reset {
                guard let state = try await OathEVMSendService.shared.walletConnectApprovalToken(approval),
                      state.contract.caseInsensitiveCompare(order.source.token.address) == .orderedSame,
                      state.decimals == order.source.token.decimals else { throw OathSwapFailure.changed }
                try OathSwapBudget.checkApprovalBalance(state.balance, input: order.atomic, extra: extra.asset, measuringMaximum: measuringMaximum)
                if EVMSendAmount.less(state.allowance, approvalAmount) {
                    stage = state.allowance == "0" ? .approve : .resetAllowance
                    call = stage == .approve ? approval : reset
                }
            }
            // A route without calldata cannot advance if an approval is no longer needed.
            guard let call else { throw OathSwapFailure.changed }
            let reviewed = try await OathEVMSendService.shared.walletConnectQuote(call, requestID: order.requestID(stage), walletID: order.sender.walletID,
                accountID: order.sender.id, vault: vault, measureSwapFee: measuringMaximum && order.source.isNative, swapSpend: stage == .swap ? spend : .approval)
            plan = .evm(reviewed)
            // This call is already simulated with the wallet's gas margin, fee cap
            // and rollup data fee. Reserve that exact envelope. A provider's larger
            // gas hint is only needed for future calls that cannot be simulated yet;
            // charging it here can incorrectly make an affordable Max unfundable.
            if stage != .swap {
                let network = order.source.network
                let client = try await OathEVMSendService.shared.connection(reviewed.plan.network)
                let offset: UInt64 = stage == .resetAllowance ? 2 : 1
                let swapLimit = try quote.evmGasLimit(for: "SEND", network: network)
                async let swapFee = client.deferredSwapFee(swap, gasLimit: swapLimit, after: reviewed.plan, nonceOffset: offset)
                if stage == .resetAllowance, let approval {
                    let approvalFee = try await client.deferredSwapFee(approval, gasLimit: quote.evmGasLimit(for: "APPROVE", network: network),
                        after: reviewed.plan, nonceOffset: 1)
                    remainingFee = try await EVMSendAmount.add(String(swapFee), String(approvalFee))
                } else {
                    remainingFee = String(try await swapFee)
                }
            }
        case "SVM":
            let input = try OathSolanaSwap.request(quote, sender: owner)
            let client = try OathTokenRPCConfiguration.bundled().makeSolanaSendClient()
            let review = try await OathSolanaSwap.review(input, intent: order.intent, quote: quote, client: client)
            return try preparedSolana(order, quote: quote, input: input, review: review)
        case "UTXO":
            guard let tx = quote.transactionRequest else { throw OathSwapFailure.unsupported }
            let raw = tx.data.hasPrefix("0x") ? String(tx.data.dropFirst(2)) : tx.data
            let psbt = try TronIdentity.hex(raw).base64EncodedString()
            let db = try await vault.database()
            let client = BitcoinConnectClient()
            async let owned = db.walletConnectBitcoinAddresses(accountID: order.sender.id,
                including: order.quoteSender.components(separatedBy: ";"))
            async let change = db.bitcoinChangeAddress(accountID: order.sender.id)
            async let previous = client.parents(psbt: psbt, network: .mainnet)
            let (addresses, changeAddress, parents) = try await (owned, change, previous)
            let sources = try BitcoinConnectSigning.swapSourceAddresses(order.quoteSender, addresses: addresses)
            let inputs = try BitcoinConnectSigning.swapInputs(psbt: psbt, addresses: sources, previous: parents, network: .mainnet)
            struct Parameters: Encodable { let account, psbt: String; let signInputs: [BitcoinConnectRequest.Input]; let broadcast = true }
            let request = try BitcoinConnectRequest(method: "signPsbt", chain: BitcoinConnectNetwork.mainnet.chain, account: owner,
                params: JSONEncoder().encode(Parameters(account: owner, psbt: psbt, signInputs: inputs)))
            let review = try BitcoinConnectSigning.review(request: request, psbt: psbt, inputs: inputs,
                addresses: addresses + [changeAddress], previous: parents)
            let excluded = try await db.bitcoinSwapUnavailableInputs(review.outpoints)
            guard excluded.isEmpty, review.debit >= review.fee else { throw OathSwapFailure.changed }
            guard let input = UInt64(order.atomic), let additional = UInt64(extra.native) else { throw OathSwapFailure.changed }
            let fixedFees = (quote.estimate.feeCosts ?? []).filter { cost in
                cost.included && cost.token.chainId == order.source.network.id && order.source.network.isNative(cost.token.address) &&
                cost.token.decimals == 8 && cost.feeSplit?.lifiFee == cost.amount && cost.feeSplit?.integratorFee == "0" &&
                cost.feeSplit?.recipients?.count == 1 && cost.feeSplit?.recipients?.first?.type == "FIXED" &&
                cost.feeSplit?.recipients?.first?.fee == cost.amount
            }
            let topUp = try review.swapFeeTopUp(input: input, extra: additional, includedFee: fixedFees.only.flatMap { UInt64($0.amount) })
            sourceFee = try EVMSendAmount.add(String(review.fee), String(topUp))
            try await client.preflight(review)
            plan = .bitcoin(review)
        case "STL":
            guard let tx = quote.transactionRequest else { throw OathSwapFailure.unsupported }
            let request = try WalletConnectStellarRequest(method: "stellar_signAndSubmitXDR", chain: StellarSendNetwork.mainnet.walletConnectChain, account: owner,
                params: JSONEncoder().encode(["xdr": tx.data]))
            if let funds, measuringMaximum {
                try funds.checkGasBudget(order.atomic, fee: String(request.details().fee), extras: extra, measuringMaximum: true)
            }
            plan = .stellar(try await OathTokenRPCConfiguration.bundled().makeStellarSendClient().walletConnectReview(request))
        case "MVM":
            guard let tx = quote.transactionRequest else { throw OathSwapFailure.unsupported }
            let client = try OathTokenRPCConfiguration.bundled().makeSuiSendClient()
            // Executable Sui requests require the sender to own the gas. Object selection
            // can fail before returning transaction bytes when the account has no gas.
            if let funds, !(measuringMaximum && funds.usesNativeBalance) { try funds.checkPayment(order.atomic, fee: "1", extras: extra) }
            let request = try await client.swapRequest(data: tx.data, account: owner)
            if let funds, let bytes = request.transaction {
                let transaction = try WalletConnectSuiTransaction(bytes, network: request.network, account: owner, executing: true)
                try funds.checkGasBudget(order.atomic, fee: String(transaction.gasBudget), extras: extra, measuringMaximum: measuringMaximum)
            }
            let review = try await client.walletConnectReview(request)
            try validateSui(review, order: order, quote: quote)
            plan = .sui(review)
        case "TVM":
            guard let tx = quote.transactionRequest else { throw OathSwapFailure.unsupported }
            guard let router = order.source.network.diamondAddress else { throw OathSwapFailure.unsupported }
            let client = try OathTokenRPCConfiguration.bundled().makeTronSendClient()
            var request = try WalletConnectTronRequest.swap(rawHex: tx.data, owner: owner, router: router)
            var later: [WalletConnectTronRequest] = []
            guard request.action == .contract, request.reference == router else { throw OathSwapFailure.changed }
            let valueCap = try EVMSendAmount.add(order.source.isNative ? order.atomic : "0", extra.native)
            guard !EVMSendAmount.less(valueCap, String(request.nativeValue)), !order.source.isNative || !EVMSendAmount.less(String(request.nativeValue), order.atomic) else { throw OathSwapFailure.changed }
            if !order.source.isNative {
                let token = order.source.token.address
                guard quote.estimate.approvalAddress == router else { throw OathSwapFailure.changed }
                async let allowanceRead = client.permissionAllowance(owner: owner, contract: token, spender: router)
                let balance = try await client.balance(owner: owner, reference: token)
                try OathSwapBudget.checkApprovalBalance(balance, input: order.atomic, extra: extra.asset, measuringMaximum: measuringMaximum)
                let allowance = try await allowanceRead
                if EVMSendAmount.less(allowance, approvalAmount) {
                    stage = allowance == "0" ? .approve : .resetAllowance
                    if stage == .resetAllowance {
                        later.append(try request.swapApproval(token: token, spender: router, amount: approvalAmount))
                    }
                    later.append(request)
                    request = try request.swapApproval(token: token, spender: router, amount: stage == .approve ? approvalAmount : "0")
                }
            }
            let review: WalletConnectTronReview
            do {
                review = try await client.walletConnectReview(request, reservingFeesFor: later,
                                                             measuringSwapMaximum: measuringMaximum && order.source.isNative)
            } catch let measured as TronSwapFeeShortfall {
                // The client reports expected control flow without any provider data.
                OathDiagnostics.record(measured, component: "swap", operation: "measure_tron_maximum", context: ["chain":"tron", "stage":"quote"])
                let available = String(measured.maximumValue)
                guard EVMSendAmount.less(extra.native, available) else { throw SendFeeFundingError.insufficientNativeBalance }
                throw OathSwapFundingError.measuredCapacity(try EVMSendAmount.subtract(available, extra.native))
            }
            if stage != .swap, review.decimals != order.source.token.decimals { throw OathSwapFailure.changed }
            plan = .tron(review)
            sourceFee = String(review.swapFeeBudget ?? review.maximumFee)
        default: throw OathSwapFailure.unsupported
        }
        let total = try EVMSendAmount.add(sourceFee ?? plan.fee.amount, remainingFee)
        let budget = try OathSwapBudget.scale(total, from: plan.fee.decimals, to: order.source.network.nativeToken.decimals, roundUp: true)
        return Prepared(id: order.requestID(stage), stage: stage, quote: quote, plan: plan, approvalAmount: approvalAmount, fundingFee: budget, created: .now)
    }

    /// Both Max and manual entry bind the exact simulated bytes and observed costs to review.
    /// Submission still simulates again and compares the result before signing.
    static func preparedSolana(_ order: OathSwapCheckout, quote: OathLiFiQuote, input: WalletConnectSolanaRequest,
                               review: WalletConnectSolanaReview) throws -> Prepared {
        let extra = try quote.extraSourceCosts(order.source)
        // Fees and rent may be sponsored. Count only costs borne by this wallet.
        let fee = input.transactions.first?.feePayer == order.sender.address ? String(review.fee) : "0"
        let debit = String(review.changes.first(where: { $0.reference == "native" && !$0.increase })?.amount ?? 0)
        let nonFee = try EVMSendAmount.add(order.source.isNative ? order.atomic : "0", extra.native)
        let observed = EVMSendAmount.less(nonFee, debit) ? try EVMSendAmount.subtract(debit, nonFee) : "0"
        let budget = try OathSwapBudget.scale(EVMSendAmount.less(fee, observed) ? observed : fee,
                                             from: 9, to: order.source.network.nativeToken.decimals, roundUp: true)
        return Prepared(id: order.requestID(.swap), stage: .swap, quote: quote, plan: .solana(input, review),
                        approvalAmount: try EVMSendAmount.add(order.atomic, extra.asset), fundingFee: budget, created: .now)
    }

    private static func validateSui(_ review: WalletConnectSuiReview, order: OathSwapCheckout, quote: OathLiFiQuote) throws {
        let owner = try SuiIdentity.address(order.sender.address)
        let source = try SuiIdentity.coinType(order.source.walletReference)
        guard review.gasOwner == owner, let effects = review.coinChanges else { throw OathSwapFailure.changed }
        let debits = effects.filter { $0.owner == owner && $0.atomicAmount.hasPrefix("-") }
        let gas = String(review.estimatedFee)
        let extra = try quote.extraSourceCosts(order.source)
        let maximumTokenDebit = try EVMSendAmount.add(order.atomic, extra.asset)
        for debit in debits {
            let spent = String(debit.atomicAmount.dropFirst())
            if debit.coinType == SuiIdentity.coin {
                let cap = try EVMSendAmount.add(order.source.isNative ? order.atomic : "0", EVMSendAmount.add(gas, extra.native))
                guard !EVMSendAmount.less(cap, spent) else { throw OathSwapFailure.changed }
            } else if debit.coinType != source || EVMSendAmount.less(spent, order.atomic) || EVMSendAmount.less(maximumTokenDebit, spent) { throw OathSwapFailure.changed }
        }
        if !order.source.isNative {
            guard debits.contains(where: { $0.coinType == source }) else { throw OathSwapFailure.changed }
        }
        if !order.isBridge {
            let destination = try SuiIdentity.coinType(order.destination.walletReference)
            let recipient = try SuiIdentity.address(order.recipient.address)
            let delivered = effects.first { $0.owner == recipient && $0.coinType == destination }?.atomicAmount ?? "0"
            let fee = destination == SuiIdentity.coin && recipient == owner ? gas : "0"
            if delivered.hasPrefix("-") {
                let needed = try EVMSendAmount.add(quote.estimate.toAmountMin, String(delivered.dropFirst()))
                guard !EVMSendAmount.less(fee, needed) else { throw OathSwapFailure.changed }
            } else {
                let gross = try EVMSendAmount.add(delivered, fee)
                guard !EVMSendAmount.less(gross, quote.estimate.toAmountMin) else { throw OathSwapFailure.changed }
            }
        }
    }

    static func submit(_ prepared: Prepared, order: OathSwapCheckout, vault: OathWalletVault, digits: [UInt8]?, reason: String,
                       didJournal: @escaping @MainActor @Sendable () async -> Void,
                       authorize: @escaping @Sendable () async throws -> Void) async throws -> String {
        let db = try await vault.database()
        let walletID = order.sender.walletID, accountID = order.sender.id, id = prepared.id
        guard OathSwapBroadcastGate.shared.claim(id) else { throw EVMSendError.busy }
        defer { OathSwapBroadcastGate.shared.release(id) }
        try await authorize()
        if let existing = try await db.nativeSwapOrders(walletID: walletID, id: id).first {
            await didJournal()
            return existing.hash
        }
        if let thorchain = prepared.quote.thorchain {
            let floor = order.intent.minimum == "0" ? prepared.quote.estimate.toAmountMin : order.intent.minimum
            try prepared.quote.validate(order.intent.withMinimum(floor))
            try await thorchain.revalidate(order.intent)
            try await authorize()
        }
        // Each signing branch joins this fresh read before signing the reviewed transaction.
        async let funding: Void = OathSwapFunding.check(prepared, order: order, vault: vault)
        if prepared.stage != .swap {
            let latest = try await prepare(order, quote: prepared.quote, vault: vault)
            guard latest.stage == prepared.stage, !EVMSendAmount.less(prepared.fundingFee, latest.fundingFee) else {
                throw OathSwapFailure.changed
            }
        }
        switch prepared.plan {
        case .deposit(let deposit):
            try await funding
            guard prepared.quote.thorchain?.isEVM == false, prepared.stage == .swap else { throw OathSwapFailure.changed }
            return try await deposit.submit(vault: vault, digits: digits, reason: reason,
                swap: .init(id: id, authorize: authorize, didJournal: didJournal))
        case .evm(let quote):
            try await funding
            try await authorize()
            return try await OathDAppEVMCoordinator.submit(quote, vault: vault, digits: digits, reason: reason,
                requestID: id, didJournal: didJournal, authorization: authorize).requiringExecution(OathSwapFailure.failed).txid
        case .solana(let request, let review):
            let client = try OathTokenRPCConfiguration.bundled().makeSolanaSendClient()
            let latest = try await OathSolanaSwap.review(request, intent: order.intent, quote: prepared.quote, client: client)
            guard latest.fee == review.fee, latest.newTokenAccountRent == review.newTokenAccountRent,
                  latest.bridgeAccountRent == review.bridgeAccountRent, latest.changes == review.changes,
                  latest.programs == review.programs else { throw OathSwapFailure.changed }
            try await funding
            try await authorize()
            let signed = try await vault.signWalletConnectSolana(walletID: walletID, accountID: accountID, request: request, digits: digits, reason: reason)
            try await authorize()
            guard let bytes = signed.transactions.only else { throw OathSwapFailure.changed }
            let stored = try await db.journalWalletConnectSolana(id: id, walletID: walletID, accountID: accountID, request: request, signed: bytes)
            await didJournal()
            _ = await OathDiagnostics.attempt("swap_submit_solana") {
                _ = try await client.walletConnectSubmit(stored.signed, request: request)
                try await db.settleWalletConnectSolana(id, outcome: .accepted)
            }
            return stored.signature
        case .bitcoin(let review):
            let client = BitcoinConnectClient()
            try await client.preflight(review)
            try await funding
            try await authorize()
            let signed = try await vault.signWalletConnectBitcoin(walletID: walletID, accountID: accountID, request: review.request, plan: review, address: nil, digits: digits, reason: reason)
            try await authorize()
            guard case .transaction(let value) = signed else { throw OathSwapFailure.changed }
            let stored = try await db.journalWalletConnectBitcoin(id: id, walletID: walletID, accountID: accountID, plan: review, signed: value)
            await didJournal()
            _ = await OathDiagnostics.attempt("swap_submit_bitcoin") {
                try await db.settleWalletConnectBitcoin(id, status: client.broadcast(value, network: review.request.network))
            }
            return stored.hash
        case .stellar(let review):
            let client = try OathTokenRPCConfiguration.bundled().makeStellarSendClient()
            try await client.walletConnectPreflight(review)
            try await funding
            try await authorize()
            let signed = try await vault.signWalletConnectStellar(walletID: walletID, accountID: accountID, request: review.request, review: review, digits: digits, reason: reason)
            try await authorize()
            let stored = try await db.journalWalletConnectStellar(id: id, walletID: walletID, accountID: accountID, plan: review, signed: signed)
            await didJournal()
            _ = await OathDiagnostics.attempt("swap_submit_stellar") {
                try await db.settleWalletConnectStellar(id, outcome: client.walletConnectSubmit(signed, review: review))
            }
            return stored.hash
        case .tron(let review):
            let client = try OathTokenRPCConfiguration.bundled().makeTronSendClient()
            try await client.walletConnectPreflight(review)
            try await funding
            try await authorize()
            let result = try await vault.signWalletConnectTron(walletID: walletID, accountID: accountID, request: review.request, review: review, digits: digits, reason: reason)
            let signed = try TronSignedSwap(result, request: review.request)
            try await authorize()
            try await db.journalTronSwap(id: id, signed: signed)
            await didJournal()
            _ = await OathDiagnostics.attempt("swap_submit_tron") {
                try await db.settleTronSwap(id: id, outcome: client.reconcileSwap(signed))
            }
            return signed.hash
        case .sui(let review):
            let client = try OathTokenRPCConfiguration.bundled().makeSuiSendClient()
            try await client.walletConnectPreflight(review)
            try await funding
            try await authorize()
            let signed = try await vault.signWalletConnectSui(walletID: walletID, accountID: accountID, request: review.request, review: review, digits: digits, reason: reason)
            try await authorize()
            guard let transaction = signed.transaction else { throw OathSwapFailure.changed }
            let stored = try await db.journalWalletConnectSui(id: id, walletID: walletID, accountID: accountID, plan: review, signed: transaction)
            await didJournal()
            _ = await OathDiagnostics.attempt("swap_submit_sui") {
                try await db.settleWalletConnectSui(id, outcome: client.submit(transaction, sender: review.request.account).outcome)
            }
            return stored.hash
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}

extension OathSwapCheckout {
    var intent: OathLiFiIntent { .init(source: source, destination: destination, sender: quoteSender, recipient: recipient.address, amount: atomic, minimum: minimum) }

    func requestID(_ stage: OathSwapSigner.Stage) -> String {
        let seed = id.uuidString + ":" + stage.rawValue
        return "swap:" + SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The swap and the chain's native send must own the same durable request.
struct OathDepositSubmission: Sendable {
    let id: String
    let authorize: @Sendable () async throws -> Void
    let didJournal: @MainActor @Sendable () async -> Void
}

enum OathThorchainDeposit: Sendable {
    case utxo(OathBitcoinQuote)
    case solana(OathSolanaQuote)
    case tron(OathTronQuote)
    case thor(OathThorchainQuote)
    case xrpl(OathXrplQuote)

    var fee: (amount: String, decimals: Int) {
        switch self {
        case .utxo(let q): (String(q.plan.fee), 8)
        case .solana(let q): (String(q.plan.fee), 9)
        case .tron(let q): (String(q.plan.fee), 6)
        case .thor(let q): (String(q.plan.fee), 8)
        case .xrpl(let q): (String(q.plan.fee), 6)
        }
    }

    static func prepare(_ order: OathSwapCheckout, proof: OathThorchainSwap, vault: OathWalletVault,
                        measuringMaximum: Bool, funds: OathSwapBudget?) async throws -> Self {
        let wallet = order.sender.walletID, account = order.sender.id
        let ref = order.source.walletReference, amount = order.atomic
        let asset = order.sourceNetwork + ":" + ref, decimals = order.source.token.decimals
        let maximum = measuringMaximum && order.source.isNative && funds?.asset == amount
        func exact(_ value: String) throws {
            guard value != amount else { return }
            // A send planner can deduct fees. Only a fresh quote may change the swap input.
            if measuringMaximum, value != "0", EVMSendAmount.less(value, amount) {
                throw OathSwapFundingError.measuredCapacity(value)
            }
            throw OathSwapFundingError.amountNeedsFeeReserve
        }
        switch order.source.network.chain {
        case .bitcoin, .litecoin, .dogecoin, .bitcoincash:
            guard let network = UTXONetwork(rawValue: order.sourceNetwork), let value = Int64(amount),
                  let rate = proof.satsPerByte else { throw OathSwapFailure.changed }
            let recipient = network == .bitcoincash ? "bitcoincash:" + proof.vault : proof.vault
            // A THORNode gas recommendation can exceed the wallet fee policy,
            // especially on Dogecoin. Keep the wallet estimate in that case.
            let hint = rate * 1000
            let quote = try await OathBitcoinSendService.service(for: network).quote(walletID: wallet, accountID: account,
                recipient: recipient, amount: value, options: .init(message: Data(proof.memo.utf8)),
                vault: vault, swapRate: network.acceptsFeeRate(hint) ? hint : 0)
            try exact(String(quote.plan.recipientAmount))
            guard quote.plan.change == quote.plan.coins.first?.address, !quote.plan.options.replaceable,
                  quote.plan.options.message == Data(proof.memo.utf8) else { throw OathSwapFailure.changed }
            return .utxo(quote)
        case .solana:
            let q = try await OathSolanaSendService.shared.quote(walletID: wallet, accountID: account, assetID: asset,
                reference: ref, recipient: proof.vault, amount: amount, decimals: decimals, maximum: maximum, memo: proof.memo, vault: vault)
            try exact(String(q.plan.amount))
            return .solana(q)
        case .tron:
            let q = try await OathTronSendService.shared.quote(walletID: wallet, accountID: account, assetID: asset,
                reference: ref, recipient: proof.vault, amount: amount, decimals: decimals, maximum: maximum, vault: vault, swapMemo: proof.memo)
            try exact(q.plan.amount)
            return .tron(q)
        case .thorchain:
            let q = try await OathThorchainSendService.shared.quote(walletID: wallet, accountID: account, assetID: asset,
                reference: ref, recipient: proof.vault, amount: amount, decimals: decimals, maximum: maximum,
                memo: proof.memo, vault: vault, swapDeposit: true)
            try exact(q.plan.amount)
            return .thor(q)
        case .xrpl:
            let q = try await OathXrplSendService.shared.quote(walletID: wallet, accountID: account, assetID: asset,
                reference: ref, recipient: proof.vault, amount: amount, destinationTag: nil, maximum: maximum, vault: vault)
            try exact(q.plan.amount)
            return .xrpl(.init(walletID: wallet, accountID: account, assetID: asset, plan: try q.plan.withSwapMemo(proof.memo)))
        default: throw OathSwapFailure.unsupported
        }
    }

    func submit(vault: OathWalletVault, digits: [UInt8]?, reason: String, swap: OathDepositSubmission) async throws -> String {
        let result: OathBitcoinSubmission
        switch self {
        case .utxo(let q):
            result = try await OathBitcoinSendService.service(for: q.plan.chain).submit(q, vault: vault, digits: digits, reason: reason, swap: swap)
        case .solana(let q):
            result = try await OathSolanaSendService.shared.submit(q, vault: vault, digits: digits, reason: reason, swap: swap)
        case .tron(let q):
            result = try await OathTronSendService.shared.submit(q, vault: vault, digits: digits, reason: reason, swap: swap)
        case .thor(let q):
            result = try await OathThorchainSendService.shared.submit(q, vault: vault, digits: digits, reason: reason, swap: swap)
        case .xrpl(let q):
            result = try await OathXrplSendService.shared.submit(q, vault: vault, digits: digits, reason: reason, swap: swap)
        }
        return try result.requiringExecution(OathSwapFailure.failed).txid
    }
}
