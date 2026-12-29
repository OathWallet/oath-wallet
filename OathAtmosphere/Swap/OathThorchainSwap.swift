import Foundation
import OathAnkr
import OathDiagnostics

/// The offline signer supplies local markets and a quote. Only the live client
/// performs network I/O and enforces THORNode's request pacing.
protocol OathThorchainQuoteSource: Sendable {
    func swapMarkets() async throws -> ThorchainClient.SwapMarkets
    func nativeSwapQuote(from: ThorchainSwapAsset, to: ThorchainSwapAsset, amount: String, recipient: String) async throws -> SolanaJSON
}

extension ThorchainClient: OathThorchainQuoteSource {}

/// Direct THORNode route. No provider can supply calldata, a spender or a new wallet asset.
struct OathThorchainSwap: Sendable {
    static let tool = "oath-thorchain"
    private static let routers: [String: String] = [
        "ETH": "0xd37bbe5744d730a1d98d8dc97c42f0ca46ad7146",
        "BSC": "0xb30ec53f98ff5947ede720d32ac2da7e52a5f56b",
        "AVAX": "0x00dc6100103bc402d490aee3f9a5560cbd91f1d4",
        "BASE": "0x00dc6100103bc402d490aee3f9a5560cbd91f1d4"
    ]

    // Local routing identities only. Never use these as provider or signing chain IDs.
    static let networks: [OathSwapNetwork] = {
        func network(_ id: UInt64, _ chain: OathImportChain, _ family: String, _ symbol: String, _ name: String, _ decimals: Int = 8) -> OathSwapNetwork {
            .init(id: id, chain: chain, family: family, nativeToken: .init(chainId: id, address: "native",
                symbol: symbol, name: name, decimals: decimals, logoURI: nil, verificationStatus: nil))
        }
        return [
            network(8_800_000_000_000_001, .bitcoincash, "UTXO_LOCAL", "BCH", "Bitcoin Cash"),
            network(8_800_000_000_000_002, .litecoin, "UTXO_LOCAL", "LTC", "Litecoin"),
            network(8_800_000_000_000_003, .dogecoin, "UTXO_LOCAL", "DOGE", "Dogecoin"),
            network(8_800_000_000_000_004, .xrpl, "XRPL", "XRP", "XRP Ledger", 6),
            network(8_800_000_000_000_005, .thorchain, "THOR", "RUNE", "THORChain")
        ].filter { $0.chain.isEnabled }
    }()

    // Independent of LI.FI availability. Prefer richer provider metadata where available.
    static let catalogNetworks: [OathSwapNetwork] = {
        func network(_ id: UInt64, _ chain: OathImportChain, _ family: String, _ address: String, _ symbol: String, _ decimals: Int) -> OathSwapNetwork {
            .init(id: id, chain: chain, family: family, nativeToken: .init(chainId: id, address: address,
                symbol: symbol, name: chain.name, decimals: decimals, logoURI: nil, verificationStatus: nil))
        }
        return networks + [
            network(1, .ethereum, "EVM", EVMPermissionRemoval.zero, "ETH", 18),
            network(56, .bnb, "EVM", EVMPermissionRemoval.zero, "BNB", 18),
            network(43114, .avalanche, "EVM", EVMPermissionRemoval.zero, "AVAX", 18),
            network(8453, .base, "EVM", EVMPermissionRemoval.zero, "ETH", 18),
            network(20_000_000_000_001, .bitcoin, "UTXO", "bitcoin", "BTC", 8),
            network(1_151_111_081_099_710, .solana, "SVM", "11111111111111111111111111111111", "SOL", 9),
            network(728_126_428, .tron, "TVM", "T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb", "TRX", 6)
        ].filter { $0.chain.isEnabled }
    }()

    static func local(_ network: OathSwapNetwork) -> Bool {
        networks.contains { $0.id == network.id }
    }

