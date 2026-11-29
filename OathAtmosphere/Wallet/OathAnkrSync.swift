import OathDiagnostics
import Foundation
import OathDatabase
import OathAnkr

actor OathAnkrSync {
    static let shared = OathAnkrSync()
    private var service: AnkrSynchronizer?
    private var tron: TronSynchronizer?
    private var ton: TonSynchronizer?
    private var aptos: AptosSynchronizer?
    private var sui: SuiSynchronizer?
    private var thorchain: ThorchainSynchronizer?
    private var near: NearSynchronizer?
    private var xrpl: XrplSynchronizer?
    private var polkadot: PolkadotSynchronizer?
    private var stellar: StellarSynchronizer?
    private var arc: ArcSynchronizer?
    private var indexedEVM: [IndexedEVMChain: IndexedEVMSynchronizer] = [:]
    private var hyperevm: HyperEVMSynchronizer?
    private var robinhood: RobinhoodSynchronizer?
    private var solana: SolanaSynchronizer?
    private var cronos: CronosBalanceSynchronizer?
    private var epoch = UUID()
    func refreshCronos(walletID: String, accountIDs: Set<String>) async throws {
        guard OathImportChain.cronos.isEnabled, !accountIDs.isEmpty else { return }
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if cronos == nil {
            cronos = try CronosBalanceSynchronizer(database: db,
                client: OathTokenRPCConfiguration.bundled().makeEVMSendClient(network: .cronos))
        }
        try await cronos!.refresh(walletID: walletID, accountIDs: accountIDs)
    }
    private func synchronizer() async throws -> AnkrSynchronizer {
        if let service { return service }
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if let service { return service }
        let created = try OathTokenRPCConfiguration.bundled().makeAccountSynchronizer(database: db)
        service = created
        return created
    }
    func refresh(walletID: String, accountIDs: Set<String>) async throws {
        guard !accountIDs.isEmpty else { return }
        let ticket = epoch
        let service = try await synchronizer()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        let results = try await service.refresh(walletID: walletID, accountIDs: accountIDs)
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        try AnkrSyncOutcome.requireCompleteBalances(results)
    }
    func refreshBalances(walletID: String, accountIDs: Set<String>, networkIDs: Set<String>? = nil) async throws {
        guard !accountIDs.isEmpty else { return }
        let ticket = epoch
        let service = try await synchronizer()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        let results = try await service.refreshBalances(walletID: walletID, accountIDs: accountIDs, networkIDs: networkIDs)
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        try AnkrSyncOutcome.requireCompleteBalances(results)
    }
    func refreshSolana(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if solana == nil { solana = try OathTokenRPCConfiguration.bundled().makeSolanaSynchronizer(database: db) }
        try await solana!.refresh(accountID: accountID)
    }
    func refreshTron(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if tron == nil { tron = try OathTokenRPCConfiguration.bundled().makeTronSynchronizer(database: db) }
        try await tron!.refresh(accountID: accountID)
    }
    func refreshTon(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if ton == nil { ton = try OathTokenRPCConfiguration.bundled().makeTonSynchronizer(database: db) }
        try await ton!.refresh(accountID: accountID)
    }
    func refreshAptos(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if aptos == nil { aptos = try OathTokenRPCConfiguration.bundled().makeAptosSynchronizer(database: db) }
        try await aptos!.refresh(accountID: accountID)
    }
    func refreshSui(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if sui == nil { sui = try OathTokenRPCConfiguration.bundled().makeSuiSynchronizer(database: db) }
        try await sui!.refresh(accountID: accountID)
    }
    func refreshThorchain(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if thorchain == nil { thorchain = ThorchainSynchronizer(database: db) }
        try await thorchain!.refresh(accountID: accountID)
    }
    func refreshNear(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if near == nil { near = try OathTokenRPCConfiguration.bundled().makeNearSynchronizer(database: db) }
        try await near!.refresh(accountID: accountID)
    }
    func refreshXrpl(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if xrpl == nil { xrpl = try OathTokenRPCConfiguration.bundled().makeXrplSynchronizer(database: db) }
        try await xrpl!.refresh(accountID: accountID)
    }
    func refreshPolkadot(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if polkadot == nil { polkadot = try OathTokenRPCConfiguration.bundled().makePolkadotSynchronizer(database: db) }
        try await polkadot!.refresh(accountID: accountID)
    }
    func refreshStellar(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if stellar == nil { stellar = try OathTokenRPCConfiguration.bundled().makeStellarSynchronizer(database: db) }
        try await stellar!.refresh(accountID: accountID)
    }
    private func cancelIndexedEVM() async {
        await withTaskGroup(of: Void.self) { group in
            for service in indexedEVM.values { group.addTask { await service.cancel() } }
            await group.waitForAll()
        }
    }
    func refreshIndexedEVM(accountID: String, chain: IndexedEVMChain) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if indexedEVM[chain] == nil { indexedEVM[chain] = try OathTokenRPCConfiguration.bundled().makeIndexedEVMSynchronizer(database: db, chain: chain) }
        try await indexedEVM[chain]!.refresh(accountID: accountID)
    }
    func refreshHyperEVM(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if hyperevm == nil { hyperevm = try OathTokenRPCConfiguration.bundled().makeHyperEVMSynchronizer(database: db) }
        try await hyperevm!.refresh(accountID: accountID)
    }
    func refreshRobinhood(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if robinhood == nil { robinhood = try OathTokenRPCConfiguration.bundled().makeRobinhoodSynchronizer(database: db) }
        try await robinhood!.refresh(accountID: accountID)
    }
    func refreshArc(accountID: String) async throws {
        let ticket = epoch
        let db = try await OathDataEnvironment.shared.database()
        guard ticket == epoch, !Task.isCancelled else { throw CancellationError() }
        if arc == nil { arc = try OathTokenRPCConfiguration.bundled().makeArcSynchronizer(database: db) }
        try await arc!.refresh(accountID: accountID)
    }
    func cancel() async {
        epoch = UUID()
        async let cronosResult: () = cronos?.cancel() ?? ()
        async let evm: () = service?.cancel() ?? ()
        async let sol: () = solana?.cancel() ?? ()
        async let trx: () = tron?.cancel() ?? ()
        async let gram: () = ton?.cancel() ?? ()
        async let apt: () = aptos?.cancel() ?? ()
        async let suiResult: () = sui?.cancel() ?? ()
        async let thorchainResult: () = thorchain?.cancel() ?? ()
        async let nearResult: () = near?.cancel() ?? ()
        async let xrplResult: () = xrpl?.cancel() ?? ()
        async let polkadotResult: () = polkadot?.cancel() ?? ()
        async let stellarResult: () = stellar?.cancel() ?? ()
        async let robinhoodResult: () = robinhood?.cancel() ?? ()
        async let indexedResult: () = cancelIndexedEVM()
        async let hyperResult: () = hyperevm?.cancel() ?? ()
        async let arcResult: () = arc?.cancel() ?? ()
        _ = await (thorchainResult, indexedResult, hyperResult, arcResult, evm, sol, trx, gram, apt, suiResult, nearResult, xrplResult, stellarResult, robinhoodResult, polkadotResult)
        _ = await cronosResult
    }
}

