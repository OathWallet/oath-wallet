import Foundation
import OathAnkr
import OathDatabase
import OathDiagnostics
import UIKit

struct OathSwapRoutePreparation: Sendable {
    let terms: OathSwapRouteTerms
    let encodedTerms: Data
    let first: OathSwapSigner.Prepared
    let order: OathSwapCheckout
    let route: OathLiFiRoutes.Route
}

/// An authority for exactly one reviewed transaction. Only the route executor can issue it.
/// The vault independently authenticates the stored mandate before using its unlocked key.
struct OathSwapRouteTicket: Sendable {
    @TaskLocal static var current: Self?
    let record: NativeSwapRouteRecord
    let leg: Int
    let id, account: String
    let plan: OathSwapSigner.Plan
    fileprivate init(_ record: NativeSwapRouteRecord, leg: Int, order: OathSwapCheckout, action: OathSwapSigner.Prepared) {
        self.record = record; self.leg = leg; id = action.id; account = order.sender.id; plan = action.plan
    }
}

@MainActor enum OathSwapRouteExecution {

    static func checkout(_ data: Data, networks: [OathSwapNetwork], order: OathSwapCheckout, catalog: OathLiFiCatalog,
                         session: OathWalletSession, id: UUID = UUID()) async throws -> (OathSwapCheckout, OathLiFiQuote) {
        let (fromToken, toToken, quote) = try await OathSwapRouteWorker.shared.decodeQuote(data)
        try Task.checkCancellation()
        let action = quote.action
        guard let from = networks.first(where: { $0.id == action.fromChainId }),
              let to = networks.first(where: { $0.id == action.toChainId }) else { throw OathSwapRouteIssue.unsupportedNetwork }
        async let sourceToken = catalog.routeAsset(fromToken, on: from)
        async let destinationToken = catalog.routeAsset(toToken, on: to)
        let pairOfAssets = await (sourceToken, destinationToken)
        try Task.checkCancellation()
        guard let source = pairOfAssets.0, let destination = pairOfAssets.1,
              let sender = OathSwapCheckout.accounts(for: source, in: session).first(where: {
                  from.addressKey($0.address) == from.addressKey(action.fromAddress) ||
                  (from.family == "UTXO" && $0 == order.sender && action.fromAddress == order.quoteSender)
              }),
              let recipient = OathSwapCheckout.accounts(for: destination, in: session).first(where: { to.addressKey($0.address) == to.addressKey(action.toAddress) }),
              let result = OathSwapCheckout(review: .init(source: source, destination: destination, atomic: action.fromAmount),
                  minimum: quote.estimate.toAmountMin, sender: sender, recipient: recipient, session: session, id: id,
                  quoteSender: action.fromAddress),
              order.isCurrent(in: session) else { throw OathSwapRouteIssue.unsupportedRecipient }
        try quote.validateTerms(result.intent)
        return (result, quote)
    }

    private typealias LegResult = (Int, OathSwapRouteTerms.Leg, OathSwapCheckout, OathSwapSigner.Prepared?)

