import Foundation
import OathAnkr
import OathBitcoin
import OathDatabase
import OathDiagnostics

enum OathSwapFunding {
    static func solanaClient() throws -> SolanaSendClient {
        try OathTokenRPCConfiguration.bundled().makeSolanaSendClient()
    }

    struct Maximum: Sendable {
        let order: OathSwapCheckout
        let quote: OathLiFiQuote
        let received: ContinuousClock.Instant
        var route: OathLiFiRoutes.Route? = nil
        var preparation: OathSwapPreparation? = nil

        func remainingSourceFees() async throws -> String {
            guard let route, route.steps.count > 1 else { return "0" }
            return try await OathSwapRouteWorker.shared.remainingSourceFees(route, network: order.source.network, sender: order.quoteSender,
                                                                           solana: OathSwapFunding.solanaClient)
        }
    }

    static func prepare(_ order: OathSwapCheckout, quote: OathLiFiQuote, vault: OathWalletVault,
                                   catalog: OathLiFiCatalog, funds: OathSwapBudget, measuringMaximum: Bool = false,
                                   pinnedTool: String? = nil) async throws -> OathSwapSigner.Prepared {
        try await OathSwapRouteChoice.preflight(quote, intent: order.intent, catalog: catalog, pinnedTool: pinnedTool,
                                                measuringMaximum: measuringMaximum) { candidate in
            let prepared = try await OathSwapSigner.prepare(order, quote: candidate, vault: vault,
                                                           measuringMaximum: measuringMaximum, funds: funds)
            if !measuringMaximum { try check(prepared, order: order, funds: funds) }
            else if !funds.usesNativeBalance {
                // Less token input cannot pay for missing gas. Let preflight try
                // another unpinned quote with the same input and a lower native cost.
                _ = try funds.capacity(fee: prepared.fundingFee, nativeExtra: candidate.extraSourceCosts(order.source).native, assetExtra: "0")
            }
            return prepared
        }
    }