    static func tokens(chain: UInt64) -> [OathLiFiToken] {
        func token(_ reference: String, _ symbol: String, _ decimals: Int) -> OathLiFiToken {
            .init(chainId: chain, address: reference, symbol: symbol, name: symbol, decimals: decimals,
                  logoURI: nil, verificationStatus: nil)
        }
        // Pinned wallet metadata keeps pool tokens discoverable independently
        // of other providers. Availability still requires a fresh pool match.
        switch chain {
        case 1:
            return [
                token("0x7fc66500c84a76ad7e9c93437bfc5ac33e2ddae9", "AAVE", 18),
                token("0x6b175474e89094c44da98b954eedeac495271d0f", "DAI", 18),
                token("0x056fd409e1d7a124bd7017459dfea2f387b6d5cd", "GUSD", 2),
                token("0x5f98805a4e8be255a32880fdec7f6728c6568ba0", "LUSD", 18),
                token("0x108a850856db3f85d0269a2693d896b394c80325", "TGT", 18),
                token("0xa5f2211b9b8170f694421f2046281775e8468044", "THOR", 18),
                token("0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", "USDC", 6),
                token("0x8e870d67f660d95d5be530380d0ec0bd388289e1", "USDP", 18),
                token("0xdac17f958d2ee523a2206206994597c13d831ec7", "USDT", 6),
                token("0x2260fac5e5542a773aa44fbcfedf7c193bc2c599", "WBTC", 8),
                token("0x69fa0fee221ad11012bab0fdb45d444d3d2ce71c", "XRUNE", 18),
                token("0xce682c89c63d2850cb2ca898e44d6c7c30d897a6", "YUM", 18)
            ]
        case 56:
            return [
                token("0x7130d2a12b9bcbfae4f2634d864a1ee1ce3ead9c", "BTCB", 18),
                token("0xe9e7cea3dedca5984780bafc599bd69add087d56", "BUSD", 18),
                token("0x2170ed0880ac9a755fd29b2688956bd959f933f8", "ETH", 18),
                token("0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d", "USDC", 18),
                token("0x55d398326f99059ff775485246999027b3197955", "USDT", 18)
            ]
        case 8453:
            return [
                token("0x833589fcd6edb6e08f4c7c32d4f71b54bda02913", "USDC", 6),
                token("0xacfe6019ed1a7dc6f7b508c02d1b04ec88cc21bf", "VVV", 18)
            ]
        case 43114:
            return [
                token("0xb97ef9ef8734c71904d8002f8b6bc66dd9c48a6e", "USDC", 6),
                token("0x9702230a8ea53601f5cd2dc00fdbc13d4df4a8c7", "USDT", 6)
            ]
        case 728_126_428: return [token("TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t", "USDT", 6)]
        default: break
        }
        guard let network = networks.first(where: { $0.id == chain }) else { return [] }
        return [network.nativeToken] + (network.chain == .thorchain ? [token("tcy", "TCY", 8), token("x/ruji", "RUJI", 8)] : [])
    }

    // Only the wallet's existing mainnet identities with a destination credit verifier.
    struct Asset: Sendable, Equatable {
        let chain: String
        let reference: String
        let decimals: Int

        init?(network: String, id: UInt64, reference: String, decimals: Int) {
            let nativeDecimals: Int
            switch (network, id) {
            case ("ethereum", 1): chain = "ETH"; nativeDecimals = 18
            case ("avalanche", 43114): chain = "AVAX"; nativeDecimals = 18
            case ("bnb", 56): chain = "BSC"; nativeDecimals = 18
            case ("base", 8453): chain = "BASE"; nativeDecimals = 18
            case ("bitcoin", 20_000_000_000_001): chain = "BTC"; nativeDecimals = 8
            case ("solana", 1_151_111_081_099_710): chain = "SOL"; nativeDecimals = 9
            case ("tron", 728_126_428): chain = "TRON"; nativeDecimals = 6
            case ("bitcoincash", 8_800_000_000_000_001): chain = "BCH"; nativeDecimals = 8
            case ("litecoin", 8_800_000_000_000_002): chain = "LTC"; nativeDecimals = 8
            case ("dogecoin", 8_800_000_000_000_003): chain = "DOGE"; nativeDecimals = 8
            case ("xrpl", 8_800_000_000_000_004): chain = "XRP"; nativeDecimals = 6
            case ("thorchain", 8_800_000_000_000_005): chain = "THOR"; nativeDecimals = 8
            default: return nil
            }
            if reference == "native" {
                guard decimals == nativeDecimals else { return nil }
            } else if chain == "THOR" || chain == "TRON" {
                guard tokens(chain: id).contains(where: { $0.address == reference && $0.decimals == decimals }) else { return nil }
            } else {
                guard routers[chain] != nil, AnkrQuantity.address(reference), reference != EVMPermissionRemoval.zero,
                      (0...18).contains(decimals) else { return nil }
            }
            self.reference = routers[chain] != nil ? reference.lowercased() : reference
            self.decimals = decimals
        }

