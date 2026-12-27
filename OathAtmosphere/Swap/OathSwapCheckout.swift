import Foundation
import OathAnkr
import OathDatabase

/// Freeze the selected wallet, accounts and token pair throughout native review and signing.
struct OathSwapCheckout: Identifiable, Hashable, Sendable {
    let id: UUID
    let sender: AccountRecord
    /// Bitcoin can fund one transaction from this account's receiving/change addresses.
    /// Keep the quoted pool pinned through fee checks, signing and route recovery.
    let quoteSender: String
    let recipient: AccountRecord
    let selection: HomeAccountSelection?
    let isBridge: Bool
    let source: OathSwapAsset
    private(set) var atomic: String
    private(set) var minimum: String
    let destination: OathSwapAsset
    var sourceNetwork: String { sender.networkID }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func withAmount(_ amount: String) -> Self {
        var checkout = self
        checkout.atomic = amount
        return checkout
    }

    func withMinimum(_ value: String) -> Self {
        var copy = self
        copy.minimum = value
        return copy
    }

    func matchesTerms(of other: Self) -> Bool {
        selection == other.selection && sender == other.sender && quoteSender == other.quoteSender && recipient == other.recipient &&
            atomic == other.atomic && source.id == other.source.id && destination.id == other.destination.id &&
            source.walletKey == other.source.walletKey &&
            destination.walletKey == other.destination.walletKey &&
            source.network.diamondAddress == other.source.network.diamondAddress &&
            destination.network.diamondAddress == other.destination.network.diamondAddress
    }

    @MainActor static func accounts(for asset: OathSwapAsset, in session: OathWalletSession) -> [AccountRecord] {
        accounts(on: asset.network.chain, in: session)
    }

    @MainActor static func accounts(on chain: OathImportChain, in session: OathWalletSession, filterBySelection: Bool = true) -> [AccountRecord] {
        guard session.isUnlocked, !session.changingWallet, !session.resetting,
              let snapshot = session.portfolio, snapshot.wallet.supportsActiveUse,
              snapshot.wallet.id == session.displayedProfile?.id.uuidString else { return [] }
        return snapshot.accounts.filter { record in
            guard record.walletID == snapshot.wallet.id, record.networkID == chain.id,
                  record.supportsActiveUse, OathScanAddress.decode(record.address, chain: chain) != nil else { return false }
            if filterBySelection, let scope = session.selectedHomeAccount,
               scope.family.owns(network: chain.id) {
                return record.derivationPath == scope.path
            }
            return true
        }.sorted { ($0.accountIndex, $0.id) < ($1.accountIndex, $1.id) }
    }

    @MainActor init?(review: OathSwapReview, minimum: String, sender: AccountRecord, recipient: AccountRecord, session: OathWalletSession,
                     id: UUID = UUID(), filterBySelection: Bool = true, quoteSender: String? = nil) {
        guard Self.accounts(on: review.source.network.chain, in: session, filterBySelection: filterBySelection).contains(sender),
              Self.accounts(on: review.destination.network.chain, in: session, filterBySelection: filterBySelection).contains(recipient) else { return nil }
        let quotedSender = quoteSender ?? review.accounts?.sender ?? sender.address
        let network = review.source.network
        guard network.family == "UTXO" || network.addressKey(quotedSender) == network.addressKey(sender.address),
              review.accounts.map({ network.addressKey($0.sender) == network.addressKey(quotedSender) &&
                  review.destination.network.addressKey($0.recipient) == review.destination.network.addressKey(recipient.address) }) ?? true
        else { return nil }
        self.id = id
        self.sender = sender
        self.quoteSender = quotedSender
        self.recipient = recipient
        self.selection = session.selectedHomeAccount
        self.isBridge = review.isBridge
        self.source = review.source
        self.minimum = minimum
        self.destination = review.destination
        self.atomic = review.atomic
    }