    @MainActor static func maximum(_ order: OathSwapCheckout, catalog: OathLiFiCatalog, vault: OathWalletVault,
                        session: OathWalletSession, upTo inputLimit: String? = nil,
                        balances: @Sendable () async throws -> OathSwapBudget) async throws -> Maximum {
        let source = order.source
        @Sendable func direct(_ candidate: OathSwapCheckout) async throws -> Maximum {
            let quote = try await catalog.quoteForPreparation(candidate.intent, firstAvailable: true)
            return .init(order: candidate, quote: quote, received: .now, route: quote.previewRoute())
        }
        @MainActor @Sendable func firstStep(_ amount: String, overlapDirect: Bool = false) async throws -> Maximum {
            let candidate = order.withAmount(amount)
            // Fee corrections often use the same one-step bridge. Fetch its executable while
            // discovering the best route for the new amount. A multi-step winner still takes priority.
            let overlap = candidate.isBridge && overlapDirect
            async let earlyQuote = overlap ? direct(candidate) : nil
            if candidate.isBridge {
                let networks = try await catalog.networks()
                let route = try await catalog.routeForMaximum(candidate.intent, networks: networks)
                if let route, route.steps.count > 1,
                   let body = route.steps.first?.providerStep {
                    let (leg, original) = try await OathSwapRouteExecution.checkout(body, networks: networks, order: candidate,
                                                                                 catalog: catalog, session: session)
                    guard leg.source.walletKey == source.walletKey, leg.sender == order.sender,
                          leg.quoteSender == order.quoteSender, leg.atomic == amount else { throw OathSwapFailure.changed }
                    let quote = try await catalog.routeStep(body, intent: leg.intent, tool: original.tool, originalAmount: amount, reviewing: true)
                    return .init(order: leg, quote: quote, received: .now, route: route)
                }
            }
            if let prefetched = try await earlyQuote, prefetched.received.duration(to: .now) < .seconds(12) {
                return prefetched
            }
            return try await direct(candidate)
        }
        // The displayed balance is only a ceiling. Refresh it alongside route discovery,
        // then bind every fee check to the verified spendable amount.
        let (balanceResult, quoteResult) = await OathSwapBackgroundRead.pair(balances, { try await firstStep(order.atomic) })
        try Task.checkCancellation()
        let funds = try balanceResult.get()
        let ceiling = OathSwapBudget.minimum(funds.asset, inputLimit ?? funds.asset)
        guard ceiling != "0" else { throw OathSwapFundingError.noSpendableAmount }
        var initial: Result<Maximum, any Error>? = quoteResult
        var lastRouteWasDirect: Bool
        switch quoteResult {
        case .success(let first): lastRouteWasDirect = first.route?.steps.count == 1
        case .failure(OathSwapFundingError.bitcoinFeeReserve): lastRouteWasDirect = true
        case .failure: lastRouteWasDirect = false
        }
        func step(_ amount: String) async throws -> Maximum {
            let next: Maximum
            if amount == order.atomic, let saved = initial {
                initial = nil
                next = try saved.get()
            } else {
                next = try await firstStep(amount, overlapDirect: lastRouteWasDirect)
            }
            lastRouteWasDirect = next.route?.steps.count == 1
            return next
        }
        var last: Maximum?
        let directDeposit: Bool
        if case .success(let first) = quoteResult { directDeposit = first.quote.thorchain != nil }
        else { directDeposit = false }
        if source.network.family == "SVM", source.isNative, !directDeposit {
            let client = try solanaClient()
            let candidate = try await OathSolanaSwap.maximum(order.withAmount(ceiling).intent, catalog: catalog, client: client) { intent in
                let next = try await step(intent.amount)
                last = next
                let pinned = (next.route?.steps.count ?? 0) > 1 ? next.quote.tool : nil
                return (next.order.intent, next.quote, try await next.remainingSourceFees(), pinned)
            }
            guard let last, last.order.atomic == String(candidate.amount) else { throw OathSwapFailure.changed }
            // Max may have rebuilt the transaction during wallet preflight.
            // Do not put the rejected bytes back into the editor's cache.
            let route = (last.route?.steps.count ?? 0) > 1 ? last.route : candidate.quote.previewRoute()
            let plan = try OathSwapSigner.preparedSolana(last.order, quote: candidate.quote,
                                                         input: candidate.request, review: candidate.review)
            try check(plan, order: last.order, funds: funds)
            return Maximum(order: last.order, quote: candidate.quote, received: candidate.received, route: route,
                           preparation: .init(checkout: last.order, plan: plan, received: candidate.received))
        }
        let amount = try await OathSwapMaximum.quoted(source: source, funds: funds, upTo: ceiling) { amount in
            let next = try await step(amount)
            last = next
            return next.quote
        } checkedFee: { amount, quote in
            guard let previous = last, previous.order.atomic == amount else { throw OathSwapFailure.changed }
            let leg = previous.order
            let pinned = (previous.route?.steps.count ?? 0) > 1 ? quote.tool : nil
            let prepared = try await prepare(leg, quote: quote, vault: vault, catalog: catalog, funds: funds, measuringMaximum: true, pinnedTool: pinned)
            let reviewedRoute = (previous.route?.steps.count ?? 0) > 1 ? previous.route : prepared.quote.previewRoute()
            last = Maximum(order: leg, quote: prepared.quote, received: previous.received, route: reviewedRoute,
                           preparation: .init(checkout: leg, plan: prepared, received: previous.received))
            return (try await EVMSendAmount.add(prepared.fundingFee, previous.remainingSourceFees()), prepared.quote)
        }
        guard let last, last.order.atomic == amount else { throw OathSwapFailure.changed }
        return last
    }

    static func check(_ review: OathSwapSigner.Prepared, order: OathSwapCheckout, vault: OathWalletVault) async throws {
        let funds = try await balances(order, vault: vault)
        try check(review, order: order, funds: funds)
    }

    static func check(_ review: OathSwapSigner.Prepared, order: OathSwapCheckout, funds: OathSwapBudget) throws {
        let extra = try review.quote.extraSourceCosts(order.source)
        try funds.checkPayment(order.atomic, fee: review.fundingFee, extras: extra)
    }

