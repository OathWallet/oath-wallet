import Foundation
import OathAnkr

/// Opt-in mainnet reads with public fixtures. No wallet, approval, signature, or broadcast.
enum CheckThorchainLive {
    // Reuse only public market data for a short batch. Quotes always go to THORNode.
    private actor Reads: AnkrTransport {
        let http = AnkrHTTPTransport()
        var recent: [String: (ContinuousClock.Instant, Data)] = [:]
        var quoteStatus: Int?
        func reset() { quoteStatus = nil }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard request.httpMethod == "GET", let url = request.url, url.host == ThorchainClient.node.host,
                  ["inbound_addresses", "pools", "mimir", "asgard", "swap"].contains(url.lastPathComponent)
            else { throw OathSwapFailure.unsupported }
            let key = url.lastPathComponent
            if let (until, data) = recent[key], until > .now { return (data, 200) }
            let (data, status) = try await http.sendPreservingTransportError(request)
            if key == "swap" { quoteStatus = status }
            else if status == 200 { recent[key] = (.now.advanced(by: .seconds(25)), data) }
            return (data, status)
        }
    }

    private struct Sample {
        let asset: OathSwapAsset
        let name, address, amount: String
    }

    private static func samples(_ markets: ThorchainClient.SwapMarkets) throws -> [Sample] {
        let addresses = [
            // Synthetic ordinary account. A module address cannot receive swap payouts.
            "THOR": try ThorchainSendCrypto.address(publicKey: Data([2] + Array(repeating: UInt8(42), count: 32)), network: .mainnet),
            "BCH": "bitcoincash:qpm2qsznhks23z7629mms6s4cwef74vcwvy22gdx6a",
            "DOGE": "D8z3RyEpZPDMp1EJ929tHc8Rf3K9go1YYo",
            "LTC": "ltc1q6zvz3d5tnaqd6exg4vljvtn8lcg4qfqsu4cc4h",
            "SOL": "3qbR1eZRqXUWroWKKYhbDmR3FfqTHfqSU8zZSxtANzYh",
            "XRP": "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh",
            "BTC": "1BoatSLRHtKNngkdXEeobR76b53LETtpyT",
            "TRON": "TJRabPrwbZy45sbavfcjinPJC18kjpRTv8"
        ]
        var result: [Sample] = []
        for network in OathThorchainSwap.catalogNetworks {
            let tokens = [network.nativeToken] + OathThorchainSwap.tokens(chain: network.id).filter { !network.isNative($0.address) }
            for token in tokens {
                let asset = OathSwapAsset(network: network, token: token, walletReference: network.isNative(token.address) ? "native" : token.address)
                guard let identity = OathThorchainSwap.Asset(asset) else { throw OathSwapFailure.unsupported }
                let name = identity.chain + "." + token.symbol
                let address = network.chain.isEVM ? "0x86d526d6624abc0178cf7296cd538ecc080a95f1" : addresses[identity.chain]
                guard let address, identity.acceptsRecipient(address) else { throw OathSwapFailure.unsupported }
                let rows = markets.pools.array ?? []
                let units: UInt64
                if name == "THOR.RUNE" { units = 20_000_000_000 }
                else {
                    guard let pool = rows.first(where: { $0["asset"].string?.components(separatedBy: "-").first == name }),
                          pool["status"].string == "Available", pool["trading_halted"] == .bool(false) else {
                        print("Unavailable", name)
                        continue
                    }
                    guard let price = pool["asset_tor_price"].string.flatMap(UInt64.init), price > 0 else { throw OathSwapFailure.noRoute }
                    // Roughly $100, in THORNode's 8-decimal units.
                    units = 1_000_000_000_000_000_000 / price
                }
                let amount = try OathSwapBudget.scale(String(units), from: 8, to: token.decimals)
                result.append(.init(asset: asset, name: name, address: address, amount: amount))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    static func run(filter: Set<String>) async throws {
        let reads = Reads(), client = ThorchainClient(transport: reads)
        let assets = try samples(try await client.swapMarkets())
        guard let rune = assets.first(where: { $0.name == "THOR.RUNE" }), assets.count > 1 else { throw OathSwapFailure.noRoute }
        let others = assets.filter { $0.name != rune.name }
        let pairs = others.flatMap { [($0, rune), (rune, $0)] } +
            others.flatMap { a in others.filter { $0.name != a.name }.map { (a, $0) } }
        var passed = 0, failed = 0
        for (source, target) in pairs {
            let route = source.name + ">" + target.name
            if !filter.isEmpty && !filter.contains(route) { continue }
            await reads.reset()
            let order = OathLiFiIntent(source: source.asset, destination: target.asset, sender: source.address,
                                       recipient: target.address, amount: source.amount, minimum: "0")
            var stage = "quote"
            do {
                let quote = try await OathThorchainSwap.quote(order, client: client)
                stage = "validate"
                let bound = order.withMinimum(quote.estimate.toAmountMin)
                try quote.validate(bound)
                guard let proof = quote.thorchain, let tx = quote.transactionRequest, quote.estimate.toAmountMin != "0"
                else { throw OathSwapFailure.changed }
                if proof.isEVM {
                    stage = "deposit"
                    let calls = try OathLiFiEVMTransaction(quote: quote, intent: bound)
                    guard let deposit = ThorchainEVMDeposit(calls.swap), deposit.amount == order.amount,
                          deposit.memoText == proof.memo, deposit.reference == source.asset.walletReference,
                          (calls.allowance == nil) == source.asset.isNative else { throw OathSwapFailure.changed }
                } else {
                    guard tx.data == proof.memo, tx.to == proof.vault, quote.estimate.approvalAddress == nil else { throw OathSwapFailure.changed }
                }
                stage = "revalidate"
                try await proof.revalidate(bound, client: client)
                print("PASS", route)
                passed += 1
            } catch {
                try Task.checkCancellation()
                print("FAIL", route, stage, await reads.quoteStatus ?? 0, String(describing: type(of: error)), (error as? OathSwapFailure).map { String(describing: $0) } ?? "-")
                failed += 1
            }
        }
        print("THORChain unsigned live checks", passed, "passed,", failed, "failed")
        guard failed == 0, passed > 0, filter.isEmpty || passed == filter.count else { throw OathSwapFailure.noRoute }
    }
}
