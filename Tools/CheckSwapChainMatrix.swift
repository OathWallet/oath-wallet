import CryptoKit
import Foundation
import OathAnkr
import OathDiagnostics

/// Host regressions plus paced, unsigned production requests. No wallet secrets,
/// approvals, signing, broadcast, or balance assertions are involved.
enum CheckSwapChainMatrix {
    static func resource(_ name: String) -> URL {
        URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(name)
    }
    static func registry() throws -> [UInt64: OathImportChain] {
        let rows = try JSONDecoder().decode([String: OathImportChain].self, from: Data(contentsOf: resource("SwapTestRegistry.json")))
        return Dictionary(uniqueKeysWithValues: rows.compactMap { key, chain in
            guard chain.isEnabled, chain.isEVM, let id = UInt64(key) else { return nil }
            return (id, chain)
        })
    }

    /// Refresh with python3 Tools/CheckSwapRoute.py --write-wallet-networks OathApp/Resources/SwapWalletNetworks.json
    static func writeWalletNetworks(to file: URL) async throws {
        struct Tools: Decodable {
            struct Edge: Decodable { let fromChainId, toChainId: UInt64 }
            struct Bridge: Decodable { let supportedChains: [Edge] }
            struct Exchange: Decodable { let supportedChains: [UInt64] }
            let bridges: [Bridge]
            let exchanges: [Exchange]
        }
        let gateway = LiFiGateway()
        func fetch<T: Decodable>(_ path: String) async throws -> T {
            var request = URLRequest(url: URL(string: LiFiGateway.origin.absoluteString + "/v1/" + path)!)
            try gateway.authorize(&request)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(T.self, from: data)
        }
        let chains: OathLiFiChains = try await fetch("chains?chainTypes=EVM,SVM,UTXO,MVM,TVM,STL")
        let tools: Tools = try await fetch("tools")
        let signableIDs = Set(EVMSendNetwork.allCases.filter { !$0.isTestnet }.map(\.chainID))
        let evm = try registry().filter { signableIDs.contains($0.key) }
        let networks = chains.supported(evm: evm)
        guard !chains.chains.hasMalformedRows, !networks.isEmpty, !tools.bridges.isEmpty, !tools.exchanges.isEmpty,
              OathUniswapDeployments.manifest != nil else { throw URLError(.cannotParseResponse) }
        let byID = Dictionary(uniqueKeysWithValues: networks.map { ($0.id, $0.chain) })
        let exchanges = Set(tools.exchanges.flatMap(\.supportedChains))
        let edges = Dictionary(grouping: tools.bridges.flatMap(\.supportedChains), by: \.fromChainId)
        let uniswap = OathUniswapDeployments.networks(evm: evm)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try OathImportChain.allCases.sorted { $0.id < $1.id }.map { chain in
            let network = networks.first { $0.chain == chain }
            let destinations = network.map { edges[$0.id, default: []].compactMap { byID[$0.toChainId] } } ?? []
            let swaps = chain.supportsTokens && (network.map { exchanges.contains($0.id) } == true || destinations.contains(chain))
            let uniswapSwap = uniswap.contains { network in
                network.chain == chain && OathUniswapDeployments.tokens(chain: network.id).contains { $0.usable && !network.isNative($0.address) }
            }
            let row = OathSwapChainCapability(chain: chain, liFiSwap: swaps, uniswapSwap: uniswapSwap,
                bridgeTo: Set(destinations).subtracting([chain]).sorted { $0.id < $1.id })
            return "  " + String(decoding: try encoder.encode(row), as: UTF8.self)
        }
        try ("[\n" + lines.joined(separator: ",\n") + "\n]\n").write(to: file, atomically: true, encoding: .utf8)
    }

