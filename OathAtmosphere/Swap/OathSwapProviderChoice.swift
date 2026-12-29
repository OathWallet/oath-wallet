import Foundation
import OathAnkr
import OathDiagnostics

enum OathSwapProviderChoice {
    static func supportsUniswap(source: UInt64, destination: UInt64) -> Bool {
        source == destination && OathUniswapDeployments.chainIDs.contains(source)
    }

    /// Called only after a complete LI.FI catalog confirmed the missing network.
    static func unsupported(source: OathSwapNetwork, destination: OathSwapNetwork,
                            liFi: Set<UInt64>, uniswap: Bool) -> OathSwapRouteIssue {
        for network in [source, destination] where !liFi.contains(network.id) &&
            !(uniswap && OathUniswapDeployments.chainIDs.contains(network.id)) {
            return .unsupportedProviderNetwork(network: network.chain.name, provider: "LI.FI / Uniswap")
        }
        return .unsupportedBridge(provider: "LI.FI / Uniswap")
    }

    /// A provider without this capability is not evidence of route absence.
    /// Outages and specific quote failures take precedence over genuine no-route.
    static func preferredFailure(_ current: (any Error)?, _ next: any Error) -> any Error {
        func priority(_ error: any Error) -> Int {
            if (error as? OathSwapRouteIssue)?.isUnsupportedProvider == true { return 0 }
            if error as? OathSwapFailure == .noRoute || error as? OathSwapRouteIssue == .noRoute { return 1 }
            if error as? OathSwapRouteIssue == .priceImpactTooHigh { return 3 }
            return 2
        }
        guard let current else { return next }
        return priority(next) > priority(current) ? next : current
    }
    static func prefers(_ candidate: OathLiFiQuote, over current: OathLiFiQuote) -> Bool {
        if candidate.estimate.toAmount != current.estimate.toAmount {
            return EVMSendAmount.less(current.estimate.toAmount, candidate.estimate.toAmount)
        }
        let left = candidate.estimate.gasCosts?.first?.amount ?? "0", right = current.estimate.gasCosts?.first?.amount ?? "0"
        return EVMSendAmount.less(left, right)
    }
    static func capture<T: Sendable>(_ operation: @Sendable () async throws -> T) async -> Result<T, any Error> {
        do { return .success(try await operation()) }
        catch {
            // Unsupported selections and route absence are expected form outcomes.
            if error as? OathSwapFailure != .noRoute, error as? OathSwapRouteIssue != .noRoute,
               (error as? OathSwapRouteIssue)?.isUnsupportedProvider != true,
               !OathDiagnostics.isExpectedCancellation(error) {
                OathDiagnostics.record(error, component: "swap", operation: "compare_provider_quote")
            }
            return .failure(error)
        }
    }
    static func quote(_ a: Result<OathLiFiQuote, any Error>, _ b: Result<OathLiFiQuote, any Error>) throws -> OathLiFiQuote {
        try Task.checkCancellation()
        let candidates = [a, b].compactMap { try? $0.get() }
        guard let best = candidates.max(by: { lhs, rhs in
            if lhs.estimate.toAmount != rhs.estimate.toAmount { return EVMSendAmount.less(lhs.estimate.toAmount, rhs.estimate.toAmount) }
            let left = lhs.estimate.gasCosts?.first?.amount ?? "0", right = rhs.estimate.gasCosts?.first?.amount ?? "0"
            return EVMSendAmount.less(right, left)
        }) else { throw failure(a, b) }
        return best
    }
    static func route(_ a: Result<OathLiFiRoutes.Route?, any Error>, _ b: Result<OathLiFiRoutes.Route, any Error>) throws -> OathLiFiRoutes.Route? {
        try Task.checkCancellation()
        let values = [(try? a.get()) ?? nil, try? b.get()].compactMap { $0 }
        if let winner = values.max(by: { EVMSendAmount.less($0.comparablePayout, $1.comparablePayout) }) { return winner }
        let error = failure(a, b)
        if error as? OathSwapFailure == .noRoute || error as? OathSwapRouteIssue == .noRoute { return nil }
        throw error
    }
    private static func failure<A, B>(_ a: Result<A, any Error>, _ b: Result<B, any Error>) -> any Error {
        var result: (any Error)?
        if case .failure(let error) = a { result = error }
        else { result = OathSwapFailure.noRoute }
        if case .failure(let error) = b { result = preferredFailure(result, error) }
        return result ?? OathSwapFailure.noRoute
    }
}

extension OathLiFiQuote {
    func previewRoute() -> OathLiFiRoutes.Route {
        .init(fromChainId: action.fromChainId, toChainId: action.toChainId, fromToken: action.fromToken, toToken: action.toToken,
              fromAmount: action.fromAmount, toAmount: estimate.toAmount, toAmountMin: estimate.toAmountMin,
              gasCostUSD: nil, steps: [.init(toolDetails: .init(name: thorchain != nil ? "THORChain" : uniswap == nil ? tool : "Uniswap"), action: .init(fromChainId: action.fromChainId, toChainId: action.toChainId), quotedTerms: self)],
              fromAddress: action.fromAddress, toAddress: action.toAddress,
              fromAmountUSD: estimate.fromAmountUSD, toAmountUSD: estimate.toAmountUSD)
    }
}