/// Enriches local transfer history without delaying its first paint. One owner
/// per wallet, three requests at a time, and at most 24 receipts per pass.
actor OathSwapHistoryEnrichment {
    static let shared = OathSwapHistoryEnrichment()
    private var running = Set<String>()
    private var checkingSolana = Set<String>()

    func observe(walletID: String) async {
        while !Task.isCancelled {
            await refresh(walletID: walletID)
            do { try await Task.sleep(for: .seconds(30)) }
            catch { return } // Cancellation is normal view teardown.
        }
    }

    func refresh(walletID: String) async {
        guard running.insert(walletID).inserted else { return }
        defer { running.remove(walletID) }
        do {
            let db = try await OathDataEnvironment.shared.database()
            async let solana: Void = refreshSolana(walletID: walletID, db: db)
            let candidates = try await db.swapHistoryCandidates(walletID: walletID)
            for start in stride(from: 0, to: candidates.count, by: 3) {
                try Task.checkCancellation()
                await withTaskGroup(of: Void.self) { group in
                    for candidate in candidates[start..<min(start + 3, candidates.count)] {
                        group.addTask {
                            await OathDiagnostics.$chain.withValue(candidate.networkID) {
                                await OathDiagnostics.$operationID.withValue(UUID()) {
                                    do {
                                        try Task.checkCancellation()
                                        guard let network = EVMSendNetwork(rawValue: candidate.networkID) else { return }
                                        let evidence: EVMHistoryEvidence
                                        if let cached = candidate.cachedEvidence {
                                            let previous = try JSONDecoder().decode(EVMHistoryEvidence.self, from: cached)
                                            let client = try OathTokenRPCConfiguration.bundled().makeEVMSendClient(network: network)
                                            evidence = try await client.historyExecutionEvidence(previous)
                                        } else {
                                            let client = try OathTokenRPCConfiguration.bundled().makeEVMSendClient(network: network)
                                            evidence = try await client.historyEvidence(hash: candidate.hash)
                                        }
                                        try await db.saveSwapHistoryEvidence(evidence, candidate: candidate)
                                    } catch is CancellationError { return }
                                    catch {
                                        OathDiagnostics.record(error, component: "swap_history", operation: "enrich",
                                            context: ["chain": candidate.networkID])
                                    }
                                }
                            }
                        }
                    }
                }
            }
            await solana
        } catch is CancellationError { return }
        catch { OathDiagnostics.record(error, component: "swap_history", operation: "candidates") }
    }

    func refreshSolana(walletID: String, signature: String? = nil, db: OathDatabase) async {
        do {
            let candidates = try await db.solanaBridgeCandidates(walletID: walletID, signature: signature)
            for candidate in candidates {
                try Task.checkCancellation()
                let key = candidate.accountID + ":" + candidate.owner + ":" + candidate.signature
                guard checkingSolana.insert(key).inserted else { continue }
                defer { checkingSolana.remove(key) }
                await OathDiagnostics.$operationID.withValue(UUID()) {
                    await OathDiagnostics.withChain("solana") {
                        do {
                            try await resolve(candidate, db: db)
                        } catch {
                            guard !Task.isCancelled, !(error is CancellationError) else { return }
                            OathDiagnostics.record(error, component: "swap_history", operation: "solana_bridge_receipt")
                            _ = await OathDiagnostics.attempt("bridge_lookup_backoff") {
                                try await db.deferSolanaBridgeLookup(candidate, until: .now.addingTimeInterval(300))
                            }
                        }
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            OathDiagnostics.record(error, component: "swap_history", operation: "solana_bridge_candidates", context: ["chain": "solana"])
        }
    }

    private func resolve(_ candidate: SolanaBridgeCandidate, db: OathDatabase) async throws {
        let catalog = OathLiFiCatalog.shared
        let solana: UInt64 = 1_151_111_081_099_710
        let report = try await catalog.status(hash: candidate.signature, source: solana)
        try Task.checkCancellation()
        // An indexer can see the deposit before it knows the route.
        guard report.status != "NOT_FOUND", let target = report.destinationChain(from: solana, requested: candidate.requestedDestination),
              let send = report.sending, let input = send.token, let spent = send.amount else {
            try await db.deferSolanaBridgeLookup(candidate, until: .now.addingTimeInterval(60))
            return
        }
        guard send.txHash == candidate.signature, send.chainId == solana, report.fromAddress == candidate.owner,
              input.chainId == solana, input.usable, let tool = report.tool, OathLiFiToken.usableText(tool) else {
            throw OathSwapFailure.changed
        }
        guard target != solana else {
            // The same tracking program is also used for ordinary on-chain swaps.
            try await db.deferSolanaBridgeLookup(candidate, until: report.status == "DONE" ? .distantFuture : .now.addingTimeInterval(120))
            return
        }
        let outcome = try report.outcome(hash: candidate.signature, source: solana, destination: target, caseInsensitive: false)
        let networks = try await catalog.networks()
        guard let source = networks.first(where: { $0.id == solana }),
              let destination = networks.first(where: { $0.id == target }) else {
            try await db.deferSolanaBridgeLookup(candidate, until: .now.addingTimeInterval(3600))
            return
        }
        let reference = source.isNative(input.address) ? "native" : try TokenDiscoveryNetworks.canonical(input.address, network: "solana")
        var payout: BridgePayout?
        if outcome == .complete || outcome == .partial {
            // Commit the independently identified deposit before checking delivery.
            try await db.saveSolanaBridge(candidate, sourceReference: reference, decimals: input.decimals, spent: spent,
                                          tool: tool, outcome: "pending", payout: nil)
            guard let leg = report.receiving, leg.chainId == target, let token = leg.token, token.usable, token.chainId == target,
                  let amount = leg.amount, let hash = leg.txHash, let rawOwner = report.toAddress,
                  let owner = OathScanAddress.decode(rawOwner, chain: destination.chain)?.address,
                  destination.chain.transactionExplorerURL(hash: hash) != nil else { throw OathSwapFailure.changed }
            let network = destination.chain.id
            let output = destination.isNative(token.address) ? "native" : try TokenDiscoveryNetworks.canonical(token.address, network: network)
            let recipient = destination.addressKey(owner)
            let asset = AssetRecord(id: network + ":" + output, networkID: network, reference: output, name: token.name,
                                    symbol: token.symbol, decimals: token.decimals)
            let delivery = try BridgePayout(asset: asset, recipient: recipient,
                hash: OathSwapSettlementIdentity.hash(hash, network: network, evm: destination.chain.isEVM),
                amount: amount).ledgerUnits(isEVM: destination.chain.isEVM)
            var blockHash: String?
            if destination.chain.isEVM {
                guard let chain = EVMSendNetwork(rawValue: network), chain.chainID == target else { throw OathSwapFailure.unsupported }
                let client = try OathTokenRPCConfiguration.bundled().makeEVMSendClient(network: chain)
                blockHash = try await client.confirmedBridgePayoutBlock(hash: delivery.hash, reference: output,
                    recipient: recipient, amount: delivery.amount)
                guard blockHash != nil else { return }
            }
            if !destination.chain.isEVM {
                let indexed = try await db.hasIndexedBridgePayout(delivery, sourceAccountID: candidate.accountID)
                if !indexed {
                    guard try await OathSwapSettlement.confirmedPayout(delivery, network: destination) else { return }
                }
            }
            payout = BridgePayout(asset: delivery.asset, recipient: recipient, hash: delivery.hash,
                amount: delivery.amount, blockHash: blockHash)
        }
        try Task.checkCancellation()
        try await db.saveSolanaBridge(candidate, sourceReference: reference, decimals: input.decimals, spent: spent,
                                      tool: tool, outcome: outcome.rawValue, payout: payout)
    }
}