    @MainActor func isCurrent(in session: OathWalletSession) -> Bool {
        guard session.isUnlocked, !session.changingWallet, !session.resetting, session.selectedHomeAccount == selection,
              let snapshot = session.portfolio, snapshot.wallet.id == sender.walletID,
              session.displayedProfile?.id.uuidString == sender.walletID else { return false }
        return [sender, recipient].allSatisfy { approved in
            snapshot.accounts.contains { $0.id == approved.id && $0.walletID == approved.walletID &&
                $0.networkID == approved.networkID && $0.address == approved.address && $0.supportsActiveUse }
        }
    }
}

/// A single unsigned preparation, scoped to the exact draft and the quote that unlocked Review.
struct OathSwapPreparation: Sendable {
    let checkout: OathSwapCheckout
    let plan: OathSwapSigner.Prepared
    let received: ContinuousClock.Instant

    func matches(_ order: OathSwapCheckout, maximumAge: Duration = .seconds(15)) -> Bool {
        received.duration(to: .now) < maximumAge && checkout.matchesTerms(of: order) &&
            plan.id == checkout.requestID(plan.stage)
    }
}

/// The amounts the user can authorize before the chain builds its unsigned transaction.
/// All comparisons use integer base units. Fiat prices are only presentation metadata.
struct OathSwapConsent: Sendable {
    struct Leg: Sendable {
        let quote: OathLiFiQuote
        let network: OathSwapNetwork
        let cap: String
    }
    let order: OathSwapCheckout
    let minimum: String
    let maximumDebit: String?
    let legs: [Leg]
    let expiry: ContinuousClock.Instant

    init?(order: OathSwapCheckout, route: OathLiFiRoutes.Route, networks: [OathSwapNetwork],
          maximumDebit: String?, expiry: ContinuousClock.Instant) {
        guard expiry > .now, route.canPrepare, (1...16).contains(route.steps.count),
              route.fromAmount == order.atomic, !route.toAmountMin.allSatisfy({ $0 == "0" }),
              OathSendAmount.units(route.toAmountMin, decimals: order.destination.token.decimals) != nil else { return nil }
        var limits: [Leg] = []
        for step in route.steps {
            guard let q = step.quotedTerms, let network = networks.first(where: { $0.id == q.action.fromChainId }),
                  q.action.fromChainId == step.action.fromChainId, q.action.toChainId == step.action.toChainId,
                  // Provider surcharges and bridge account rent need an exact review.
                  !q.requiresBridgeRentCheck(on: network),
                  !(q.estimate.feeCosts ?? []).contains(where: { !$0.included && $0.amount != "0" }),
                  let cap = try? q.deferredGasBudget(on: network), cap != "0" else { return nil }
            limits.append(.init(quote: q, network: network, cap: cap))
        }
        guard let first = limits.first?.quote, let last = limits.last?.quote,
              order.source.network.addressKey(first.action.fromAddress) == order.source.network.addressKey(order.quoteSender),
              order.destination.network.addressKey(last.action.toAddress) == order.destination.network.addressKey(order.recipient.address),
              order.source.matchesToken(chainID: first.action.fromChainId, address: first.action.fromToken.address, decimals: first.action.fromToken.decimals),
              order.destination.matchesToken(chainID: last.action.toChainId, address: last.action.toToken.address, decimals: last.action.toToken.decimals)
        else { return nil }
        self.order = order
        self.minimum = route.toAmountMin
        self.maximumDebit = maximumDebit
        self.expiry = expiry
        self.legs = limits
    }

    // Never ask for a signature on an indicative allowance or intermediate debit.
    // Keep the fast path for a single step without token approvals.
    var canAuthorizePreview: Bool {
        legs.count == 1 && (order.source.isNative || !["EVM", "TVM"].contains(order.source.network.family))
    }