        init?(_ value: OathSwapAsset) {
            let network = value.network
            guard network.chain.isEnabled, value.token.chainId == network.id, value.isNative == (value.walletReference == "native"),
                  value.isNative || network.addressKey(value.token.address) == network.addressKey(value.walletReference),
                  !network.chain.isEVM || (network.family == "EVM" && network.nativeToken.address == EVMPermissionRemoval.zero) else { return nil }
            self.init(network: network.chain.id, id: network.id, reference: value.walletReference, decimals: value.token.decimals)
        }

        var utxo: Bool { ["BTC", "BCH", "DOGE", "LTC"].contains(chain) }

        func address(_ value: String) -> String {
            if routers[chain] != nil { return value.lowercased() }
            if chain == "BCH", value.hasPrefix("bitcoincash:") { return String(value.dropFirst(12)) }
            return value
        }

        func acceptsRecipient(_ address: String) -> Bool {
            if routers[chain] != nil { return AnkrQuantity.address(address) && address != EVMPermissionRemoval.zero }
            if chain == "SOL" { return SolanaIdentity.isAddress(address) }
            if chain == "TRON" { return address.hasPrefix("T") && (try? TronIdentity.address(address)) == address }
            if chain == "THOR" { return (try? ThorchainIdentity.address(address)) == address }
            if chain == "XRP" { return (try? XrplIdentity.address(address)) == address }
            if chain == "BCH" { return self.address(address).hasPrefix("q") || self.address(address).hasPrefix("p") }
            if chain == "LTC" { return ["ltc1", "L", "M", "3"].contains(where: address.hasPrefix) }
            if chain == "DOGE" { return address.hasPrefix("D") || address.hasPrefix("A") }
            // Bitcoin recipients come from the wallet's mainnet accounts.
            return chain == "BTC" && (address.hasPrefix("bc1") || address.hasPrefix("1") || address.hasPrefix("3"))
        }

        func matches(_ asset: ThorchainSwapAsset) -> Bool {
            asset.id.hasPrefix(chain + ".") && reference == asset.reference
        }

        func pool(in markets: ThorchainClient.SwapMarkets) throws -> ThorchainSwapAsset {
            if chain == "THOR", reference == "native", let rune = ThorchainSwapAsset("THOR.RUNE") { return rune }
            // THORNode omits decimals for both 8-decimal WBTC and 18-decimal
            // ERC-20s. Resolve omissions by exact wallet contract, never ticker.
            let id = ThorchainSwapAsset.evmChains.first { $0.value == chain }?.key
            let known = id.flatMap { network in tokens(chain: network).first { $0.address == reference } }
            guard known == nil || known?.decimals == decimals else { throw OathSwapFailure.noRoute }
            let rows = (markets.pools.array ?? []).compactMap { row -> ThorchainSwapAsset? in
                guard let key = row["asset"].string, let asset = ThorchainSwapAsset(key), matches(asset),
                      row["status"].string == "Available", row["trading_halted"] == .bool(false),
                      reference == "native" || (row["decimals"].isNull ? known?.decimals == decimals : row["decimals"].integer == UInt64(decimals))
                else { return nil }
                return asset
            }
            guard rows.count == 1 else { throw OathSwapFailure.noRoute }
            return rows[0]
        }
    }