    static func balances(_ order: OathSwapCheckout, vault: OathWalletVault) async throws -> OathSwapBudget {
        let source = order.source, owner = order.sender.address, network = source.network
        let reference = source.walletReference, decimals = source.token.decimals
        let snapshot: SendSenderSnapshot
        switch network.family {
        case "EVM":
            guard let evm = EVMSendNetwork.allCases.first(where: { $0.chainID == network.id && !$0.isTestnet }) else { throw OathSwapFailure.unsupported }
            let client = try await OathEVMSendService.shared.connection(evm)
            let db = try await vault.database()
            let reservations = try await db.evmSendReservations(network: evm, sender: owner)
            let nativeValue = source.isNative && source.token.address.lowercased() == EVMPermissionRemoval.zero
            let result = try await client.swapBalances(sender: owner, reference: nativeValue ? "native" : source.token.address,
                decimals: nativeValue ? 18 : decimals, reservations: reservations)
            let native = try OathSwapBudget.scale(result.native, from: 18, to: network.nativeToken.decimals)
            let asset = nativeValue ? try OathSwapBudget.scale(result.asset, from: 18, to: decimals) : result.asset
            return .init(asset: asset, native: native, usesNativeBalance: source.isNative)
        case "THOR":
            let key = try await vault.thorchainPublicKey(walletID: order.sender.walletID, accountID: order.sender.id)
            snapshot = try await OathThorchainSendService.shared.connection().prepareSender(sender: owner,
                reference: reference, publicKey: key, decimals: decimals)
        case "XRPL":
            snapshot = try await OathXrplSendService.shared.connection().prepareSender(sender: owner,
                reference: reference, decimals: decimals)
        case "UTXO_LOCAL":
            guard source.isNative, let chain = UTXONetwork(rawValue: network.chain.id) else { throw OathSwapFailure.unsupported }
            snapshot = try await OathBitcoinSendService.service(for: chain).prepareSender(walletID: order.sender.walletID,
                accountID: order.sender.id, sender: owner, vault: vault)
        case "UTXO":
            guard source.isNative else { throw OathSwapFailure.unsupported }
            let db = try await vault.database()
            let addresses = try await BitcoinConnectSigning.swapSourceAddresses(order.quoteSender,
                addresses: db.walletConnectBitcoinAddresses(accountID: order.sender.id,
                    including: order.quoteSender.components(separatedBy: ";")))
            let coins = try await BitcoinConnectClient().coins(addresses: addresses, network: .mainnet)
            let excluded = try await db.bitcoinSwapUnavailableInputs(coins.map { $0.txid + ":" + String($0.vout) })
            var total = "0"
            for coin in coins where !excluded.contains(coin.txid + ":" + String(coin.vout)) {
                total = try EVMSendAmount.add(total, String(coin.value))
            }
            return .init(asset: total, native: total, usesNativeBalance: true)
        case "SVM":
            snapshot = try await solanaClient()
                .prepareSender(sender: owner, reference: reference, decimals: decimals, allowUnfundedTokenOwner: true)
        case "STL":
            let client = try OathTokenRPCConfiguration.bundled().makeStellarSendClient()
            async let selected = client.prepareSender(sender: owner, reference: reference, decimals: decimals)
            async let native: SendSenderSnapshot? = source.isNative ? nil : client.prepareSender(sender: owner, reference: "native", decimals: 7)
            let (asset, feeAsset) = try await (selected, native)
            return .init(asset: asset.spendable, native: (feeAsset ?? asset).spendable, usesNativeBalance: source.isNative)
        case "MVM":
            snapshot = try await OathTokenRPCConfiguration.bundled().makeSuiSendClient()
                .prepareSender(sender: owner, reference: reference, decimals: decimals)
        case "TVM":
            snapshot = try await OathTokenRPCConfiguration.bundled().makeTronSendClient()
                .prepareSender(sender: owner, reference: reference, decimals: decimals)
        default: throw OathSwapFailure.unsupported
        }
        return .init(asset: snapshot.spendable, native: snapshot.nativeBalance, usesNativeBalance: source.isNative)
    }
}

/// One preparation per draft. Once the sheet takes ownership, changing the editor
/// can cancel speculative work for another draft without cancelling this transfer.
@MainActor final class OathSwapWork {
    struct Key: Equatable {
        let funding: OathSwapFundingIdentity
        let attempt: Int
        let generation: UUID
        let maximum: UUID?
    }
    let key: Key
    let order: OathSwapCheckout
    let result: Task<OathReviewedSwap, Error>
    var claimed = false
    init(key: Key, order: OathSwapCheckout, prepare: @escaping @MainActor @Sendable () async throws -> OathReviewedSwap) {
        self.key = key
        self.order = order
        result = Task {
            OathSwapTiming.mark("Preparation started", order.id)
            defer { OathSwapTiming.mark("Preparation ended", order.id) }
            return try await OathDiagnostics.$operationID.withValue(order.id) {
                try await OathDiagnostics.withChain(order.sourceNetwork) { try await prepare() }
            }
        }
    }
}

@MainActor final class OathSwapPreparationCoordinator {
    private var current: OathSwapWork?
    private var maxRead: (id: UUID, task: Task<OathSwapFunding.Maximum, Error>, owner: OathSwapWork?)?

    func work(key: OathSwapWork.Key, order: OathSwapCheckout, refresh: Bool,
              prepare: @escaping @MainActor @Sendable () async throws -> OathReviewedSwap) -> OathSwapWork {
        if let current, current.key == key, !refresh || current.claimed { return current }
        if let current, !current.claimed { current.result.cancel() }
        let work = OathSwapWork(key: key, order: order, prepare: prepare)
        current = work
        if let id = key.maximum, maxRead?.id == id { maxRead?.owner = work }
        return work
    }