    static func checkPrivateKeyNetworks() async throws {
        let evm = try registry()
        let catalog = OathLiFiCatalog(session: .shared, origin: OathSwapService.api, evm: evm,
            starterURL: resource("LiFiSwapDefaults.json"), additionalNetworks: OathUniswapDeployments.networks(evm: evm) + OathThorchainSwap.catalogNetworks,
            additionalTokens: { OathUniswapDeployments.tokens(chain: $0) + OathThorchainSwap.tokens(chain: $0) },
            canonical: { value, chain in chain.isEVM ? value.lowercased() : value })
        let networks = await catalog.cachedNetworks()
        let options = await catalog.options(for: networks)
        let rows = try JSONDecoder().decode([OathSwapChainCapability].self, from: Data(contentsOf: resource("SwapWalletNetworks.json")))
        precondition(rows.count == OathImportChain.allCases.count && Set(rows.map(\.chain)) == Set(OathImportChain.allCases))
        let enabled = Set(OathImportChain.enabledCases)
        let excluded: Set<OathImportChain> = [.aptos, .bitcoin, .bitcoincash, .chiliz, .dogecoin, .fantom, .iotex,
            .litecoin, .near, .polkadot, .story, .thorchain, .ton, .xrpl]
        let local = enabled.subtracting(excluded)
        precondition(Set(rows.filter { $0.liFiSwap || $0.uniswapSwap }.map(\.chain)) == local)
        precondition(Set(rows.filter(\.uniswapSwap).map(\.chain)) == Set(OathUniswapDeployments.networks(evm: evm).map(\.chain)))
        let shared: Set<OathImportChain> = [.ethereum, .avalanche, .base, .bnb, .bitcoin, .litecoin, .dogecoin,
                                            .bitcoincash, .solana, .tron, .xrpl, .thorchain]
        let sameChain = local.union([.thorchain])
        precondition(Set(networks.map(\.id)).count == networks.count)
        var sources = Set<OathImportChain>(), swaps = 0, bridges = 0
        func checkMax(_ source: OathSwapAsset, _ destination: OathSwapAsset) async throws {
            let accounts = OathSwapReview.Accounts(sender: owner(source.network.family), recipient: owner(destination.network.family))
            let preview = OathSwapReview(source: source, destination: destination, atomic: "1000", accounts: accounts)
            let verified = OathSwapReview(source: source, destination: destination, atomic: "950", accounts: accounts)
            precondition(!preview.allowsCheckout(usesMaximum: true, preparedAmount: nil))
            precondition(!preview.allowsCheckout(usesMaximum: true, preparedAmount: verified.atomic))
            let current = preview.adjustingMaximum(to: verified)
            precondition(!current.allowsCheckout(usesMaximum: true, preparedAmount: preview.atomic))
            precondition(current.allowsCheckout(usesMaximum: true, preparedAmount: verified.atomic))
            precondition(preview.allowsCheckout(usesMaximum: false, preparedAmount: nil))
            // Exercise the shared Max solver with actual catalog identities and
            // deliberately misleading gas hints. The fee changes on the first
            // requote. Only the final amount's own reviewed quote can win.
            let gas = source.network.nativeToken
            let native = OathLiFiRoutes.Token(chainId: source.network.id, address: gas.address, decimals: gas.decimals)
            let pay = OathLiFiRoutes.Token(chainId: source.network.id, address: source.token.address, decimals: source.token.decimals)
            let receive = OathLiFiRoutes.Token(chainId: destination.network.id, address: destination.token.address, decimals: destination.token.decimals)
            let budget = OathSwapBudget(asset: "1000", native: source.isNative ? "1000" : "50", usesNativeBalance: source.isNative)
            var checked = [String]()
            let maximum = try await OathSwapMaximum.quoted(source: source, funds: budget) { amount in
                precondition(!EVMSendAmount.less(amount, "900"), "Shrank a viable input below route minimum")
                return .init(tool: "fixture", action: .init(fromChainId: pay.chainId, toChainId: receive.chainId,
                    fromToken: pay, toToken: receive, fromAddress: accounts.sender, toAddress: accounts.recipient, fromAmount: amount),
                    estimate: .init(fromAmount: amount, toAmount: "100", toAmountMin: "99", approvalAddress: nil,
                                    feeCosts: nil, gasCosts: [.init(type: "SEND", amount: "999", limit: nil, token: native)]),
                    transactionRequest: nil, executionType: nil)
            } fundingFee: { amount, quote in
                precondition(quote.action.fromAmount == amount)
                checked.append(amount)
                return source.isNative && checked.count == 1 ? "40" : "50"
            }
            precondition(checked.last == maximum && maximum == (source.isNative ? "950" : "1000"))
            try budget.checkPayment(maximum, fee: "50", extras: ("0", "0"))
            sources.insert(source.network.chain)
            if current.isBridge { bridges += 1 } else { swaps += 1 }
        }
        for row in rows {
            let scope = OathSwapWalletScope.imported([row.chain])
            precondition(scope.showsSwap == sameChain.contains(row.chain))
            var draft = OathSwapDraft()
            options.apply(to: &draft, saved: nil, walletNetworks: [row.chain.id], scope: scope)
            if scope.showsSwap {
                precondition(draft.source?.network.chain == row.chain && draft.destination?.network.chain == row.chain &&
                    draft.source?.id != draft.destination?.id, "No usable offline pair on " + row.chain.id)
                try await checkMax(draft.source!, draft.destination!)
                try await checkMax(draft.destination!, draft.source!)
            } else { precondition(draft.source == nil && draft.destination == nil) }
            for other in enabled where other != row.chain {
                let pair = OathSwapWalletScope.imported([row.chain, other])
                precondition(pair.permits(from: row.chain, to: other) == (row.bridgeTo.contains(other) || (shared.contains(row.chain) && shared.contains(other))))
                precondition(!scope.permits(from: row.chain, to: other))
                if pair.permits(from: row.chain, to: other) {
                    guard let from = networks.first(where: { $0.chain == row.chain }),
                          let to = networks.first(where: { $0.chain == other }) else { preconditionFailure("Missing bridge network") }
                    try await checkMax(native(from), native(to))
                }
            }
        }
        precondition(sources == Set(rows.filter { $0.chain.isEnabled && ($0.liFiSwap || $0.uniswapSwap || !$0.bridgeTo.isEmpty) }.map(\.chain)).union(shared))
        print("Max budgets and confirmation gates passed on \(sources.count) sources, \(swaps) swap directions and \(bridges) bridge directions.")
        for choice in OathPrivateKeyChoice.all {
            let scope = OathSwapWalletScope.imported(Set(choice.networks))
            precondition(scope.showsSwap == (!sameChain.isDisjoint(with: choice.networks) || shared.intersection(choice.networks).count > 1))
        }
        precondition(!OathSwapWalletScope.imported([]).showsSwap)
        precondition(OathSwapWalletScope.imported([.bitcoin, .litecoin]).showsSwap)
        precondition(OathSwapWalletScope.imported([.bitcoin, .ethereum]).permits(from: .bitcoin, to: .ethereum))
        precondition(!OathSwapWalletScope.imported([.bitcoin, .taiko]).canPay(on: .bitcoin))
        precondition(OathSwapWalletScope.imported([.elysium, .arbitrum, .telos]).permits(from: .elysium, to: .telos))
        precondition(!OathSwapWalletScope.imported([.elysium, .telos]).permits(from: .elysium, to: .telos))
        precondition(OathSwapWalletScope.unrestricted.showsSwap)

        // A persisted or in-memory mnemonic pair must not leak into an imported-key wallet.
        let bitcoin = networks.first { $0.chain == .bitcoin }!, eth = networks.first { $0.chain == .ethereum }!
        var draft = OathSwapDraft()
        draft.source = native(eth); draft.destination = native(bitcoin); draft.automaticReceive = false
        let saved = OathSwapPair(draft)
        draft.input = "1"
        options.apply(to: &draft, saved: saved, walletNetworks: ["ethereum"], scope: .imported([.ethereum]))
        precondition(draft.source?.network.chain == .ethereum && draft.destination?.network.chain == .ethereum && draft.input.isEmpty)
        draft = OathSwapDraft()
        options.apply(to: &draft, saved: saved, walletNetworks: ["solana"], scope: .imported([.solana]))
        precondition(draft.source?.network.chain == .solana && draft.destination?.network.chain == .solana)
        draft = OathSwapDraft()
        options.apply(to: &draft, saved: saved, walletNetworks: ["ethereum", "bitcoin"])
        precondition(draft.source?.network.chain == .ethereum && draft.destination?.network.chain == .bitcoin)
        print("Private-key availability, direction, saved pairs and offline defaults passed for all \(enabled.count) enabled networks.")
    }
    static func owner(_ family: String) -> String {
        switch family {
        case "SVM": "FVen3X669xLzsi6N2V91DoiyzHzg1uAgqiT8jZ9nS96Z"
        case "UTXO": "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        case "TVM": "TBXSw8fM4jpQkGc6zZjsVABFpVN7UvXPdV"
        case "STL": "GDLVVGABQKYQVN6VJP7NHSLEA45A5YLS6PNKMIZFV4BBU2HXA5IRVHUR"
        case "MVM": "0x" + String(repeating: "1", count: 64)
        default: CheckSwapQuoteRecovery.owner
        }
    }
    static func native(_ network: OathSwapNetwork) -> OathSwapAsset {
        .init(network: network, token: network.nativeToken, walletReference: "native")
    }
    static func units(_ network: OathSwapNetwork) -> String {
        ["ETH": "0.01", "BTC": "0.001", "BNB": "0.05", "SOL": "0.2", "HYPE": "1", "AVAX": "2",
         "OKB": "1", "XLM": "200", "TRX": "400", "SUI": "20", "FLR": "3000", "POL": "500",
         "CELO": "500", "MON": "1000", "XPL": "200", "USDC": "20" ][network.nativeToken.symbol] ?? "20"
    }
    static func atomic(_ units: String, decimals: Int) -> String {
        let pieces = units.split(separator: ".").map(String.init)
        let fraction = pieces.count > 1 ? pieces[1] : ""
        return String((pieces[0] + fraction + String(repeating: "0", count: max(0, decimals - fraction.count)))
            .drop(while: { $0 == "0" }))
    }

