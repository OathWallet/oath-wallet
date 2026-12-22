import Foundation
import OathAnkr
import OathBitcoin
import OathDatabase
import OathDiagnostics

/// Shares the app's unlock/foreground lifetime with normal send reconciliation.
/// Neither receipt dismissal nor changing the selected wallet discards work.
actor OathPostSwapBalanceRefresh {
    static let shared = OathPostSwapBalanceRefresh()
    private var worker: SwapBalanceRefresher?
    private var generation = UUID()

    func resume(vault: OathWalletVault) async {
        let ticket = generation
        do {
            if worker == nil {
                let db = try await vault.database()
                guard ticket == generation, !Task.isCancelled else { return }
                if let worker { await worker.resume(); return }
                worker = SwapBalanceRefresher(database: db) { _, jobs in
                    await withTaskGroup(of: String?.self) { group in
                        var next = 0, completed = Set<String>()
                        func enqueue() {
                            guard next < jobs.count, !Task.isCancelled else { return }
                            let job = jobs[next]; next += 1
                            group.addTask {
                                do {
                                    try Task.checkCancellation()
                                    return try await Self.refresh(job, database: db, vault: vault) ? job.id : nil
                                } catch {
                                    // Lock/cancellation and changed receipts retain their durable work.
                                    if Task.isCancelled || error is CancellationError || error as? StoreError == .staleSync { return nil }
                                    OathDiagnostics.record(error, component: "swap", operation: "balance_refresh_asset",
                                        context: ["chain": job.networkID, "stage": job.side])
                                    return nil
                                }
                            }
                        }
                        // Independent assets/sides proceed together, with bounded
                        // traffic. One slow token never blocks the other payout.
                        for _ in 0..<4 { enqueue() }
                        for await id in group { if let id { completed.insert(id) }; enqueue() }
                        return completed
                    }
                }
            }
            await worker?.resume()
        } catch { OathDiagnostics.record(error, component: "swap", operation: "balance_refresh_start") }
    }

    private static func refresh(_ job: SwapBalanceRefresh, database: OathDatabase, vault: OathWalletVault) async throws -> Bool {
        guard let adapter = SwapBalanceAdapter.forNetwork(job.networkID) else { throw StoreError.invalidValue("missing swap balance adapter") }
        if adapter == .evm, let network = EVMSendNetwork(rawValue: job.networkID) {
            return try await database.refreshEVMSwapBalance(job, client: OathEVMSendService.shared.connection(network))
        }
        let account = try await database.prepareSwapBalanceRefresh(job), started = Date.now
        let sync = OathAnkrSync.shared
        switch adapter {
        case .utxo:
            // UTXO sends may combine several address types on the same wallet.
            let accounts = try await database.accounts(walletID: job.walletID).filter { $0.networkID == job.networkID }
            _ = try await BitcoinConcurrent.map(accounts.map(\.id), limit: 2) { id in
                try await OathDiagnostics.$chain.withValue(job.networkID) {
                    try await OathDiagnostics.$operationID.withValue(UUID()) {
                        try await OathBitcoinSync.shared.refresh(accountID: id, vault: vault, includeHistory: false)
                    }
                }
            }
        case .solana:
            let selected = try await database.solanaSigningAccount(accountID: account.id)
            guard selected.address == job.owner else { return false } // Never write one receive address's balance over another.
            try await sync.refreshSolana(accountID: account.id)
        case .tron: try await sync.refreshTron(accountID: account.id)
        case .sui: try await sync.refreshSui(accountID: account.id)
        case .stellar: try await sync.refreshStellar(accountID: account.id)
        case .ton: try await sync.refreshTon(accountID: account.id)
        case .aptos: try await sync.refreshAptos(accountID: account.id)
        case .near: try await sync.refreshNear(accountID: account.id)
        case .xrpl: try await sync.refreshXrpl(accountID: account.id)
        case .polkadot: try await sync.refreshPolkadot(accountID: account.id)
        case .thorchain: try await sync.refreshThorchain(accountID: account.id)
        case .evm: throw StoreError.invalidValue("missing EVM network")
        }
        try Task.checkCancellation()
        return try await database.swapBalanceIsCurrent(job, refreshedAfter: started)
    }

    func pause() async { generation = UUID(); await worker?.pause() }
    func reset() async { generation = UUID(); await worker?.pause(); worker = nil }
}