    private static func prepareLeg(_ step: OathLiFiRoutes.Step, index: Int, order: OathSwapCheckout, networks: [OathSwapNetwork],
                                   session: OathWalletSession, catalog: OathLiFiCatalog, funds: OathSwapBudget,
                                   single: OathSwapSigner.Prepared?, first: OathSwapPreparation? = nil,
                                   availableCredit: String? = nil) async throws -> LegResult {
        let leg: OathSwapCheckout
        var quote: OathLiFiQuote
        var templateAmount: String?
        var reused: OathSwapSigner.Prepared?
        if let single {
            leg = order; quote = single.quote
        } else {
            guard let body = step.providerStep, body.count <= 250_000 else { throw OathSwapFailure.unsupported }
            let (bound, original) = try await checkout(body, networks: networks, order: order, catalog: catalog, session: session)
            templateAmount = original.action.fromAmount
            var amount = OathSwapBudget.minimum(bound.atomic, availableCredit ?? bound.atomic)
            if index > 0, bound.source.isNative {
                let existing = try await OathSwapFunding.balances(bound, vault: session.vault)
                let reserve = try await original.deferredTransactionBudget(on: bound.source.network, solana: OathSwapFunding.solanaClient)
                let extra = try original.extraSourceCosts(bound.source)
                let total = try EVMSendAmount.add(existing.native, availableCredit ?? bound.atomic)
                let afterDelivery = OathSwapBudget(asset: total, native: total, usesNativeBalance: true)
                amount = try OathSwapBudget.minimum(amount, afterDelivery.capacity(fee: reserve, nativeExtra: extra.native, assetExtra: extra.asset))
                guard amount != "0" else { throw OathRouteFeeShortage(network: bound.source.network) }
            }
            let candidate = bound.withAmount(amount)
            if index == 0, let first, first.matches(candidate), first.plan.quote.tool == original.tool {
                // Max already built and checked this exact first leg. Preserve its request
                // identity; later legs and the full route bounds are still verified below.
                leg = first.checkout
                quote = first.plan.quote
                reused = first.plan
            } else {
                leg = candidate
                quote = try await catalog.routeStep(body, intent: leg.intent, tool: original.tool, originalAmount: original.action.fromAmount, reviewing: true)
            }
        }
        let ready: OathSwapSigner.Prepared?
        if let single, index == 0 { ready = single }
        else if let reused { ready = reused }
        else if index == 0 {
            let prepared = try await OathSwapFunding.prepare(leg, quote: quote, vault: session.vault, catalog: catalog, funds: funds, pinnedTool: quote.tool)
            ready = prepared
            quote = prepared.quote
        }
        else { ready = nil }
        let extra = try quote.extraSourceCosts(leg.source)
        // Include allowance/reset and fee movement in the limit the user actually sees.
        let cap: String
        if let ready {
            cap = try EVMSendAmount.multiply(ready.fundingFee, "2")
        } else {
            cap = try await quote.deferredTransactionBudget(on: leg.source.network, solana: OathSwapFunding.solanaClient)
            if !leg.source.isNative {
                let balances = try await OathSwapFunding.balances(leg, vault: session.vault)
                if EVMSendAmount.less(balances.native, try EVMSendAmount.add(cap, extra.native)) {
                    throw OathRouteFeeShortage(network: leg.source.network)
                }
            }
        }
        // A direct quote can use a different provider from the indicative route.
        // Only retain a template whose tool and requested input match the reviewed quote.
        let body = single == nil && quote.routingExclusions.isEmpty ? step.providerStep : nil
        let terms = OathSwapRouteTerms.Leg(id: leg.id, source: leg.source, destination: leg.destination,
            senderID: leg.sender.id, recipientID: leg.recipient.id, sender: leg.sender.address, recipient: leg.recipient.address,
            tool: quote.tool, amount: leg.atomic, expected: quote.estimate.toAmount, minimum: quote.estimate.toAmountMin,
            maxGas: cap, extraNative: extra.native, extraAsset: extra.asset, providerStep: body, templateAmount: templateAmount,
            estimatedSeconds: quote.estimate.executionDuration?.seconds,
            quoteSender: leg.quoteSender == leg.sender.address ? nil : leg.quoteSender,
            approvalSpender: leg.source.network.addressKey(quote.estimate.approvalAddress ?? ""))
        try await OathSwapRouteWorker.shared.validate(terms, quote: quote, spending: leg.atomic,
                                                     checkTransaction: ready == nil)
        try Task.checkCancellation()
        return (index, terms, leg, ready)
    }

    static func prepare(_ route: OathLiFiRoutes.Route, order: OathSwapCheckout, networks: [OathSwapNetwork],
                        session: OathWalletSession, catalog: OathLiFiCatalog, funds: OathSwapBudget,
                        single: OathSwapSigner.Prepared? = nil, first: OathSwapPreparation? = nil) async throws -> OathSwapRoutePreparation {
        guard route.canPrepare, order.isCurrent(in: session) else { throw OathSwapFailure.changed }
        if let single {
            return try await build(route, order: order, networks: networks, session: session, catalog: catalog, funds: funds, single: single)
        }
        let request = OathSwapReview(source: order.source, destination: order.destination, atomic: order.atomic,
                                     accounts: .init(sender: order.quoteSender, recipient: order.recipient.address))
        let alternatives = await catalog.alternatives(for: request, after: route)
        return try await OathSwapRouteChoice.prepare([route] + alternatives) { candidate in
            let prepared = try await build(candidate, order: order, networks: networks, session: session, catalog: catalog, funds: funds, single: nil, first: first)
            guard let payout = prepared.terms.legs.last?.expected else { throw OathSwapFailure.changed }
            return (prepared, payout)
        }
    }