    /// Every enabled chain exercises swaps, outgoing bridges and incoming bridges
    /// against failed replacements. These are controlled model tests, not a claim
    /// that a provider supports every chain or pair.
    @MainActor static func host() async throws {
        let evm = try registry()
        let base = CheckSwapRoute.asset(8453, .base, "native", "ETH")
        var count = 0
        for (index, chain) in OathImportChain.enabledCases.enumerated() {
            let id = evm.first { $0.value == chain }?.key ?? UInt64(9_900_000 + index)
            let source = CheckSwapRoute.asset(id, chain, "native", "TEST")
            let token = CheckSwapRoute.asset(id, chain, CheckSwapQuoteRecovery.router, "USD")
            let peer = chain == .base ? CheckSwapRoute.asset(56, .bnb, "native", "BNB") : base
            for (pay, receive) in [(source, token), (source, peer), (peer, source)] {
                let review = OathSwapReview(source: pay, destination: receive, atomic: "120",
                    accounts: .init(sender: CheckSwapQuoteRecovery.owner, recipient: CheckSwapQuoteRecovery.owner))
                let route = OathLiFiRoutes.Route(fromChainId: pay.network.id, toChainId: receive.network.id,
                    fromToken: .init(chainId: pay.network.id, address: pay.token.address, decimals: pay.token.decimals),
                    toToken: .init(chainId: receive.network.id, address: receive.token.address, decimals: receive.token.decimals),
                    fromAmount: "120", toAmount: "100", toAmountMin: "95", gasCostUSD: nil,
                    steps: [.init(toolDetails: .init(name: "fixture"), action: .init(fromChainId: pay.network.id, toChainId: receive.network.id))])
                for mode in ["quota", "offline", "server", "empty"] {
                    let config = URLSessionConfiguration.ephemeral
                    config.protocolClasses = [MatrixFailureFixture.self]
                    let catalog = OathLiFiCatalog(session: .init(configuration: config), origin: URL(string: "https://\(mode).example")!,
                        evm: evm, canonical: { value, _ in value })
                    var clock = ContinuousClock.now
                    let model = OathSwapQuoteModel(now: { clock })
                    precondition(model.accept(route, for: review, received: clock))
                    precondition(model.canOpenReview(for: review), "A fresh account-bound quote must open while funding is pending")
                    var indicative = review
                    indicative.accounts = nil
                    precondition(!model.canOpenReview(for: indicative))
                    let generation = model.generation
                    await model.load(review, networks: [pay.network, receive.network], catalog: catalog, immediate: true, forceRefresh: true)
                    precondition(model.allowsAuthorization(of: review, funded: true), "Background failure blocked fresh quote on \(chain.id)")
                    precondition(model.generation == generation && model.displayRoute(for: review)?.toAmount == "100")
                    precondition(!model.allowsAuthorization(of: review, funded: false), "Estimate bypassed funding")
                    let changed = OathSwapReview(source: pay, destination: receive, atomic: "121", accounts: review.accounts)
                    precondition(!model.canOpenReview(for: changed))
                    precondition(review.adjustingMaximum(to: changed).id == changed.id)
                    precondition(review.adjustingMaximum(to: indicative).id == review.id)
                    precondition(!model.allowsAuthorization(of: changed, funded: true), "Changed intent reused funding")
                    clock = clock.advanced(by: .seconds(31))
                    await model.load(review, networks: [pay.network, receive.network], catalog: catalog, immediate: true, forceRefresh: true)
                    precondition(!model.canOpenReview(for: review))
                    precondition(!model.allowsAuthorization(of: review, funded: true), "Expired quote survived failed refresh")
                    precondition(model.displayRoute(for: review) != nil, "Expired estimate disappeared")
                    count += 1
                }
                let identity = OathSwapFundingIdentity(id: review.id, wallet: "wallet", sender: "sender", recipient: "recipient",
                    quoteSender: "owner", pay: "200", native: "300")
                precondition(identity != .init(id: review.id, wallet: "wallet", sender: "sender", recipient: "recipient",
                    quoteSender: "owner", pay: "199", native: "300"))
                precondition(identity != .init(id: review.id, wallet: "other", sender: "sender", recipient: "recipient",
                    quoteSender: "owner", pay: "200", native: "300"))
            }
        }
        print("Passed \(count) background-failure cases across \(OathImportChain.enabledCases.count) app chains, swap/outgoing/incoming bridge, with expiry, funding and intent guards.")
    }