    static func supports(_ source: OathSwapAsset, _ destination: OathSwapAsset) -> Bool {
        guard let pay = Asset(source), let receive = Asset(destination) else { return false }
        return pay != receive && source.id != destination.id
    }

    private let pay, receive: ThorchainSwapAsset
    let vault: String
    let satsPerByte: Int64?
    var isEVM: Bool { !router.isEmpty }
    var memo: String { quoted.memo.rawValue }
    private let router, amount, sender: String
    private let quoted: ThorchainSwapQuote
    private let deadline: UInt64
    private let received: ContinuousClock.Instant

    private static func inbound(_ asset: Asset, _ markets: ThorchainClient.SwapMarkets) throws -> SolanaJSON {
        let chain = asset.chain
        let rows = markets.inbounds.array?.filter { $0["chain"].string == chain } ?? []
        guard chain == "THOR" || (rows.count == 1 && rows[0]["halted"] == .bool(false) &&
              rows[0]["global_trading_paused"] == .bool(false) && rows[0]["chain_trading_paused"] == .bool(false) &&
              (rows[0]["new_swaps_paused"].isNull || rows[0]["new_swaps_paused"] == .bool(false))),
              markets.mimir["HALTTRADING"].integer == 0, markets.mimir["HALTSIGNING"].integer == 0 else {
            throw OathSwapFailure.noRoute
        }
        for key in ["HALTNEWSWAPS", "HALT" + chain + "NEWSWAPS", "HALTCHAINGLOBAL", "HALTTHORCHAIN", "HALT" + chain + "CHAIN", "HALT" + chain + "TRADING",
                    "HALTSIGNING" + chain, "HALT" + chain + "SIGNING", "HALTOUTBOUND", "HALTOUTBOUND" + chain] {
            let value = markets.mimir[key]
            guard value.isNull || value.integer == 0 else { throw OathSwapFailure.noRoute }
        }
        return chain == "THOR" ? .null : rows[0]
    }

    private static func verifyVault(_ address: String, router: String, source: Asset, markets: ThorchainClient.SwapMarkets) throws {
        let chain = source.chain
        if chain == "THOR" { return } // MsgDeposit has no external vault or router.
        guard source.acceptsRecipient(address), router == (routers[chain] ?? ""),
              markets.vaults.array?.contains(where: { row in
                  row["type"].string == "AsgardVault" && row["status"].string == "ActiveVault" &&
                  row["addresses"].array?.contains { $0["chain"].string == chain && $0["address"].string.map(source.address) == address } == true &&
                  (router.isEmpty || row["routers"].array?.contains { $0["chain"].string == chain && $0["router"].string?.lowercased() == router } == true)
              }) == true else { throw OathSwapFailure.changed }
    }

    static func quote(_ intent: OathLiFiIntent, client: any OathThorchainQuoteSource = ThorchainClient()) async throws -> OathLiFiQuote {
        try await OathDiagnostics.withChain("thorchain") {
            try await OathDiagnostics.$operationID.withValue(UUID()) {
                try await build(intent, client: client)
            }
        }
    }

