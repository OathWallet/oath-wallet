import Foundation
import OathAnkr
import OathDatabase
import Synchronization

extension CheckHomePortfolio {
    @MainActor static func verifySwapResponsiveness() async throws {
        try await verifySwapScreenState()
        let wallet = "responsiveness-fixture"
        // A public checksummed fixture exercises the same EIP-55 work as imported wallets.
        let address = "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
        let network = OathSwapNetwork(id: 1, chain: .ethereum, family: "EVM",
            nativeToken: .init(chainId: 1, address: EVMPermissionRemoval.zero, symbol: "ETH", name: "Ether",
                decimals: 18, logoURI: nil, verificationStatus: "verified"))
        let accounts = (0..<20).map {
            AccountRecord(id: "a\($0)", walletID: wallet, networkID: "ethereum", address: address,
                derivationPath: "m/44'/60'/0'/0/\($0)", accountIndex: $0)
        }
        let rows = try (0..<1_000).map { index in
            try holding(index, amount: index < 50 ? "0" : "100", network: "ethereum", decimals: 18,
                account: accounts[index / 50].id, reference: "0x" + String(format: "%040x", index % 50 + 1))
        }
        let source = OathSwapAsset(network: network,
            token: .init(chainId: 1, address: rows[0].reference, symbol: "T", name: "Token", decimals: 18, logoURI: nil, verificationStatus: nil),
            walletReference: rows[0].reference)
        let scope = OathSwapWalletInventory.Scope(wallet: wallet, accounts: accounts, selection: nil)
        let validations = Mutex(0)
        let builder = OathSwapWalletInventoryBuilder()
        let validate: @Sendable (String, OathImportChain) -> Bool = { address, chain in
            precondition(!Thread.isMainThread, "Swap inventory validation blocked the UI thread")
            validations.withLock { $0 += 1 }
            return OathScanAddress.decode(address, chain: chain) != nil
        }
        var ticks = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                ticks += 1
                do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
            }
        }
        let prepared = try await builder.prepare(scope, networks: [network], holdings: rows, source: source.walletKey, validate: validate)
        heartbeat.cancel()
        precondition(ticks > 0, "Inventory preparation monopolized the main actor")
        precondition(prepared.pay.holdings[source.walletKey]?.accountID == "a1")
        precondition(prepared.sender(for: source)?.id == "a1")
        precondition(prepared.recipient(for: source, senderID: "a1")?.id == "a1")
        precondition(prepared.receive.holdings[source.walletKey]?.accountID == "a1")
        precondition(prepared.byAccount[source.walletKey]?["a0"]?.amountAtomic == "0")
        _ = try await builder.prepare(scope, networks: [network], holdings: rows, source: nil, validate: validate)
        precondition(validations.withLock { $0 } == accounts.count, "Quote/pair updates repeated address validation")
        var refreshedRows = rows
        refreshedRows[50] = try holding(50, amount: "0", network: "ethereum", decimals: 18,
            account: "a1", reference: rows[50].reference)
        let refreshed = try await builder.prepare(scope, networks: [network], holdings: refreshedRows,
            source: source.walletKey, validate: validate)
        precondition(refreshed.byAccount[source.walletKey]?["a1"]?.amountAtomic == "0", "Cached accounts hid a new zero balance")
        precondition(refreshed.sender(for: source)?.id == "a2" && refreshed.receiveSenderID == "a2")
        precondition(validations.withLock { $0 } == accounts.count, "Balance updates must not repeat account validation")

        // Compare the previous rendering lookup with the prepared lookup. This is
        // a host CPU benchmark, not a device frame-rate measurement.
        func legacyLookup() -> Holding? {
            let matches = rows.filter {
                !$0.isCatalogPreview && $0.networkID == source.network.chain.id &&
                    OathSwapPickerBalances.key(for: $0, on: source.network) == source.walletKey
            }
            let eligible = accounts.filter {
                $0.walletID == wallet && $0.networkID == "ethereum" && $0.supportsActiveUse &&
                    OathScanAddress.decode($0.address, chain: .ethereum) != nil
            }.sorted { ($0.accountIndex, $0.id) < ($1.accountIndex, $1.id) }
            var result: Holding?
            for account in eligible {
                if let row = matches.first(where: { $0.accountID == account.id }), OathSwapPickerBalances.prefers(row, over: result) { result = row }
            }
            return result
        }
        let baseline = ContinuousClock.now
        for _ in 0..<100 { precondition(legacyLookup()?.accountID == "a1") }
        let oldTime = baseline.duration(to: .now)
        let after = ContinuousClock.now
        for _ in 0..<100 { precondition(prepared.pay.holdings[source.walletKey]?.accountID == "a1") }
        let newTime = after.duration(to: .now)
        print("Swap lookup benchmark, 1,000 holdings / 100 lookups: before \(oldTime), after \(newTime); main-actor heartbeats during preparation: \(ticks)")
        precondition(newTime < oldTime, "Rendering must use prepared lookups")

        let selected = HomeAccountSelection(family: .evm, path: accounts[0].derivationPath)
        let scoped = try await builder.prepare(.init(wallet: wallet, accounts: accounts, selection: selected),
            networks: [network], holdings: rows, source: source.walletKey, validate: validate)
        precondition(scoped.pay.holdings[source.walletKey]?.accountID == "a0", "Do not escape the user's account scope")
        let removed = try await builder.prepare(.init(wallet: "another-wallet", accounts: accounts, selection: nil),
            networks: [network], holdings: rows, source: source.walletKey, validate: validate)
        precondition(removed.pay.holdings.isEmpty && removed.accounts.isEmpty)

        let cancelled = Task { try await builder.prepare(scope, networks: [network], holdings: rows, source: nil, validate: validate) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancelled inventory must not publish") }
        catch is CancellationError { }

        let search = OathSwapWalletSearch()
        let results = try await search.assets(balances: prepared.pay, starter: [:], listings: [:], details: [:], excluding: nil, query: "Token")
        precondition(results.count == 50)
        let excluded = try await search.assets(balances: prepared.pay, starter: [:], listings: [:], details: [:], excluding: source.id, query: "")
        precondition(excluded.count == 49)

        let tronAddress = "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb"
        let tron = OathSwapNetwork(id: 728126428, chain: .tron, family: "TVM",
            nativeToken: .init(chainId: 728126428, address: tronAddress, symbol: "TRX", name: "TRON", decimals: 6,
                logoURI: nil, verificationStatus: nil))
        precondition(tron.addressKey(tronAddress) == tronAddress)
        precondition(tron.addressKey("410000000000000000000000000000000000000000") == tronAddress)
        precondition(OathScanAddress.decode("T-invalid", chain: .tron) == nil, "Identity lookup must not replace address validation")
        print("PASS: off-main inventory preparation/search, cached account validation, exact account scope, zero balances, wallet changes and cancellation")
    }
}