    /// This transport exercises the production gateway and native quote/calldata
    /// validators. Independent RPC bytecode/funding simulation is outside this
    /// unsigned quote matrix; the app still performs those checks before signing.
    actor UniswapReader {
        let identity = Curve25519.Signing.PrivateKey()
        func quote(_ intent: OathLiFiIntent, pinned: String?) async throws -> OathLiFiQuote {
            // v1 is covered by recorded calldata/factory tests; the live matrix
            // compares the normal API/on-chain provider path only.
            if pinned == "v1" { throw OathSwapFailure.noRoute }
            var payload: [String: Any] = [
                "chainId": intent.source.network.id,
                "tokenIn": OathUniswapQuote.nativeValue(intent.source) ? EVMPermissionRemoval.zero : intent.source.token.address,
                "tokenOut": OathUniswapQuote.nativeValue(intent.destination) ? EVMPermissionRemoval.zero : intent.destination.token.address,
                "decimalsIn": OathUniswapQuote.nativeValue(intent.source) ? 18 : intent.source.token.decimals,
                "decimalsOut": OathUniswapQuote.nativeValue(intent.destination) ? 18 : intent.destination.token.decimals,
                "amount": try OathUniswapQuote.wireAmount(intent.amount, asset: intent.source),
                "sender": intent.sender, "recipient": intent.recipient]
            if let pinned { payload["pinned"] = pinned }
            let body = try JSONSerialization.data(withJSONObject: payload)
            let timestamp = String(UInt64(Date.now.timeIntervalSince1970)), nonce = UUID().uuidString.lowercased()
            let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            let message = Data("oath-uniswap-v1\nPOST\n/quote\n\(timestamp)\n\(nonce)\n\(hash)".utf8)
            var request = URLRequest(url: URL(string: "https://oath-uniswap-swap.thuglifex.workers.dev/quote")!, timeoutInterval: 25)
            request.httpMethod = "POST"; request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(identity.publicKey.rawRepresentation.base64EncodedString(), forHTTPHeaderField: "x-oath-client")
            request.setValue(try identity.signature(for: message).base64EncodedString(), forHTTPHeaderField: "x-oath-signature")
            request.setValue(timestamp, forHTTPHeaderField: "x-oath-time")
            request.setValue(nonce, forHTTPHeaderField: "x-oath-nonce")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 404 { throw OathSwapFailure.noRoute }
            if status == 429 { throw OathSwapRouteIssue.rateLimited }
            guard status == 200 else { throw OathSwapRouteIssue.unavailable }
            struct Envelope: Decodable { let uniswap: OathUniswapQuote }
            let decoder = JSONDecoder()
            let metadata = try decoder.decode(Envelope.self, from: data).uniswap
            let result = try metadata.rebind(decoder.decode(OathLiFiQuote.self, from: data), intent: intent)
            try result.validate(intent.withMinimum(result.estimate.toAmountMin))
            return result
        }
    }