    func validate(_ prepared: OathReviewedSwap) throws {
        guard ContinuousClock.now < expiry else { throw OathSwapFailure.expired }
        let actual = prepared.order
        guard order.selection == actual.selection, order.sender == actual.sender, order.quoteSender == actual.quoteSender,
              order.source.walletKey == actual.source.walletKey,
              let floor = prepared.minimum, !EVMSendAmount.less(floor, minimum),
              !EVMSendAmount.less(order.atomic, actual.atomic),
              maximumDebit != nil || actual.atomic == order.atomic else { throw OathSwapFailure.changed }
        var sourceFees = "0"
        func checkLeg(_ index: Int, _ source: OathSwapAsset, _ destination: OathSwapAsset, _ sender: String,
                      _ recipient: String, _ tool: String, _ fee: String, _ amount: String) throws {
            let bound = legs[index], q = bound.quote
            guard source.matchesToken(chainID: q.action.fromChainId, address: q.action.fromToken.address, decimals: q.action.fromToken.decimals),
                  destination.matchesToken(chainID: q.action.toChainId, address: q.action.toToken.address, decimals: q.action.toToken.decimals),
                  source.network.addressKey(sender) == source.network.addressKey(q.action.fromAddress),
                  destination.network.addressKey(recipient) == destination.network.addressKey(q.action.toAddress),
                  q.tool == tool, !EVMSendAmount.less(q.action.fromAmount, amount),
                  !EVMSendAmount.less(bound.cap, fee) else { throw OathSwapFailure.changed }
            if source.network.id == order.source.network.id { sourceFees = try EVMSendAmount.add(sourceFees, fee) }
        }
        let first = prepared.first.quote
        guard first.estimate.approvalAddress.map(actual.source.network.addressKey) ==
                legs[0].quote.estimate.approvalAddress.map(actual.source.network.addressKey),
              !(first.estimate.feeCosts ?? []).contains(where: { !$0.included && $0.amount != "0" }) else { throw OathSwapFailure.changed }
        switch prepared {
        case .direct(let draft):
            guard order.withAmount(actual.atomic).matchesTerms(of: actual), legs.count == 1, draft.plan.stage == .swap, draft.matches(actual, maximumAge: .seconds(90)) else { throw OathSwapFailure.changed }
            try first.validateTerms(actual.intent.withMinimum(minimum))
            try checkLeg(0, actual.source, actual.destination, actual.quoteSender, actual.recipient.address,
                         first.tool, draft.plan.fundingFee, actual.atomic)
        case .route(let draft):
            guard legs.count == draft.terms.legs.count, let firstLeg = draft.terms.legs.first,
                  draft.terms.walletID == actual.sender.walletID, firstLeg.senderID == actual.sender.id,
                  firstLeg.amount == actual.atomic, firstLeg.tool == first.tool,
                  !EVMSendAmount.less(firstLeg.maxGas, draft.first.fundingFee),
                  draft.terms.legs.last?.recipientID == order.recipient.id,
                  draft.terms.legs.last?.destination.walletKey == order.destination.walletKey,
                  try draft.terms.encoded() == draft.encodedTerms else { throw OathSwapFailure.changed }
            try first.validateTerms(firstLeg.intent(amount: actual.atomic))
            try draft.terms.check(now: .now)
            for (index, leg) in draft.terms.legs.enumerated() {
                guard leg.extraNative == "0", leg.extraAsset == "0" else { throw OathSwapFailure.changed }
                guard leg.approvalSpender == leg.source.network.addressKey(legs[index].quote.estimate.approvalAddress ?? "") else { throw OathSwapFailure.changed }
                try checkLeg(index, leg.source, leg.destination, leg.quoteSender ?? leg.sender, leg.recipient,
                             leg.tool, leg.maxGas, leg.amount)
            }
        }
        if let maximumDebit {
            let total = try EVMSendAmount.add(actual.atomic, actual.source.isNative ? sourceFees : "0")
            guard !EVMSendAmount.less(maximumDebit, total) else { throw OathSwapFailure.changed }
        }
    }
}