    private static func build(_ route: OathLiFiRoutes.Route, order: OathSwapCheckout, networks: [OathSwapNetwork],
                              session: OathWalletSession, catalog: OathLiFiCatalog, funds: OathSwapBudget,
                              single: OathSwapSigner.Prepared?, first: OathSwapPreparation? = nil) async throws -> OathSwapRoutePreparation {
        var results = try await withThrowingTaskGroup(of: LegResult.self) { group in
            for (index, step) in route.steps.enumerated() {
                group.addTask {
                    try await prepareLeg(step, index: index, order: order, networks: networks, session: session,
                                         catalog: catalog, funds: funds, single: single, first: first)
                }
            }
            var result: [LegResult] = []
            for try await entry in group { result.append(entry) }
            return result.sorted { $0.0 < $1.0 }
        }
        // Price the same net input execution can spend. A token fee charged on
        // top must also come from the preceding leg, even if its payout held.
        for i in results.indices.dropFirst() {
            let credit = results[i - 1].1.expected
            let input = try results[i].1.input(afterCredit: credit)
            guard input != results[i].1.amount else { continue }
            results[i] = try await prepareLeg(route.steps[i], index: i, order: order, networks: networks, session: session,
                                              catalog: catalog, funds: funds, single: nil, availableCredit: input)
            guard try results[i].1.input(afterCredit: credit) == results[i].1.amount else { throw OathSwapFailure.changed }
        }
        guard let first = results.first, let last = results.last, let signedPlan = first.3,
              first.2.source.walletKey == order.source.walletKey, first.2.atomic == order.atomic, first.2.sender == order.sender,
              first.2.quoteSender == order.quoteSender,
              last.2.destination.walletKey == order.destination.walletKey, last.2.recipient == order.recipient else { throw OathSwapFailure.changed }
        var sourceFees = signedPlan.fundingFee
        for (_, leg, payer, _) in results.dropFirst() where payer.sender == first.2.sender && leg.source.network.id == first.2.source.network.id {
            sourceFees = try EVMSendAmount.add(sourceFees, EVMSendAmount.add(leg.maxGas, leg.extraNative))
        }
        try funds.checkPayment(first.2.atomic, fee: sourceFees, extras: signedPlan.quote.extraSourceCosts(first.2.source))
        let date = Date()
        let terms = OathSwapRouteTerms(id: order.id, walletID: order.sender.walletID, created: date, expiry: date.addingTimeInterval(3600), legs: results.map { $0.1 })
        try terms.check(now: date)
        let encoded = try await OathSwapRouteWorker.shared.encode(terms)
        return .init(terms: terms, encodedTerms: encoded, first: signedPlan, order: first.2, route: route)
    }

    static func saveAuthorized(_ draft: OathSwapRoutePreparation, seal: Data, session: OathWalletSession,
                               receipt: NativeSwapReceiptDetails, checkAuthorization: @MainActor () async throws -> Void) async throws {
        let db = try await session.vault.database()
        // Install before the database write can wake the route observer.
        await OathSwapRouteWorker.shared.rememberFirstQuote(draft.first.quote, routeID: draft.terms.id,
                                                           terms: draft.encodedTerms, created: draft.first.created)
        try await checkAuthorization()
        try await db.saveNativeSwapRoute(id: draft.terms.id, walletID: draft.terms.walletID,
                                         terms: draft.encodedTerms, seal: seal, receiptDetails: receipt)
        OathSwapTiming.mark("Route authorization saved", draft.terms.id)
    }