    /// Observe the editor's production quote model on the main actor. Funding is deliberately
    /// pending throughout so the observation also detects a reintroduced funding dependency.
    @MainActor private static func latency(_ review: OathSwapReview, networks: [OathSwapNetwork],
                                           catalog: OathLiFiCatalog, maximum: Bool) async throws -> [String: String] {
        let model = OathSwapQuoteModel()
        let start = ContinuousClock.now
        var finished = false
        let comparison = Task {
            await model.load(review, networks: networks, catalog: catalog, immediate: maximum)
            finished = true
        }
        defer { comparison.cancel() }
        while !finished && model.displayRoute(for: review)?.canPrepare != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        if model.displayRoute(for: review)?.canPrepare == true {
            precondition(model.canOpenReview(for: review), "Review lagged behind the first usable quote")
        }
        guard model.canOpenReview(for: review), let route = model.displayRoute(for: review) else {
            switch model.phase(for: review) {
            case .failed(let issue): throw issue
            case .multipleSteps: throw OathSwapRouteIssue.multipleSteps
            default: throw OathSwapRouteIssue.noRoute
            }
        }
        let elapsed = start.duration(to: .now).components
        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        precondition(!model.allowsAuthorization(of: review, funded: false))
        let quoteObserved = ContinuousClock.now
        let order = OathSwapCheckout(review)
        var actions: [String: String] = [:]
        for (mode, debit) in [("fixed", nil as String?), ("max", review.atomic as String?)] {
            let consent = OathSwapConsent(order: order, route: route, networks: networks, maximumDebit: debit,
                expiry: .now.advanced(by: model.remaining))
            actions[mode + "SheetAction"] = consent == nil ? "prepare_transfer" : "authorize"
        }
        let local = quoteObserved.duration(to: .now).components
        actions["quoteToSheetActionMs"] = String(format: "%.3f", Double(local.seconds) * 1000 + Double(local.attoseconds) / 1e15)
        await comparison.value
        return actions.merging(["outcome": "review_ready", "inputToReviewMs": String(format: "%.1f", ms),
                "steps": String(route.steps.count), "estimate": route.toAmount, "input": maximum ? "max" : "typed"]) { _, value in value }
    }