    private static func build(_ intent: OathLiFiIntent, client: any OathThorchainQuoteSource) async throws -> OathLiFiQuote {
        guard supports(intent.source, intent.destination), let source = Asset(intent.source), let destination = Asset(intent.destination),
              source.acceptsRecipient(intent.sender),
              intent.recipient.utf8.count <= 128, destination.acceptsRecipient(intent.recipient),
              destination.address(intent.recipient).utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              }) else { throw OathSwapFailure.noRoute }
        let units = try OathSwapBudget.scale(intent.amount, from: source.decimals, to: 8)
        guard units != "0" else { throw OathSwapFailure.noRoute }
        let markets = try await client.swapMarkets()
        let inbound = try Self.inbound(source, markets)
        _ = try Self.inbound(destination, markets)
        let pay = try source.pool(in: markets), receive = try destination.pool(in: markets)
        let router = routers[source.chain] ?? ""
        let recipient = destination.chain == "BCH" ? destination.address(intent.recipient) : intent.recipient
        let response = try await client.nativeSwapQuote(from: pay, to: receive, amount: units, recipient: recipient)
        guard !response.isNull else { throw OathSwapFailure.noRoute }
        let poolAssets = markets.pools.array?.compactMap { $0["asset"].string } ?? []
        let internalDeposit = source.chain == "THOR"
        let vault = internalDeposit ? ThorchainSendCrypto.asgardAddress(network: .mainnet) : source.address(response["inbound_address"].string ?? "")
        guard internalDeposit || inbound["address"].string.map(source.address) == vault,
              (response["router"].string?.lowercased() ?? "") == router,
              (inbound["router"].string?.lowercased() ?? "") == router,
              let raw = response["memo"].string, raw.split(separator: ":", omittingEmptySubsequences: false).count == 4,
              let memo = ThorchainSwapMemo(raw, poolAssets: poolAssets),
              memo.asset == receive.id, memo.destination == recipient, raw.utf8.count <= (source.utxo ? 80 : 128), memo.affiliate == nil,
              memo.interval == nil, memo.quantity == nil, memo.minimum != "0" else { throw OathSwapFailure.changed }
        try verifyVault(vault, router: router, source: source, markets: markets)
        let decoded = try ThorchainSwapQuote.decode(response, memo: memo, input: units,
            poolAssets: poolAssets)
        let minimum = try OathSwapBudget.scale(EVMSendAmount.multiply(decoded.expectedOutput, "9950"), from: 4, to: 0)
        guard !EVMSendAmount.less(memo.minimum, minimum), decoded.affiliateFee == "0",
              let dust = internalDeposit ? "0" : inbound["dust_threshold"].string,
              let recommended = response["recommended_min_amount_in"].string ?? (internalDeposit ? "0" : nil),
              !EVMSendAmount.less(units, try EVMSendAmount.checked(recommended)) else { throw OathSwapFailure.noRoute }
        if intent.source.isNative, !EVMSendAmount.less(try EVMSendAmount.checked(dust), units) {
            throw OathSwapFailure.noRoute
        }

        // Router timeout is independent of the much shorter quote lifetime checked before signing.
        let rate = response["recommended_gas_rate"].string.flatMap(Int64.init)
        if source.utxo {
            guard response["gas_rate_units"].string == "satsperbyte", let rate, (1...1_000_000).contains(rate) else {
                throw OathSwapFailure.noRoute
            }
        }
        let proof = Self(pay: pay, receive: receive, vault: vault, satsPerByte: source.utxo ? rate : nil, router: router,
                         amount: intent.amount, sender: intent.sender, quoted: decoded,
                         deadline: UInt64(Date.now.timeIntervalSince1970) + 4200, received: .now)
        return try proof.executable(intent, response: response)
    }

    private func calldata(_ intent: OathLiFiIntent) throws -> String {
        func word(_ digits: String) throws -> String {
            guard digits.count <= 64, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw OathSwapFailure.changed }
            return String(repeating: "0", count: 64 - digits.count) + digits.lowercased()
        }
        let token = intent.source.isNative ? EVMPermissionRemoval.zero : pay.reference
        let memo = quoted.memo.rawValue.utf8.map { String(format: "%02x", $0) }.joined()
        let amount = try EVMSendAmount.hex(intent.amount)
        // depositWithExpiry(address,address,uint256,string,uint256)
        let fields = [String(vault.dropFirst(2)), String(token.dropFirst(2)), String(amount.dropFirst(2)),
                      "a0", String(deadline, radix: 16), String(memo.count / 2, radix: 16)]
        return "0x44bc937b" + (try fields.map(word).joined()) + memo + String(repeating: "0", count: (64 - memo.count % 64) % 64)
    }

    private func executable(_ intent: OathLiFiIntent, response: SolanaJSON) throws -> OathLiFiQuote {
        func token(_ asset: OathSwapAsset) -> OathLiFiRoutes.Token {
            .init(chainId: asset.network.id, address: asset.token.address, decimals: asset.token.decimals, priceUSD: asset.token.priceUSD)
        }
        let decimals = intent.destination.token.decimals
        let output = try OathSwapBudget.scale(quoted.expectedOutput, from: 8, to: decimals)
        let minimum = try OathSwapBudget.scale(quoted.memo.minimum, from: 8, to: decimals)
        guard minimum != "0" else { throw OathSwapFailure.noRoute }
        var gasPrice: String?
        if isEVM {
            guard let gas = response["recommended_gas_rate"].string,
                  let unit = response["gas_rate_units"].string?.lowercased(),
                  let factor = ["mwei": "1000000", "gwei": "1000000000", "navax": "1000000000"][unit],
                  let rate = UInt64(gas), rate > 0 else { throw OathSwapFailure.noRoute }
            gasPrice = try EVMSendAmount.multiply(gas, factor)
        }
        let action = OathLiFiQuote.Action(fromChainId: intent.source.network.id, toChainId: intent.destination.network.id,
            fromToken: token(intent.source), toToken: token(intent.destination), fromAddress: intent.sender,
            toAddress: intent.recipient, fromAmount: intent.amount)
        var estimate = OathLiFiQuote.Estimate(fromAmount: intent.amount, toAmount: output, toAmountMin: minimum,
            approvalAddress: !isEVM || intent.source.isNative ? nil : router, feeCosts: nil, gasCosts: nil)
        if let seconds = quoted.totalSeconds { estimate.executionDuration = OathLiFiDuration(seconds: Double(seconds)) }
        // Only a fee hint for unsigned review. The existing wallet preflight simulates the actual transaction.
        let tx = OathLiFiQuote.Transaction(from: intent.sender, to: isEVM ? router : vault, value: !isEVM || intent.source.isNative ? intent.amount : "0",
            chainId: intent.source.network.id, data: isEVM ? try calldata(intent) : memo,
            gasLimit: isEVM ? (intent.source.isNative ? "120000" : "220000") : nil, gasPrice: gasPrice)
        var result = OathLiFiQuote(tool: Self.tool, action: action, estimate: estimate, transactionRequest: tx, executionType: "transaction")
        result.thorchain = self
        try result.validate(intent.withMinimum(minimum))
        guard !EVMSendAmount.less(minimum, intent.minimum) else { throw OathSwapFailure.changed }
        return result
    }

    private var isFresh: Bool {
        received.duration(to: .now) < .seconds(600) && quoted.expires.timeIntervalSinceNow > 30
    }

    func validate(_ quote: OathLiFiQuote, intent: OathLiFiIntent) throws {
        guard let source = Asset(intent.source), let destination = Asset(intent.destination),
              intent.amount == amount, intent.sender == sender, source.matches(pay), destination.matches(receive), quoted.memo.destination == (destination.chain == "BCH" ? destination.address(intent.recipient) : intent.recipient),
              try OathSwapBudget.scale(intent.amount, from: source.decimals, to: 8) == quoted.input,
              quote.estimate.toAmount == (try OathSwapBudget.scale(quoted.expectedOutput, from: 8, to: destination.decimals)),
              quote.estimate.toAmountMin == (try OathSwapBudget.scale(quoted.memo.minimum, from: 8, to: destination.decimals)),
              quote.tool == Self.tool, quote.uniswap == nil, isFresh,
              let tx = quote.transactionRequest, tx.data == (isEVM ? try calldata(intent) : memo),
              tx.chainId == intent.source.network.id, tx.from == intent.sender, tx.to == (isEVM ? router : vault),
              tx.value == (!isEVM || intent.source.isNative ? intent.amount : "0"),
              quote.estimate.approvalAddress == (!isEVM || intent.source.isNative ? nil : router)
        else { throw OathSwapFailure.changed }
    }

    func revalidate(_ intent: OathLiFiIntent, client: ThorchainClient = .init()) async throws {
        let markets = try await client.swapMarkets()
        guard isFresh, intent.amount == amount, intent.sender == sender,
              let source = Asset(intent.source), let destination = Asset(intent.destination),
              quoted.memo.destination == (destination.chain == "BCH" ? destination.address(intent.recipient) : intent.recipient),
              try source.pool(in: markets) == pay, try destination.pool(in: markets) == receive,
              ThorchainSwapMemo(quoted.memo.rawValue, poolAssets: markets.pools.array?.compactMap { $0["asset"].string } ?? []) == quoted.memo
        else { throw OathSwapFailure.changed }
        let inbound = try Self.inbound(source, markets)
        guard (inbound["router"].string?.lowercased() ?? "") == router, source.chain == "THOR" || inbound["address"].string.map(source.address) == vault
        else { throw OathSwapFailure.changed }
        _ = try Self.inbound(destination, markets)
        try Self.verifyVault(vault, router: router, source: source, markets: markets)
    }
}

