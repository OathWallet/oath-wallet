import Foundation

// Compile with the editor and picker's shipping orchestration extracted by BenchmarkSwapHost.py.
// Only rendering and the provider transport are substituted. Times are milliseconds on the host.
@main @MainActor struct SwapPerformance {
    static func main() async throws {
        let origin = URL(string: CommandLine.arguments[1])!
        let starter = URL(fileURLWithPath: CommandLine.arguments[2])
        let iterations = Int(CommandLine.arguments[3])!
        let evm: [UInt64: OathImportChain] = [1: .ethereum, 56: .bnb, 137: .polygon, 10: .optimism, 8453: .base, 42161: .arbitrum]
        let session = URLSession(configuration: .ephemeral)
        let suite = "oath.swap.performance." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var samples: [[String: Any]] = []
        func ms(_ start: ContinuousClock.Instant) -> Double {
            let parts = start.duration(to: .now).components
            return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        }
        func measure(_ name: String, _ action: () async throws -> Void) async throws {
            let counters = origin.appendingPathComponent("benchmark")
            _ = try await session.data(from: counters.appendingPathComponent("begin"))
            let start = ContinuousClock.now
            try await action()
            let elapsed = ms(start)
            let (data, _) = try await session.data(from: counters.appendingPathComponent("end"))
            var sample = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            sample["stage"] = name
            sample["ms"] = elapsed
            samples.append(sample)
        }
        for _ in 0..<iterations {
            let catalog = OathLiFiCatalog(session: session, origin: origin, evm: evm, starterURL: starter) { value, chain in
                chain.isEVM ? value.lowercased() : value
            }
            var networks: [OathSwapNetwork] = []
            try await measure("open.localPair") {
                networks = await catalog.cachedNetworks()
                let choices = await catalog.options(for: networks)
                var draft = OathSwapDraft()
                choices.apply(to: &draft, saved: nil, walletNetworks: ["ethereum", "bnb"])
                precondition(draft.source != nil && draft.destination != nil)
            }
            try await measure("open.coldNetworkDiscovery") { networks = try await catalog.networks() }
            let eth = networks.first { $0.id == 1 }!, bnb = networks.first { $0.id == 56 }!
            let left = OathSwapAsset(network: eth, token: eth.nativeToken, walletReference: "native")
            let right = OathSwapAsset(network: bnb, token: bnb.nativeToken, walletReference: "native")
            let shell = SwapBenchmarkShell(catalog: catalog, networks: networks)
            shell.draft.source = left
            shell.draft.select(right, for: .receive)
            OathSwapPair(shell.draft)!.save(for: "fixture", defaults: preferences)
            try await measure("open.rememberedPair") {
                var restored = OathSwapDraft()
                let choices = await catalog.options(for: networks)
                choices.apply(to: &restored, saved: OathSwapPair.saved(for: "fixture", defaults: preferences), walletNetworks: ["ethereum", "bnb"])
                precondition(restored.source?.id == left.id && restored.destination?.id == right.id)
            }
            try await measure("home.inactiveSwap") {
                if let request = shell.pairRequest { await shell.refreshPair(request) }
                precondition(shell.pairRequest == nil)
            }
            shell.active = true
            try await measure("open.coldBridgeCatalogs") { await shell.refreshPair(shell.pairRequest!) }
            try await measure("open.warmBridgeCatalogs") { await shell.refreshPair(shell.pairRequest!) }
            let token = (await catalog.cachedTokens(on: eth)).first { $0.symbol == "USDC" }!
            let coldCatalog = OathLiFiCatalog(session: session, origin: origin, evm: evm, starterURL: starter) { value, _ in value }
            let sameChain = SwapBenchmarkShell(catalog: coldCatalog, networks: networks)
            sameChain.active = true
            sameChain.draft.source = left
            sameChain.draft.destination = token
            try await measure("open.coldSwapCatalog") { await sameChain.refreshPair(sameChain.pairRequest!) }
            let pickerCatalog = OathLiFiCatalog(session: session, origin: origin, evm: evm, starterURL: starter) { value, chain in
                chain.isEVM ? value.lowercased() : value
            }
            let six = [1, 56, 137, 10, 8453, 42161].map { id in networks.first { $0.id == UInt64(id) }! }
            let picker = SwapBenchmarkShell(catalog: pickerCatalog, networks: six)
            let keys = six.map { OathSwapAsset(network: $0, token: $0.nativeToken, walletReference: "native").walletKey }
            try await measure("picker.sixColdCatalogs") { await picker.loadWallet(.init(walletTokens: keys)) }
            try await measure("picker.warmSearch") {
                let rows = await pickerCatalog.cachedTokens(on: eth)
                let results = await pickerCatalog.search(rows, query: "USDC", excludedID: nil, held: [])
                precondition(!results.isEmpty)
            }
            let supported = networks
            for (label, destination) in [("swap", token), ("bridge", right)] {
                let review = OathSwapReview(source: left, destination: destination, atomic: "10000000000000000")
                let model = OathSwapQuoteModel()
                try await measure(label + ".lastKeyToQuote") {
                    await model.load(review, networks: networks, catalog: catalog, immediate: false)
                    guard case .available = model.phase(for: review) else { preconditionFailure("missing controlled route") }
                }
                try await measure(label + ".sharedRoute") {
                    async let a = catalog.route(for: review, networks: supported, refresh: true)
                    async let b = catalog.route(for: review, networks: supported, refresh: true)
                    let routes = try await (a, b)
                    precondition(routes.0 != nil && routes.1 != nil)
                }
            }
            for (label, payer, receiver) in [("nativeSwap", left, token), ("nativeBridge", left, right),
                                              ("tokenSwap", token, left), ("tokenBridge", token, right)] {
                let funds = OathSwapBudget(asset: "1000", native: "1000", usesNativeBalance: payer.isNative)
                var calls = 0, checks = 0
                try await measure("max." + label) {
                    let amount = try await OathSwapMaximum.quoted(source: payer, funds: funds) { candidate in
                        calls += 1
                        try await Task.sleep(for: .milliseconds(25))
                        func descriptor(_ asset: OathSwapAsset) -> [String: Any] {
                            ["address": asset.token.address, "chainId": asset.network.id, "decimals": asset.token.decimals]
                        }
                        let action: [String: Any] = ["fromChainId": payer.network.id, "toChainId": receiver.network.id,
                            "fromAddress": "fixture", "toAddress": "fixture", "fromAmount": candidate,
                            "fromToken": descriptor(payer), "toToken": descriptor(receiver)]
                        let estimate: [String: Any] = ["fromAmount": candidate, "toAmount": "90", "toAmountMin": "89"]
                        let input = try JSONSerialization.data(withJSONObject: ["action": action, "estimate": estimate, "tool": "fixture"])
                        return try JSONDecoder().decode(OathLiFiQuote.self, from: input)
                    } fundingFee: { _, _ in
                        checks += 1
                        try await Task.sleep(for: .milliseconds(15))
                        return "15"
                    }
                    precondition(amount == (payer.isNative ? "985" : "1000"))
                }
                samples[samples.index(before: samples.endIndex)]["candidateQuotes"] = calls
                samples[samples.index(before: samples.endIndex)]["candidateFeeChecks"] = checks
            }
            let burst = OathSwapQuoteModel()
            var pending: Task<Void, Never>?
            try await measure("typing.fourEdits") {
                for value in ["10","100","1000","10000"] {
                    pending?.cancel()
                    let edit = OathSwapReview(source: left, destination: right, atomic: value)
                    pending = Task { await burst.load(edit, networks: networks, catalog: catalog, immediate: false) }
                    if value != "10000" { try await Task.sleep(for: .milliseconds(75)) }
                }
                await pending?.value
            }
            try await measure("receipt.sharedStatus") {
                async let receipt = catalog.status(hash: "fixture", source: 1, destination: 56)
                async let history = catalog.status(hash: "fixture", source: 1, destination: 56)
                let values = try await (receipt, history)
                precondition(values.0.status == "PENDING" && values.1.status == "PENDING")
            }
            try await measure("receipt.warmStatus") {
                let status = try await catalog.status(hash: "fixture", source: 1, destination: 56)
                precondition(status.status == "PENDING")
            }
            shell.confirming = true
            shell.quoteDraft = .init(source: left, destination: right, atomic: "777")
            try await measure("receipt.hiddenEditorQuote") {
                if shell.quoteTask != nil, let hidden = shell.quoteDraft {
                    await OathSwapQuoteModel().load(hidden, networks: networks, catalog: catalog, immediate: true)
                }
            }
        }
        let output = try JSONSerialization.data(withJSONObject: samples)
        print(String(decoding: output, as: UTF8.self))
    }
}