    static func live(output: String, measureLatency: Bool = false) async throws {
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["OATH_MATRIX_DIAGNOSTICS"] == "1" {
            OathDiagnostics.configure(file: folder.appendingPathComponent("diagnostics/outbox.json"),
                                      transport: MatrixDiagnosticTransport())
        }
        // Optional public, read-only test accounts. Their addresses never enter
        // the matrix output; no wallet credentials or signing are supported.
        let accounts: [String: String]
        if let file = ProcessInfo.processInfo.environment["OATH_MATRIX_PUBLIC_ACCOUNTS"] {
            accounts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        } else { accounts = [:] }
        func account(_ network: OathSwapNetwork) -> String {
            accounts[network.chain.id] ?? accounts[network.family] ?? owner(network.family)
        }
        let evm = try registry(), uniswap = UniswapReader()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 30
        let catalog = OathLiFiCatalog(session: .init(configuration: config), origin: OathSwapService.api, evm: evm,
            starterURL: resource("LiFiSwapDefaults.json"), additionalNetworks: OathUniswapDeployments.networks(evm: evm) + OathThorchainSwap.catalogNetworks,
            additionalTokens: { OathUniswapDeployments.tokens(chain: $0) + OathThorchainSwap.tokens(chain: $0) },
            uniswapQuote: { intent, pinned in try await uniswap.quote(intent, pinned: pinned) },
            canonical: { value, chain in chain.isEVM ? value.lowercased() : value })
        let networks = try await catalog.networks(refresh: true)
        guard let bnb = networks.first(where: { $0.chain == .bnb }), let base = networks.first(where: { $0.chain == .base }) else { throw OathSwapFailure.unsupported }
        let selected = ProcessInfo.processInfo.environment["OATH_MATRIX_FILTER"].map { Set($0.split(separator: ",").map(String.init)) }
        for chain in OathImportChain.enabledCases.sorted(by: { $0.id < $1.id }) {
            let network = networks.first { $0.chain == chain }
            for kind in ["swap", "outgoing", "incoming"] + (chain == .bitcoin && measureLatency ? ["to-ethereum"] : []) {
                let caseID = chain.id + "-" + kind
                if let selected, !selected.contains(caseID) { continue }
                var row = ["case": caseID, "chain": chain.id, "kind": kind, "checkedAt": ISO8601DateFormatter().string(from: .now)]
                let start = ContinuousClock.now
                if let network {
                    do {
                        let peer = kind == "to-ethereum" ? (networks.first { $0.chain == .ethereum } ?? bnb) : (chain == .bnb ? base : bnb)
                        var source = native(kind == "incoming" ? peer : network)
                        var destination = native(kind == "outgoing" || kind == "to-ethereum" ? peer : network)
                        if kind == "swap" {
                            guard chain.supportsTokens else {
                                row["outcome"] = "no_distinct_same_chain_asset"
                                try write(row, folder: folder); continue
                            }
                            let tokens: [OathSwapAsset]
                            if ProcessInfo.processInfo.environment["OATH_MATRIX_REFRESH_TOKENS"] == "1" {
                                tokens = try await catalog.tokens(on: network)
                                row["tokenCatalog"] = "live"
                            } else { tokens = await catalog.cachedTokens(on: network) }
                            let preference = ["USDC", "USDT", "DAI", "WETH", "WBNB", "WSOL"]
                            var candidates = tokens.filter { !$0.isNative }
                            if measureLatency {
                                // Use the contracts offered by the picker. Symbols can have many unrelated issuers.
                                let picks = await catalog.options(for: [network]).suggested[network.id] ?? []
                                let deployed = Set(OathUniswapDeployments.tokens(chain: network.id).map { network.addressKey($0.address) })
                                candidates = picks.isEmpty ? candidates.filter {
                                    $0.token.verificationStatus == "verified" || deployed.contains(network.addressKey($0.token.address))
                                } : picks
                            }
                            guard let token = candidates.min(by: {
                                (preference.firstIndex(of: $0.symbol) ?? 99) < (preference.firstIndex(of: $1.symbol) ?? 99)
                            }) else {
                                row["outcome"] = measureLatency && !tokens.isEmpty ? "no_verified_test_pair" : "no_catalog_pair"
                                try write(row, folder: folder); continue
                            }
                            destination = token; source = native(network)
                        }
                        let bitcoinMax = measureLatency && (kind == "outgoing" || kind == "to-ethereum") && chain == .bitcoin
                        let amount = bitcoinMax ? "38305" : atomic(units(source.network), decimals: source.token.decimals)
                        let intent = OathLiFiIntent(source: source, destination: destination, sender: account(source.network),
                            recipient: account(destination.network), amount: amount, minimum: "0")
                        if !accounts.isEmpty { row["accountFixture"] = "public_account_override" }
                        row["source"] = source.symbol; row["destination"] = destination.symbol
                        row["amount"] = amount
                        let review = OathSwapReview(source: source, destination: destination, atomic: amount,
                            accounts: .init(sender: intent.sender, recipient: intent.recipient))
                        if measureLatency {
                            let timings = try await latency(review, networks: networks, catalog: catalog, maximum: bitcoinMax)
                            row.merge(timings) { _, new in new }
                            try write(row, folder: folder)
                            try await Task.sleep(for: .seconds(2))
                            continue
                        }
                        guard let route = try await catalog.route(for: review, networks: networks) else { throw OathSwapFailure.noRoute }
                        row["estimate"] = route.toAmount; row["steps"] = String(route.steps.count)
                        if route.steps.count == 1 {
                            let quote = try await catalog.quoteForPreparation(intent, firstAvailable: true)
                            let terms = intent.withMinimum(quote.estimate.toAmountMin)
                            if quote.transactionRequest == nil {
                                try quote.validateRouteApproval(terms)
                                _ = try OathLiFiEVMTransaction.approvals(quote: quote, intent: terms)
                                row["preparation"] = "approval_terms"
                            } else {
                                try quote.validate(terms)
                                if source.network.family == "EVM" { _ = try OathLiFiEVMTransaction(quote: quote, intent: terms) }
                                if source.network.family == "SVM" { _ = try OathSolanaSwap.request(quote, sender: intent.sender) }
                                row["preparation"] = "unsigned_transaction"
                            }
                            row["payout"] = quote.estimate.toAmount; row["minimum"] = quote.estimate.toAmountMin
                            row["provider"] = quote.tool; row["outcome"] = "validated"
                            // Reopening preparation reuses this exact executable.
                            let reused = try await catalog.quoteForPreparation(intent, firstAvailable: true)
                            precondition(reused.action.fromAmount == amount && reused.action.toToken.chainId == destination.network.id)
                        } else {
                            let alternatives = await catalog.alternatives(for: review, after: route)
                            let legs = try await OathSwapRouteChoice.prepare([route] + alternatives) { candidate in
                                let built = try await CheckSwapQuoteRecovery.routeLegs(candidate, catalog: catalog,
                                    networks: networks, order: intent, rpc: nil)
                                guard let last = built.last else { throw OathSwapFailure.changed }
                                return (built, last.quote.estimate.toAmount)
                            }
                            row["outcome"] = "validated"; row["preparation"] = "unsigned_multistep"
                            row["steps"] = String(legs.count)
                            row["payout"] = legs.last?.quote.estimate.toAmount
                            row["provider"] = legs.map { $0.quote.tool }.joined(separator: ",")
                        }
                    } catch {
                        row["outcome"] = (error as? OathSwapRouteIssue).map { String(describing: $0) } ??
                            (error as? OathSwapFailure).map { String(describing: $0) } ?? "\((error as NSError).domain):\((error as NSError).code)"
                    }
                } else { row["outcome"] = "unsupported_by_configured_providers" }
                row["seconds"] = String(format: "%.2f", Double(start.duration(to: .now).components.attoseconds) / 1e18 + Double(start.duration(to: .now).components.seconds))
                try write(row, folder: folder)
                try await Task.sleep(for: .seconds(2))
            }
        }
    }
    static func write(_ row: [String: String], folder: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        try data.write(to: folder.appendingPathComponent(row["case"]! + ".json"))
        FileHandle.standardOutput.write(data + Data([10]))
    }
}

/// Opt-in local output only. Use the shared, already privacy-filtered event;
/// never inspect or print requests, headers, raw responses or wallet accounts.
private struct MatrixDiagnosticTransport: DiagnosticTransport {
    func upload(_ events: [DiagnosticEvent]) async throws {
        for event in events {
            let row = ["diagnostic": event.operation, "message": event.error.message,
                       "httpStatus": event.context["http_status"] ?? "",
                       "code": String(event.error.code)]
            let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            FileHandle.standardError.write(data + Data([10]))
        }
    }
}

private final class MatrixFailureFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let mode = request.url!.host!.components(separatedBy: ".")[0]
        if mode == "offline" { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let status = mode == "quota" ? 429 : mode == "server" ? 503 : 200
        let data = Data((mode == "empty" ? "{\"chains\":[]}" : "{\"code\":1005}").utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Retry-After": "120"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