extension OathThorchainSwap {
    struct Delivery: Equatable, Sendable {
        let hash, amount: String
        let refund: Bool
    }

    // An observed outbound identifies the receipt to verify. The receiving ledger
    // must independently confirm the credit before the order can settle.
    static func delivery(_ status: SolanaJSON, hash: String, pay: Asset, receive: Asset,
                         sender: String, recipient: String, input: String) throws -> Delivery? {
        let inbound = status["tx"], stages = status["stages"]
        guard status["error"].isNull, status["code"].isNull else { throw ThorchainError.malformed }
        guard !inbound.isNull, stages["inbound_finalised"]["completed"] == .bool(true) else { return nil }
        let solana = pay.chain == "SOL"
        let id = solana ? hash : (hash.hasPrefix("0x") ? String(hash.dropFirst(2)) : hash).uppercased()
        func hexID(_ value: String) -> Bool {
            value.count == 64 && !value.allSatisfy({ $0 == "0" }) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard solana ? SolanaIdentity.isSignature(id) : hexID(id),
              let observed = inbound["id"].string, (solana ? observed : observed.uppercased()) == id,
              inbound["chain"].string == pay.chain,
              inbound["from_address"].string.map(pay.address) == pay.address(sender),
              let coins = inbound["coins"].array, coins.count == 1,
              let source = coins[0]["asset"].string.flatMap(ThorchainSwapAsset.init), pay.matches(source),
              coins[0]["amount"].string == (try OathSwapBudget.scale(input, from: pay.decimals, to: 8))
        else { throw OathSwapFailure.changed }
        let outbounds = status["out_txs"].array ?? []
        guard outbounds.count <= 64 else { throw ThorchainError.malformed }
        var match: Delivery?
        for tx in outbounds {
            let memo = solana ? tx["memo"].string : tx["memo"].string?.uppercased()
            let refund = memo == "REFUND:" + id
            let target = refund ? pay : receive
            let address = refund ? sender : recipient
            let evm = routers[target.chain] != nil
            // Other module transfers (including fees) can accompany a swap.
            if tx["chain"].string == "THOR", target.chain != "THOR" || tx["to_address"].string != address { continue }
            guard match == nil, refund || memo == "OUT:" + id, tx["chain"].string == target.chain,
                  let actual = tx["to_address"].string, target.address(actual) == target.address(address),
                  let coins = tx["coins"].array, coins.count == 1,
                  let asset = coins[0]["asset"].string.flatMap(ThorchainSwapAsset.init), target.matches(asset),
                  let raw = coins[0]["amount"].string, let txID = tx["id"].string,
                  target.chain == "SOL" ? SolanaIdentity.isSignature(txID) : (hexID(txID) || (target.chain == "THOR" && txID == String(repeating: "0", count: 64)))
            else { throw OathSwapFailure.changed }
            let value = try OathSwapBudget.scale(EVMSendAmount.checked(raw), from: 8, to: target.decimals)
            guard value != "0" else { throw ThorchainError.malformed }
            match = Delivery(hash: evm ? "0x" + txID.lowercased() : txID, amount: value, refund: refund)
        }
        if match?.refund == false, stages["swap_finalised"]["completed"] != .bool(true) { return nil }
        return match
    }
}