private actor SwapSnapshotGate {
    private var continuation: CheckedContinuation<[Holding], Never>?
    var waiting: Bool { continuation != nil }
    func read() async -> [Holding] { await withCheckedContinuation { continuation = $0 } }
    func release(_ rows: [Holding]) { continuation?.resume(returning: rows); continuation = nil }
}

extension CheckHomePortfolio {
    @MainActor private static func verifySwapScreenState() async throws {
        let decodes = Mutex(0), reads = Mutex(0)
        let catalog = OathLiFiCatalog(session: .init(configuration: .ephemeral), evm: [1: .ethereum, 56: .bnb],
            starterURL: URL(fileURLWithPath: CommandLine.arguments[2]), canonical: { address, chain in
                decodes.withLock { $0 += 1 }
                return try? TokenDiscoveryNetworks.canonical(address, network: chain.id)
            })
        let state = OathSwapScreenState()
        let identity = OathSwapScreenState.Identity(wallet: "warm-wallet", selection: nil)
        state.setWallet(identity.wallet, selection: nil)
        await state.prepareCatalog(for: identity, walletNetworks: ["ethereum"], catalog: catalog, saved: nil)
        precondition(state.draft.source?.network.chain == .ethereum && state.draft.destination != nil)
        let pair = OathSwapPair(state.draft)!
        let accounts = [AccountRecord(id: "sender", walletID: identity.wallet, networkID: "ethereum",
            address: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed", derivationPath: "m/44'/60'/0'/0/0")]
        let request = OathSwapInventoryRequest(scope: .init(wallet: identity.wallet, accounts: accounts, selection: nil),
            currency: "USD", networks: state.options!.networks, source: state.draft.source!.walletKey)
        let row = try holding(0, amount: "1250000000000000000", network: "ethereum", native: true, decimals: 18, account: "sender")
        let validate: @Sendable (String, OathImportChain) -> Bool = { address, chain in
            precondition(!Thread.isMainThread, "Saved balance preparation blocked the main thread")
            return OathScanAddress.decode(address, chain: chain) != nil
        }
        await state.prepareInventory(request, read: {
            reads.withLock { $0 += 1 }; return [row]
        }, validate: validate, isCurrent: { true })
        precondition(state.inventory?.value.pay.holdings[request.source!]?.amountAtomic == row.amountAtomic)
        state.draft.input = "0.25"
        let before = decodes.withLock { $0 }
        // The session supplies these values synchronously to every new editor view.
        // Reentering never resets a pair or waits for the catalog/database again.
        for _ in 0..<20 {
            state.setWallet(identity.wallet, selection: nil)
            precondition(state.draft.source != nil && state.draft.destination != nil && state.draft.input == "0.25")
            precondition(state.inventory?.value.pay.holdings[request.source!]?.amountAtomic == row.amountAtomic)
            await state.prepareCatalog(for: identity, walletNetworks: ["ethereum"], catalog: catalog, saved: nil)
            await state.prepareInventory(request, read: {
                reads.withLock { $0 += 1 }; return []
            }, validate: validate, isCurrent: { true })
        }
        precondition(decodes.withLock { $0 } == before && reads.withLock { $0 } == 1)
        let extended = OathSwapInventoryRequest(scope: request.scope, currency: "USD", networks: [], source: nil)
        precondition(request.hasSameWallet(as: extended), "Metadata refresh must not erase known display balances")

        // Neither another wallet nor another signing-account selection inherits amounts/balances.
        state.setWallet("second-wallet", selection: nil)
        precondition(state.draft.source == nil && state.draft.input.isEmpty && state.inventory == nil)
        await state.prepareCatalog(for: .init(wallet: "second-wallet", selection: nil), walletNetworks: ["ethereum"], catalog: catalog, saved: pair)
        precondition(state.draft.source?.token.address == pair.pay.address && state.draft.destination?.token.address == pair.receive.address)
        state.draft.input = "1"
        state.setWallet("second-wallet", selection: .init(family: .evm, path: "m/44'/60'/0'/0/1"))
        precondition(state.draft.input.isEmpty && state.inventory == nil && state.draft.source != nil)
        state.setWallet(identity.wallet, selection: nil)
        await state.prepareCatalog(for: identity, walletNetworks: ["ethereum"], catalog: catalog, saved: pair)

        let walletGate = SwapSnapshotGate()
        let staleWallet = Task { await state.prepareInventory(request, read: { await walletGate.read() }, validate: validate, isCurrent: { true }) }
        while !(await walletGate.waiting) { await Task.yield() }
        state.setWallet("third-wallet", selection: nil)
        await walletGate.release([row]); await staleWallet.value
        precondition(state.inventory == nil && state.draft.source == nil)

        state.setWallet(identity.wallet, selection: nil)
        await state.prepareCatalog(for: identity, walletNetworks: ["ethereum"], catalog: catalog, saved: pair)
        let currencyGate = SwapSnapshotGate()
        var currentCurrency = true
        let staleCurrency = Task { await state.prepareInventory(request, read: { await currencyGate.read() }, validate: validate, isCurrent: { currentCurrency }) }
        while !(await currencyGate.waiting) { await Task.yield() }
        currentCurrency = false
        await currencyGate.release([row]); await staleCurrency.value
        precondition(state.inventory == nil, "An obsolete currency/account request replaced the current display")

        let liveGate = SwapSnapshotGate()
        let olderRead = Task { await state.prepareInventory(request, read: { await liveGate.read() }, validate: validate, isCurrent: { true }) }
        while !(await liveGate.waiting) { await Task.yield() }
        let latest = try holding(0, amount: "2500000000000000000", network: "ethereum", native: true, decimals: 18, account: "sender")
        let updated = try await state.inventoryBuilder.prepare(request.scope, networks: request.networks, holdings: [latest], source: request.source, validate: validate)
        state.inventory = (request, updated)
        await liveGate.release([row]); await olderRead.value
        precondition(state.inventory?.value.pay.holdings[request.source!]?.amountAtomic == latest.amountAtomic)

        state.inventory = nil
        let cancellationGate = SwapSnapshotGate()
        let cancelled = Task { await state.prepareInventory(request, read: { await cancellationGate.read() }, validate: validate, isCurrent: { true }) }
        while !(await cancellationGate.waiting) { await Task.yield() }
        cancelled.cancel(); await cancellationGate.release([row]); await cancelled.value
        precondition(state.inventory == nil)

        // A direct asset shortcut, unlike tab reentry, must start with a fresh amount.
        let coin = try holding(1, network: "bnb", native: true, decimals: 18)
        let reference = "0x" + String(repeating: "ab", count: 20)
        let token = try holding(2, amount: "0", network: "bnb", decimals: 6, reference: reference, symbol: "USDT")
        let other = try holding(3, network: "ethereum", decimals: 8, reference: reference, symbol: "USDT")
        func open(_ holding: Holding, scope: OathSwapWalletScope = .unrestricted) async -> Bool {
            await state.startSwap(for: holding, identity: identity, walletNetworks: ["ethereum", "bnb"],
                                  catalog: catalog, scope: scope) { true }
        }
        state.draft.input = "3.5"
        state.draft.switchUnits(price: 2, currency: "USD", locale: Locale(identifier: "en_US"))
        let editor = state.editorID
        let openedCoin = await open(coin)
        precondition(openedCoin && state.draft.source?.network.chain == .bnb && state.draft.source?.isNative == true)
        precondition(state.editorID != editor && state.draft.input.isEmpty && state.draft.fiatInput == nil)
        precondition(state.draft.destination != nil && state.draft.destination?.id != state.draft.source?.id)
        for network in state.options!.networks {
            let native = try holding(1, network: network.chain.id, native: true, decimals: network.nativeToken.decimals)
            let opened = await open(native)
            precondition(opened && state.draft.source?.walletKey == state.options!.native(network).walletKey)
        }

        let openedToken = await open(token)
        precondition(openedToken && state.draft.source?.walletKey == .init(networkID: 56, reference: reference, decimals: 6))
        precondition(state.draft.source?.walletDiscovered == true && state.draft.destination?.id != state.draft.source?.id)
        state.options!.apply(to: &state.draft, saved: pair, walletNetworks: ["ethereum", "bnb"])
        precondition(state.draft.source?.walletKey == .init(networkID: 56, reference: reference, decimals: 6))
        state.draft.input = "1"
        let openedSame = await open(token)
        precondition(openedSame && state.draft.input.isEmpty)
        let openedOther = await open(other)
        precondition(openedOther && state.draft.source?.walletKey == .init(networkID: 1, reference: reference, decimals: 8))

        let listed = state.options!.suggested[1]!.first!
        let preview = Holding.catalogPreview(account: accounts[0], address: accounts[0].address, assetID: "preview",
            reference: listed.walletReference, name: listed.token.name, symbol: listed.symbol, logo: nil)
        let openedPreview = await open(preview)
        precondition(openedPreview && state.draft.source?.walletKey == listed.walletKey && listed.token.decimals != 0)
        let previousEditor = state.editorID
        state.draft.input = "2"
        let unsupported = try holding(4, network: "unknown", native: true)
        let malformed = try holding(5, network: "ethereum", reference: "invalid")
        let rejected = await open(unsupported)
        let invalid = await open(malformed)
        let restricted = await open(coin, scope: .imported([]))
        var onDetail = true
        let leftDetail = await state.startSwap(for: coin, identity: identity, walletNetworks: ["bnb"],
                                               catalog: catalog, scope: .unrestricted) {
            defer { onDetail = false }
            return onDetail
        }
        precondition(!rejected && !invalid && !restricted && !leftDetail)
        precondition(state.draft.source?.walletKey == listed.walletKey && state.draft.input == "2" && state.editorID == previousEditor)
        state.setWallet("different-wallet", selection: nil)
        let stale = await open(coin)
        precondition(!stale && state.draft.source == nil)
        print("PASS: asset Swap shortcut for native coins, same-symbol tokens, previews, fresh amounts and unavailable or stale selections")
        print("PASS: saved Swap state before tab entry, 20 immediate reopenings without reads, account/wallet isolation, refresh continuity, stale-read rejection and cancellation")
    }
}