    /// The wallet owns execution. Dismissing Review or opening History does not cancel a confirmed route.
    static func observe(walletID: String, session: OathWalletSession, catalog: OathLiFiCatalog) async {
        var workers: [String: Task<Void, Never>] = [:]
        defer { workers.values.forEach { $0.cancel() } }
        while !Task.isCancelled, session.isUnlocked, session.displayedProfile?.id.uuidString == walletID {
            do {
                let db = try await session.vault.database()
                for try await ids in db.observeActiveSwapRoutes(walletID: walletID) {
                    try Task.checkCancellation()
                    for id in workers.keys where !ids.contains(id) { workers.removeValue(forKey: id)?.cancel() }
                    for id in ids where workers[id] == nil {
                        workers[id] = Task { await run(id, walletID: walletID, session: session, db: db, catalog: catalog) }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                OathDiagnostics.record(error, component: "swap", operation: "observe_route_execution")
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return } // Wallet or foreground changed.
        }
    }

    private static func run(_ id: String, walletID: String, session: OathWalletSession, db: OathDatabase, catalog: OathLiFiCatalog) async {
        var delay = 2
        while !Task.isCancelled, session.isUnlocked, session.displayedProfile?.id.uuidString == walletID {
            do {
                guard let record = try await db.nativeSwapRoute(id: id, walletID: walletID), record.state == "active" else { return }
                let terms = try await session.vault.verifiedSwapRoute(record)
                let rows = try await db.nativeRouteOrders(walletID: walletID, routeID: id)
                delay = try await OathDiagnostics.$operationID.withValue(terms.id) {
                    try await advance(record, terms: terms, rows: rows, session: session, db: db, catalog: catalog)
                }
            } catch {
                guard !Task.isCancelled, session.isUnlocked else { return }
                if error is CancellationError { delay = 2 }
                else {
                    OathDiagnostics.record(error, component: "swap", operation: "advance_route")
                    let reason: String?
                    switch error {
                    case OathSwapFailure.expired: reason = "expired"
                    case OathSwapFailure.changed: reason = "terms"
                    case OathSwapFailure.unsupported, OathSwapRouteIssue.unsupportedNetwork,
                         OathSwapRouteIssue.unsupportedProviderNetwork, OathSwapRouteIssue.unsupportedBridge: reason = "unsupported"
                    case OathSwapRouteIssue.unsupportedRecipient: reason = "account"
                    default: reason = nil
                    }
                    if let reason {
                        if await OathDiagnostics.attempt("pause_swap_route", body: {
                            try await db.setNativeSwapRouteState(id: id, walletID: walletID, state: "paused", reason: reason)
                        }) != nil { return }
                    } else {
                        let waiting: String
                        switch error {
                        case SendFeeFundingError.insufficientNativeBalance, is EVMSwapFeeShortfall, OathSwapFundingError.amountNeedsFeeReserve, OathSwapFundingError.bitcoinFeeReserve, SuiSendError.insufficientGas: waiting = "gas"
                        case OathSwapFundingError.noSpendableAmount: waiting = "funds"
                        case OathSwapRouteLimit.fee: waiting = "fee_limit"
                        case OathSwapRouteIssue.priceChanged, OathSwapRouteIssue.priceImpactTooHigh: waiting = "price"
                        case OathSwapFailure.noRoute, OathSwapRouteIssue.noRoute, OathSwapRouteIssue.liquidity: waiting = "route"
                        default: waiting = "provider"
                        }
                        _ = await OathDiagnostics.attempt("update_swap_route_wait") {
                            try await db.setNativeSwapRouteWaiting(id: id, walletID: walletID, reason: waiting)
                        }
                    }
                    delay = min(30, max(2, delay * 2))
                }
            }
            // A verified approval or intermediate payout can advance immediately.
            // Re-read the journal and verify the sealed terms before the next signature.
            if delay == 0 { continue }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return } // Scheduled worker teardown.
        }
    }

    private static func advance(_ record: NativeSwapRouteRecord, terms: OathSwapRouteTerms, rows: [NativeSwapOrder],
                                session: OathWalletSession, db: OathDatabase, catalog: OathLiFiCatalog) async throws -> Int {
        let actions = rows.map { row in
            OathSwapRouteTerms.Action(id: row.id, index: row.routeLeg, stage: row.stage, outcome: row.verifiedOutcome,
                recipientID: row.recipientAccountID, network: row.payout?.network, reference: row.payout?.reference,
                decimals: row.payout?.decimals, received: row.payout?.amount)
        }
        switch try terms.next(actions, now: .now) {
        case .settle(let id):
            guard let pending = rows.first(where: { $0.id == id }) else { throw OathSwapFailure.changed }
            OathWalletConnectService.shared.resumeChainSubmissions()
            try await OathDiagnostics.withChain(pending.network) {
                _ = try await OathSwapSettlement.refresh(pending, database: db, catalog: catalog, session: session)
            }
            if pending.stage != "swap" || pending.chainState == "confirmed" {
                let current = try await db.nativeSwapOrders(walletID: record.walletID, id: pending.id).first
                if let current, current.verifiedOutcome != "pending" { return 0 }
            }
            return pending.stage == "swap" ? 5 : 2
        case .sign(let index, let amount):
            let leg = terms.legs[index]
            try await OathDiagnostics.withChain(leg.source.network.chain.id) {
                try await sign(leg, index: index, amount: amount, record: record, actions: rows.filter { $0.routeLeg == index },
                               session: session, db: db, catalog: catalog)
            }
            return 2
        case .finish(let state):
            try await db.setNativeSwapRouteState(id: record.id, walletID: terms.walletID, state: state)
            return 5
        }
    }

    private static func sign(_ leg: OathSwapRouteTerms.Leg, index: Int, amount: String, record: NativeSwapRouteRecord, actions: [NativeSwapOrder],
                             session: OathWalletSession, db: OathDatabase, catalog: OathLiFiCatalog) async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw CancellationError() }
        guard let accounts = session.portfolio?.accounts,
              let sender = accounts.first(where: { $0.id == leg.senderID && $0.address == leg.sender }),
              let recipient = accounts.first(where: { $0.id == leg.recipientID && $0.address == leg.recipient }),
              let requested = OathSwapCheckout(review: .init(source: leg.source, destination: leg.destination, atomic: amount),
                                               minimum: leg.minimum, sender: sender, recipient: recipient, session: session,
                                               id: leg.id, filterBySelection: false, quoteSender: leg.quoteSender) else { throw OathSwapRouteIssue.unsupportedRecipient }
        let spent = try actions.reduce("0") { sum, row in
            guard let prior = row.routeFee else { throw OathSwapFailure.changed }
            return try EVMSendAmount.add(sum, prior)
        }
        async let funds = OathSwapFunding.balances(requested, vault: session.vault)
        let order: OathSwapCheckout
        if index > 0, leg.source.isNative {
            order = try await requested.withAmount(leg.fundedInput(amount, balance: funds, spentGas: spent))
        } else { order = requested }
        let quote: OathLiFiQuote
        if index == 0, actions.isEmpty, order.atomic == leg.amount,
           let reviewed = await OathSwapRouteWorker.shared.takeFirstQuote(routeID: record.id, terms: record.terms) {
            quote = reviewed
        } else {
            quote = try await catalog.routeStep(leg.providerStep, intent: order.intent, tool: leg.tool, originalAmount: leg.templateAmount ?? leg.amount)
        }
        try await OathSwapRouteWorker.shared.validate(leg, quote: quote, spending: order.atomic)
        let balance = try await funds
        let plan = try await OathSwapSigner.prepare(order, quote: quote, vault: session.vault, funds: balance)
        try OathSwapFunding.check(plan, order: order, funds: balance)
        try leg.checkGas(spent: spent, remaining: plan.fundingFee)
        // A stale allowance read cannot cause a second signature, even after a relaunch.
        guard !actions.contains(where: { $0.stage == plan.stage.rawValue }) else { return }
        let fee = plan.stage == .swap ? plan.fundingFee : try OathSwapBudget.scale(plan.plan.fee.amount, from: plan.plan.fee.decimals,
                                                                                   to: leg.source.network.nativeToken.decimals, roundUp: true)
        try leg.checkGas(spent: spent, remaining: fee)
        let currency = record.receiptDetails?.currency ?? session.portfolio?.currency ?? "USD"
        let rate = session.portfolio.flatMap { $0.currency == currency ? $0.displayExchangeRate : nil }
        let source = leg.source.receiptAsset(currency: currency, rate: rate)
        let receipt = NativeSwapReceiptDetails(amount: order.atomic, decimals: source.decimals,
            fiat: OathSwapReceiptPresentation.fiat(order.atomic, asset: source), currency: currency,
            estimatedSeconds: quote.estimate.executionDuration?.seconds, sourceAsset: source,
            destinationAsset: leg.destination.receiptAsset(currency: currency, rate: rate),
            expectedReceive: quote.estimate.toAmount)
        try await db.trackNativeSwap(id: plan.id, walletID: record.walletID, accountID: sender.id, network: order.sourceNetwork,
            source: leg.source.network.id, destination: leg.destination.network.id, tool: quote.tool, stage: plan.stage.rawValue,
            pay: leg.source.symbol, receive: leg.destination.symbol, payReference: leg.source.walletReference,
            receiveReference: leg.destination.walletReference, recipientAccountID: recipient.id, routeID: record.id, routeLeg: index, routeFee: fee,
            receiptDetails: receipt)
        let ticket = OathSwapRouteTicket(record, leg: index, order: order, action: plan)
        _ = try await OathSwapRouteTicket.$current.withValue(ticket) {
            try await OathSwapSigner.submit(plan, order: order, vault: session.vault, digits: nil, reason: "", didJournal: {
                OathSwapTiming.mark("Routed signature journaled", order.id)
                OathWalletConnectService.shared.resumeChainSubmissions()
                _ = await OathDiagnostics.attempt("record_route_signature_time") { try await db.markNativeSwapSigned(id: plan.id) }
            }) {
                try Task.checkCancellation()
                let valid = await MainActor.run { order.isCurrent(in: session) && UIApplication.shared.applicationState == .active }
                guard valid else { throw CancellationError() }
                guard let latest = try await db.nativeSwapRoute(id: record.id, walletID: record.walletID),
                      latest.state == "active", latest.seal == record.seal else { throw CancellationError() }
                guard (0...90).contains(Date.now.timeIntervalSince(plan.created)) else { throw OathSwapRouteIssue.priceChanged }
            }
        }
        if record.reason != nil { try await db.setNativeSwapRouteWaiting(id: record.id, walletID: record.walletID, reason: nil) }
    }
}