    func maximum(for id: UUID, read: @escaping @MainActor @Sendable () async throws -> OathSwapFunding.Maximum) -> Task<OathSwapFunding.Maximum, Error> {
        if let maxRead, maxRead.id == id { return maxRead.task }
        if maxRead?.owner?.claimed != true { maxRead?.task.cancel() }
        let task = Task { try await read() }
        maxRead = (id, task, nil)
        return task
    }

    func discardSpeculation(keeping review: OathSwapReview.ID?, maximum: UUID?) {
        if let current, current.key.funding.id != review, !current.claimed {
            current.result.cancel()
            self.current = nil
        }
        if let maxRead, maxRead.id != maximum, maxRead.owner?.claimed != true {
            maxRead.task.cancel()
            self.maxRead = nil
        }
    }
}

extension OathSwapFunding {
    @MainActor static func selection(order: OathSwapCheckout, route: OathLiFiRoutes.Route, received routeReceived: ContinuousClock.Instant,
        networks: [OathSwapNetwork], session: OathWalletSession, catalog: OathLiFiCatalog,
        cached: Maximum?, balance: @escaping @Sendable () async throws -> OathSwapBudget) async throws -> OathReviewedSwap {
        guard order.isCurrent(in: session) else { throw CancellationError() }
        if route.steps.count > 1 {
            let funds = try await balance()
            guard !EVMSendAmount.less(funds.asset, order.atomic) else { throw OathSwapFundingError.noSpendableAmount }
            return .route(try await OathSwapRouteExecution.prepare(route, order: order, networks: networks,
                session: session, catalog: catalog, funds: funds, first: cached?.preparation))
        }
        let reusable = cached.flatMap { candidate in
            candidate.order.matchesTerms(of: order) && candidate.received.duration(to: .now) < .seconds(15) &&
                !EVMSendAmount.less(candidate.quote.estimate.toAmount, route.comparablePayout) ? candidate : nil
        }
        let (budget, executable) = await OathSwapBackgroundRead.pair(balance, {
            if let reusable { return (reusable.quote, reusable.received) }
            // Reuse only a complete executable bound to this preview. A partial
            // discovery step still gets the normal provider preparation path.
            if routeReceived.duration(to: .now) < .seconds(30), let q = route.steps.first?.quotedTerms,
               q.transactionRequest != nil, (try? q.validate(order.intent.withMinimum(route.toAmountMin))) != nil {
                return (q, routeReceived)
            }
            return try await (catalog.quoteForPreparation(order.intent, firstAvailable: true), ContinuousClock.now)
        })
        try Task.checkCancellation()
        let funds = try budget.get()
        guard !EVMSendAmount.less(funds.asset, order.atomic) else { throw OathSwapFundingError.noSpendableAmount }
        let (q, received) = try executable.get()
        let draft: OathSwapPreparation
        if let saved = reusable?.preparation, saved.matches(order) {
            try check(saved.plan, order: saved.checkout, funds: funds)
            draft = saved
        } else {
            let plan = try await prepare(order, quote: q, vault: session.vault, catalog: catalog, funds: funds)
            draft = .init(checkout: order, plan: plan, received: received)
        }
        if draft.plan.stage == .swap { return .direct(draft) }
        return .route(try await OathSwapRouteExecution.prepare(route, order: draft.checkout,
            networks: networks, session: session, catalog: catalog, funds: funds, single: draft.plan))
    }
}

/// A spendable snapshot is scoped to the wallet, observation and retry. Signing always reads the journal and network again.
actor OathSwapBalanceReads {
    struct Key: Hashable, Sendable {
        let wallet, account, owner: String
        let asset: OathSwapAsset.WalletKey
        let scope: HomeAccountSelection?
        let pay, native: String?
        let payDate, nativeDate: Double?
        let attempt: Int
    }
    typealias Fetch = @Sendable (OathSwapCheckout, OathWalletVault) async throws -> OathSwapBudget
    private let fetch: Fetch

    init(fetch: @escaping Fetch = { try await OathSwapFunding.balances($0, vault: $1) }) {
        self.fetch = fetch
    }

    private let reads = OathSwapReadFlights<Key, OathSwapBudget>()
    private var last: (key: Key, value: OathSwapBudget, at: ContinuousClock.Instant)?

    func cached(_ key: Key) -> OathSwapBudget? {
        guard let last, last.key == key, last.at.duration(to: .now) < .seconds(10) else { return nil }
        return last.value
    }

    func budget(_ key: Key, order: OathSwapCheckout, vault: OathWalletVault) async throws -> OathSwapBudget {
        if let snapshot = cached(key) { return snapshot }
        let value = try await reads.read(key) { [fetch] in try await fetch(order, vault) }
        try Task.checkCancellation()
        last = (key, value, .now)
        return value
    }
}
