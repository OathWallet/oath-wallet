import Foundation
import Observation
import OathDatabase
import OathDiagnostics

struct OathSwapInventoryRequest: Equatable, Sendable {
    let scope: OathSwapWalletInventory.Scope
    let currency: String
    let networks: [OathSwapNetwork]
    let source: OathSwapAsset.WalletKey?

    func hasSameWallet(as other: Self) -> Bool {
        // Catalog refreshes can add networks or update their metadata. Previously
        // observed identities still supply valid display balances for this account.
        scope == other.scope && currency == other.currency
    }
}

/// Display state outlives a tab's view. Signing/review state remains in the editor.
@MainActor @Observable
final class OathSwapScreenState {
    struct Identity: Equatable, Sendable {
        let wallet: String
        let selection: HomeAccountSelection?
    }

    private(set) var identity: Identity?
    var draft = OathSwapDraft()
    var options: OathSwapOptions?
    var inventory: (request: OathSwapInventoryRequest, value: OathSwapWalletInventory)?
    @ObservationIgnored let inventoryBuilder = OathSwapWalletInventoryBuilder()

    func setWallet(_ wallet: String?, selection: HomeAccountSelection?) {
        let next = wallet.map { Identity(wallet: $0, selection: selection) }
        guard identity != next else { return }
        if identity?.wallet == next?.wallet { draft.resetAmount() }
        else { draft = OathSwapDraft() }
        inventory = nil
        identity = next
        // Public catalogs can be reused by another wallet; amounts and accounts cannot.
    }

    func prepareCatalog(for identity: Identity, walletNetworks: Set<String>, catalog: OathLiFiCatalog,
                        saved: OathSwapPair?, scope: OathSwapWalletScope = .unrestricted) async {
        guard self.identity == identity, draft.source == nil else { return }
        let choices: OathSwapOptions
        if let options { choices = options }
        else {
            let networks = await catalog.cachedNetworks()
            guard !networks.isEmpty else { return } // First use: the editor can discover provider coverage.
            choices = await catalog.options(for: networks)
        }
        guard !Task.isCancelled, self.identity == identity, draft.source == nil else { return }
        choices.apply(to: &draft, saved: saved, walletNetworks: walletNetworks, scope: scope)
        options = choices
    }

    func prepareInventory(_ request: OathSwapInventoryRequest,
                          read: @Sendable () async throws -> [Holding],
                          bitcoinAddresses: @Sendable () async throws -> [String: [String]] = { [:] },
                          validate: @escaping @Sendable (String, OathImportChain) -> Bool,
                          isCurrent: @MainActor () -> Bool) async {
        guard matches(request), isCurrent(), inventory?.request != request else { return }
        await OathDiagnostics.$chain.withValue(draft.source?.network.chain.id) {
            await OathDiagnostics.$operationID.withValue(UUID()) {
                do {
                    async let rows = read()
                    async let addresses = bitcoinAddresses()
                    let prepared = try await inventoryBuilder.prepare(request.scope, networks: request.networks, holdings: rows,
                        source: request.source, bitcoinAddresses: addresses, validate: validate)
                    guard !Task.isCancelled, matches(request), isCurrent(), inventory?.request != request else { return }
                    inventory = (request, prepared)
                } catch {
                    // Cancellation and an obsolete wallet/account are expected task teardown.
                    guard !Task.isCancelled, !OathDiagnostics.isExpectedCancellation(error), matches(request), isCurrent() else { return }
                    OathDiagnostics.record(error, component: "swap", operation: "prepare_cached_inventory")
                }
            }
        }
    }

    private func matches(_ request: OathSwapInventoryRequest) -> Bool {
        identity == Identity(wallet: request.scope.wallet, selection: request.scope.selection) &&
            draft.source?.walletKey == request.source
    }
}
