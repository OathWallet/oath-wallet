import OathAnkr
import OathTokenImages
import OathDiagnostics
import Foundation
import OathDatabase
import OathBitcoin

/// One registry for token metadata lookup and network identity verification.
struct OathTokenNetwork: Hashable, Sendable {
    let chain: OathImportChain
    let chainID: UInt64?
    let ankrPath: String
    let artworkDirectory: String
    var id: String { chain.id }

    static var all: [Self] { registered.filter { $0.chain.isEnabled } }
    static let registered: [Self] = [
        .init(chain: .plasma, chainID: 9745, ankrPath: "plasma", artworkDirectory: "plasma"),
        .init(chain: .worldchain, chainID: 480, ankrPath: "worldchain", artworkDirectory: "worldchain"),
        .init(chain: .elysium, chainID: 99901, ankrPath: "elysium", artworkDirectory: "elysium"),
        .init(chain: .cronos, chainID: 25, ankrPath: "", artworkDirectory: "cronos"),
        .init(chain: .ethereum, chainID: 1, ankrPath: "eth", artworkDirectory: "ethereum"),
        .init(chain: .arbitrum, chainID: 42161, ankrPath: "arbitrum", artworkDirectory: "arbitrum"),
        .init(chain: .arc, chainID: 5042, ankrPath: "arc", artworkDirectory: "arc"),
        .init(chain: .avalanche, chainID: 43114, ankrPath: "avalanche", artworkDirectory: "avalanchec"),
        .init(chain: .base, chainID: 8453, ankrPath: "base", artworkDirectory: "base"),
        .init(chain: .bnb, chainID: 56, ankrPath: "bsc", artworkDirectory: "smartchain"),
        .init(chain: .fantom, chainID: 250, ankrPath: "fantom", artworkDirectory: "fantom"),
        .init(chain: .flare, chainID: 14, ankrPath: "flare", artworkDirectory: "flare"),
        .init(chain: .somnia, chainID: 5031, ankrPath: "somnia_mainnet", artworkDirectory: "somnia"),
        .init(chain: .story, chainID: 1514, ankrPath: "story_mainnet", artworkDirectory: "story"),
        .init(chain: .gnosis, chainID: 100, ankrPath: "gnosis", artworkDirectory: "xdai"),
        .init(chain: .linea, chainID: 59144, ankrPath: "linea", artworkDirectory: "linea"),
        .init(chain: .optimism, chainID: 10, ankrPath: "optimism", artworkDirectory: "optimism"),
        .init(chain: .polygon, chainID: 137, ankrPath: "polygon", artworkDirectory: "polygon"),
        .init(chain: .chiliz, chainID: 88888, ankrPath: "chiliz", artworkDirectory: "chiliz"),
        .init(chain: .iotex, chainID: 4689, ankrPath: "iotex", artworkDirectory: "iotex"),
        .init(chain: .zerog, chainID: 16661, ankrPath: "0g_mainnet_evm", artworkDirectory: "zerog"),
        .init(chain: .sei, chainID: 1329, ankrPath: "sei_evm", artworkDirectory: "sei"),
        .init(chain: .filecoin, chainID: 314, ankrPath: "filecoin", artworkDirectory: "filecoin"),
        .init(chain: .celo, chainID: 42220, ankrPath: "celo", artworkDirectory: "celo"),
        .init(chain: .monad, chainID: 143, ankrPath: "monad_mainnet", artworkDirectory: "monad"),
        .init(chain: .unichain, chainID: 130, ankrPath: "unichain_mainnet", artworkDirectory: "unichain"),
        .init(chain: .hyperevm, chainID: 999, ankrPath: "hyperevm", artworkDirectory: "hyperevm"),
        .init(chain: .robinhood, chainID: 4663, ankrPath: "robinhood_mainnet", artworkDirectory: "robinhood"),
        .init(chain: .scroll, chainID: 534352, ankrPath: "scroll", artworkDirectory: "scroll"),
        .init(chain: .taiko, chainID: 167000, ankrPath: "taiko", artworkDirectory: "taiko"),
        .init(chain: .telos, chainID: 40, ankrPath: "telos", artworkDirectory: "telos"),
        .init(chain: .xlayer, chainID: 196, ankrPath: "xlayer", artworkDirectory: "xlayer"),
        .init(chain: .tron, chainID: 728126428, ankrPath: "tron_jsonrpc", artworkDirectory: "tron"),
        .init(chain: .solana, chainID: nil, ankrPath: "solana", artworkDirectory: "solana"),
        .init(chain: .aptos, chainID: nil, ankrPath: "aptos", artworkDirectory: "aptos"),
        .init(chain: .near, chainID: nil, ankrPath: "near", artworkDirectory: "near"),
        .init(chain: .polkadot, chainID: nil, ankrPath: "polkadot", artworkDirectory: "polkadot"),
        .init(chain: .stellar, chainID: nil, ankrPath: "stellar", artworkDirectory: "stellar"),
        .init(chain: .sui, chainID: nil, ankrPath: "sui", artworkDirectory: "sui"),
        .init(chain: .ton, chainID: nil, ankrPath: "ton", artworkDirectory: "ton"),
        .init(chain: .xrpl, chainID: nil, ankrPath: "xrp", artworkDirectory: "xrp"),
        .init(chain: .thorchain, chainID: nil, ankrPath: "thorchain", artworkDirectory: "thorchain")
    ]

    static func find(_ chain: OathImportChain) -> Self? { all.first { $0.chain == chain } }
}

struct OathTokenDefinition: Identifiable, Hashable, Sendable {
    let network: OathTokenNetwork
    let address: String
    let name: String
    let symbol: String
    let decimals: Int?
    let standard: String
    let logoURL: URL?
    var isNativeRepresentation: Bool {
        TokenDiscoveryNetworks.isNativeRepresentation(address, network: network.id)
    }
    var reference: String { network.chain.isEVM ? address.lowercased() : address }
    var id: String { network.id + ":" + (isNativeRepresentation ? "native" : reference) }

    /// Localize the generic description while preserving protocol standard names
    /// and the original discovery metadata used outside presentation.
    func standardText(strings: OathLocalizer) -> String {
        if network.chain == .thorchain && standard == "Bank token" {
            return strings.text(.tokenBankStandard)
        }
        return strings.invariant(standard)
    }

    static func discovery(_ entry: TokenDiscoveryEntry) -> Self? {
        discovery(networkID: entry.network, reference: entry.reference, name: entry.name, symbol: entry.symbol,
                  decimals: entry.decimals, logo: entry.logo)
    }

    static func discovery(networkID: String, reference: String, name: String, symbol: String,
                          decimals: Int?, logo: String?) -> Self? {
        guard let chain = OathImportChain(rawValue: networkID), let network = OathTokenNetwork.find(chain) else { return nil }
        let standard: String
        switch chain {
        case .solana: standard = "SPL"
        case .tron: standard = "TRC20"
        case .aptos, .sui: standard = "Move"
        case .near: standard = "NEP-141"
        case .polkadot: standard = "Asset Hub"
        case .stellar: standard = "Stellar"
        case .xrpl: standard = "XRP Ledger"
        case .ton: standard = "Jetton"
        case .thorchain: standard = "Bank token"
        default: standard = "ERC20"
        }
        let artworkReference = chain.isEVM ? OathTokenAddress.checksum(reference) : reference
        let fallback = URL(string: "https://raw.githubusercontent.com/trustwallet/assets/master/blockchains/\(network.artworkDirectory)/assets/")?
            .appendingPathComponent(artworkReference).appendingPathComponent("logo.png")
        return .init(network: network, address: reference, name: name, symbol: symbol,
            decimals: decimals, standard: standard, logoURL: logo.flatMap(URL.init(string:)) ?? fallback)
    }
}

extension OathTokenDefinition {
    var artworkIdentity: TokenArtworkIdentity? {
        guard !isNativeRepresentation else { return nil }
        return .init(networkID: network.id, reference: reference, decimals: decimals)
    }
}

/// This value never enters SQL, logs, analytics, or source-controlled settings.
struct OathTokenRPCConfiguration: Sendable {
    private let ankrKey: String
    private let alchemyKey: String?
    private let alchemyUTXONetworks: Set<UTXONetwork>
    private let aptosIndexerKey: String?
    private let envioKey: String?
    var hasArcIndex: Bool { envioKey?.isEmpty == false || alchemyKey?.isEmpty == false }
    private let blockscoutKey: String?
    var hasRobinhoodIndex: Bool { blockscoutKey?.isEmpty == false || alchemyKey?.isEmpty == false }
    init(ankrKey: String, aptosIndexerKey: String? = nil, blockscoutKey: String? = nil, envioKey: String? = nil,
         alchemyKey: String? = nil, alchemyUTXONetworks: Set<UTXONetwork> = []) {
        self.alchemyKey = alchemyKey
        self.alchemyUTXONetworks = alchemyUTXONetworks
        self.envioKey = envioKey
        self.ankrKey = ankrKey
        self.blockscoutKey = blockscoutKey
        self.aptosIndexerKey = aptosIndexerKey.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// Reuses the app's chain clients when optional directory metadata is absent
    /// or rate-limited. These reads never sign, submit, or change an account.
    func discoveryDecimals(network: OathTokenNetwork, reference: String, owner: String?) async throws -> Int {
        switch network.chain {
        case .near:
            let client = try NearClient(apiKey: ankrKey)
            return try await client.token(reference, block: client.finalBlock()).decimals
        case .sui:
            let client = try SuiClient(apiKey: ankrKey)
            guard let token = try await client.metadata(references: [reference])[reference] else { throw OathTokenLookupError.metadataUnavailable }
            return token.decimals
        case .aptos:
            return try await AptosSendClient(apiKey: ankrKey).tokenDecimals(reference: reference)
        case .ton:
            return try await TonClient(apiKey: ankrKey).tokenDecimals(reference: reference)
        case .polkadot:
            return try await PolkadotClient().currentMetadata(reference: reference).decimals
        case .stellar:
            guard let owner else { throw OathTokenLookupError.metadataUnavailable }
            return try await StellarClient(apiKey: ankrKey).metadata(reference: reference, owner: owner).decimals
        case .xrpl:
            let client = try XrplClient(apiKey: ankrKey)
            return try await client.token(reference, ledger: client.validatedLedger()).decimals
        case .thorchain:
            guard ThorchainIdentity.hasProtocolDecimals(reference) else { throw OathTokenLookupError.metadataUnavailable }
            return 8
        default: throw OathTokenLookupError.wrongNetwork
        }
    }
    func makeArcSynchronizer(database: OathDatabase) throws -> ArcSynchronizer {
        try ArcSynchronizer(database: database, indexKey: envioKey, alchemyAPIKey: alchemyKey)
    }
    func makeIndexedEVMSynchronizer(database: OathDatabase, chain: IndexedEVMChain) throws -> IndexedEVMSynchronizer {
        // Unichain uses the configured ANKR RPC only. Its Blockscout index
        // remains responsible for address-wide token discovery and history.
        try IndexedEVMSynchronizer(database: database, chain: chain, apiKey: ankrKey,
                                   alchemyAPIKey: chain == .unichain ? nil : alchemyKey)
    }
    func makeHyperEVMSynchronizer(database: OathDatabase) throws -> HyperEVMSynchronizer {
        // HyperEVM uses ANKR RPC with HypurrScan indexing; no Alchemy fallback.
        try HyperEVMSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeRobinhoodSynchronizer(database: OathDatabase) throws -> RobinhoodSynchronizer {
        try RobinhoodSynchronizer(database: database, apiKey: ankrKey, blockscoutKey: blockscoutKey, alchemyAPIKey: alchemyKey)
    }
    func makeAccountSynchronizer(database: OathDatabase) throws -> AnkrSynchronizer {
        try AnkrSynchronizer(database: database, apiKey: ankrKey, balanceClient: { networkID in
            guard let network = EVMSendNetwork(rawValue: networkID) else { throw AnkrError.wrongChain }
            return try makeEVMSendClient(network: network, balanceRead: true)
        })
    }
    func makePermissionDiscovery() throws -> PermissionDiscovery { try PermissionDiscovery(apiKey:ankrKey) }
    func makeReceiveActivationCheck() throws -> ReceiveActivationCheck {
        try ReceiveActivationCheck(endpoints: PublicCheckProviders.endpoints(ankrAPIKey: ankrKey))
    }
    func makePublicMultisigCheck() -> PublicMultisigCheck {
        var providers: [String: URL] = [:]
        if !ankrKey.isEmpty, ankrKey.count <= 256,
           ankrKey.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) {
            providers["xrpl"] = URL(string: "https://rpc.ankr.com/xrp_mainnet")!.appendingPathComponent(ankrKey)
        }
        return PublicMultisigCheck(endpoints: providers)
    }
    func makeStablecoinRestrictionCheck() -> StablecoinRestrictionCheck {
        var providers: [String: URL] = [:]
        for network in OathTokenNetwork.all where network.chain.isEVM {
            providers[network.id] = endpoints(for: network).first
        }
        // Public mainnet endpoints; every adapter also verifies chain identity.
        providers["tron"] = TronSendNetwork.mainnet.endpoint
        providers["solana"] = OathTokenNetwork.find(.solana).flatMap { endpoints(for: $0).first }
        providers["near"] = URL(string: "https://rpc.mainnet.near.org")
        providers["aptos"] = URL(string: "https://api.mainnet.aptoslabs.com/v1")
        providers["stellar"] = URL(string: "https://horizon.stellar.org")
        providers["xrpl"] = URL(string: "https://s1.ripple.com:51234")
        providers["sui"] = URL(string: "https://graphql.mainnet.sui.io/graphql")
        if !ankrKey.isEmpty, ankrKey.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) {
            providers["ton"] = URL(string: "https://rpc.ankr.com/ton_api_v2")!.appendingPathComponent(ankrKey)
            // Share the authenticated node used by TronClient. Public TronGrid
            // throttles parallel import/policy reads at only a few requests/sec.
            providers["tron"] = URL(string: "https://rpc.ankr.com/premium-http/tron")!.appendingPathComponent(ankrKey)
        }
        return StablecoinRestrictionCheck(endpoints: providers)
    }

    func makeUTXOFeeProvider() -> UTXOFeeProvider {
        UTXOFeeProvider(ankrAPIKey: ankrKey, alchemyAPIKey: alchemyKey, alchemyNetworks: alchemyUTXONetworks)
    }

    func makeUTXOBroadcastProvider() -> UTXOBroadcastProvider {
        UTXOBroadcastProvider(alchemyAPIKey: alchemyKey, alchemyNetworks: alchemyUTXONetworks)
    }

    func makeSolanaSynchronizer(database: OathDatabase) throws -> SolanaSynchronizer {
        try SolanaSynchronizer(database: database, apiKey: ankrKey)
    }

    func makeTronSynchronizer(database: OathDatabase) throws -> TronSynchronizer {
        try TronSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeTonSynchronizer(database: OathDatabase) throws -> TonSynchronizer {
        try TonSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeSolanaSendClient(network: SolanaSendNetwork = .mainnet) throws -> SolanaSendClient {
        try SolanaSendClient(network: network, apiKey: network == .testnet ? nil : ankrKey)
    }
    func makeSolanaReceiptClient() throws -> SolanaClient { try SolanaClient(apiKey: ankrKey) }
    func makeEVMSendClient(network:EVMSendNetwork, balanceRead:Bool = false) throws -> EVMSendClient {
        guard !network.isTestnet,let chain=OathImportChain(rawValue:network.rawValue),
              let entry=OathTokenNetwork.registered.first(where: { $0.chain == chain }),entry.chainID==network.chainID else { throw EVMSendError.wrongNetwork }
        var providers=endpoints(for:entry)
        // Scroll balance refresh can encounter an old ANKR head. Use the
        // official mainnet RPC for independently verified, pinned reads only;
        // send/quote callers keep their existing provider configuration.
        if balanceRead, network == .scroll { providers.append(URL(string:"https://rpc.scroll.io")!) }
        // Fantom's primary can also return a stale head. Its official Opera
        // endpoint is a balance-only fallback; sending retains its existing
        // route, and fresh-head/chain/block validation remains mandatory.
        if balanceRead, network == .fantom { providers.append(URL(string:"https://rpcapi.fantom.network")!) }
        // Quote preparation must have an independent Ethereum provider when
        // the primary's latest block is stale. Every fallback verifies chain ID.
        if network == .ethereum { providers.append(URL(string:"https://ethereum-rpc.publicnode.com")!) }
        // ANKR currently omits Linea's calldata-aware fee method. The official
        // mainnet node is a chain-checked fallback, not a guessed fee schedule.
        if network == .linea { providers.append(URL(string:"https://rpc.linea.build")!) }
        if network == .bnb { providers.append(URL(string:"https://bsc-dataseed.bnbchain.org")!) }
        // Preserve ANKR as primary; use Celo's independent mainnet node for
        // transport outages. EVMSendClient checks the selected chain on every reply.
        if network == .chiliz { providers.append(URL(string:"https://chiliz-rpc.publicnode.com")!) }
        if network == .celo { providers.append(URL(string:"https://forno.celo.org")!) }
        return try EVMSendClient(network:network,endpoints:providers)
    }
    func makeArcSendClient() -> ArcSendClient { ArcSendClient(network:.mainnet) }
    func makeAptosSendClient() throws -> AptosSendClient { try AptosSendClient(network:.mainnet,apiKey:ankrKey) }
    func makeNearSendClient() throws -> NearSendClient { try NearSendClient(network:.mainnet,apiKey:ankrKey) }
    func makeTronSendClient() throws -> TronSendClient { try TronSendClient(network:.mainnet,apiKey:ankrKey) }
    func makeStellarSendClient() throws -> StellarSendClient { try StellarSendClient(network:.mainnet,apiKey:ankrKey) }
    func makeXrplSendClient() throws -> XrplSendClient { try XrplSendClient(network:.mainnet,apiKey:ankrKey) }

    func makeSuiSendClient() throws -> SuiSendClient {
        try SuiSendClient(network:.mainnet,apiKey:ankrKey)
    }
    func makeTonSendClient(network: TonSendNetwork = .mainnet) throws -> TonSendClient { try TonSendClient(network:network,apiKey:ankrKey) }
    func makeSuiSynchronizer(database: OathDatabase) throws -> SuiSynchronizer {
        try SuiSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeXrplSynchronizer(database: OathDatabase) throws -> XrplSynchronizer {
        try XrplSynchronizer(database: database, apiKey: ankrKey)
    }
    func makePolkadotSynchronizer(database: OathDatabase) throws -> PolkadotSynchronizer {
        try PolkadotSynchronizer(database: database, client: PolkadotClient(ankrAPIKey: ankrKey))
    }
    func makeStellarSynchronizer(database: OathDatabase) throws -> StellarSynchronizer {
        try StellarSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeNearSynchronizer(database: OathDatabase) throws -> NearSynchronizer {
        try NearSynchronizer(database: database, apiKey: ankrKey)
    }
    func makeAptosSynchronizer(database: OathDatabase) throws -> AptosSynchronizer {
        try AptosSynchronizer(database: database, apiKey: ankrKey, indexerKey: aptosIndexerKey)
    }

    static func bundled(in bundle: Bundle = .main) -> Self {
        let url = bundle.url(forResource: "TokenRPC", withExtension: "plist")
        let data = url.flatMap { url in OathDiagnostics.attempt("read_provider_configuration") { try Data(contentsOf: url) } }
        let values = data.flatMap { data in OathDiagnostics.attempt("decode_provider_configuration") { try PropertyListDecoder().decode([String: String].self, from: data) } }
        // Comma-separated network IDs, set only after enabling those exact
        // UTXO capabilities in the provider account. Other Alchemy uses are separate.
        let utxoNetworks = Set((values?["AlchemyUTXONetworks"] ?? "").split(separator: ",").compactMap {
            UTXONetwork(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        })
        return Self(ankrKey: values?["AnkrAPIKey"] ?? "", aptosIndexerKey: values?["AptosIndexerAPIKey"], blockscoutKey: values?["BlockscoutAPIKey"], envioKey: values?["EnvioAPIKey"], alchemyKey: values?["AlchemyAPIKey"], alchemyUTXONetworks: utxoNetworks)
    }

    func endpoints(for network: OathTokenNetwork) -> [URL] {
        if network.chain == .cronos {
            return [URL(string: "https://evm.cronos.com")!,
                    URL(string: "https://cronos-evm-rpc.publicnode.com")!]
        }
        // Arc's official mainnet RPC is separate from its testnet. Never fall
        // back to a testnet merely because a mainnet provider rejects access.
        if network.chain == .arc {
            return [URL(string: "https://rpc.blockdaemon.mainnet.arc.io")!,
                    URL(string: "https://rpc.drpc.mainnet.arc.io")!,
                    URL(string: "https://rpc.mainnet.arc.io")!]
        }
        let fallback: [URL]
        switch network.chain {
        case .chiliz: fallback = [URL(string: "https://chiliz-rpc.publicnode.com")!]
        case .iotex: fallback = [URL(string: "https://babel-api.mainnet.iotex.io")!]
        case .zerog: fallback = [URL(string: "https://evmrpc.0g.ai")!]
        case .filecoin: fallback = [URL(string: "https://api.node.glif.io/rpc/v1")!]
        case .sei: fallback = [URL(string: "https://evm-rpc.sei-apis.com")!]
        default: fallback = []
        }
        guard !ankrKey.isEmpty, ankrKey.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return fallback }
        return [URL(string: "https://rpc.ankr.com")!.appendingPathComponent(network.ankrPath).appendingPathComponent(ankrKey)] + fallback
    }
}

enum OathTokenLookupError: Error, Equatable, Sendable {
    case invalidAddress, notToken, metadataUnavailable, unavailable, wrongNetwork, malformedResponse, configurationMissing
}

/// Construct each client once per search, retaining its connection and rate budgets.
extension OathTokenRPCConfiguration {
    struct HDHistorySource: Sendable {
        let network: String
        let check: @Sendable (String) async throws -> Bool
        var batch: (@Sendable ([String]) async throws -> Set<String>)? = nil
        var positiveFallback: (@Sendable ([String]) async throws -> Set<String>)? = nil
    }

    func hdHistorySources() throws -> [HDHistorySource] {
        let networks = OathImportChain.enabledCases.filter(\.isEVM)
        let advanced = networks.compactMap { AnkrChain(networkID: $0.id) }.filter(\.supportsAdvancedAPI)
        let client = try AnkrClient(apiKey: ankrKey)
        let index = HDHistoryIndex()
        var sources: [HDHistorySource] = [.init(network: "evm") { owner in
            try await client.hasIndexedActivity(address: owner, chains: advanced)
        }]
        for network in networks where !advanced.contains(where: { $0.networkID == network.id }) {
            let check: @Sendable (String) async throws -> Bool
            if network == .arc {
                let client = try ArcClient(indexKey: envioKey, alchemyAPIKey: alchemyKey)
                check = { owner in
                    let end = try await client.head().height + 1
                    var from: Int64 = 0
                    while from < end {
                        let page = try await client.history(owner: owner, from: from, through: end)
                        if !page.transactions.isEmpty || !page.events.isEmpty { return true }
                        guard page.nextBlock > from else { throw AnkrError.paginationLoop }
                        from = page.nextBlock
                    }
                    return false
                }
            } else if network == .hyperevm {
                let client = try HyperEVMClient(apiKey: ankrKey)
                check = { owner in
                    for stream in HyperEVMHistoryStream.allCases {
                        if try await Self.firstHDHistoryPage({ cursor in
                            let page = try await client.history(owner: owner, stream: stream, cursor: cursor)
                            return (!page.events.isEmpty, page.next)
                        }) { return true }
                    }
                    return false
                }
            } else if network == .robinhood {
                let client = try RobinhoodClient(apiKey: ankrKey, blockscoutKey: blockscoutKey, alchemyAPIKey: alchemyKey)
                check = { owner in
                    for stream in client.historyStreams {
                        if try await Self.firstHDHistoryPage({ cursor in
                            let page = try await client.history(owner: owner, stream: stream, cursor: cursor)
                            return (!page.events.isEmpty, page.next)
                        }) { return true }
                    }
                    if !client.historyStreams.contains(.internalTransactions) {
                        // This Alchemy configuration cannot certify internal-only activity.
                        return try await index.robinhoodActivity(owner: owner)
                    }
                    return false
                }
            } else if let chain = IndexedEVMChain(rawValue: network.id) {
                if chain == .plasma {
                    let rpc = try IndexedEVMClient(chain: .plasma, apiKey: ankrKey)
                    sources.append(.init(network: network.id, check: { owner in
                        try await index.plasmaActivity(owners: [owner]).contains(owner.lowercased())
                    }, batch: index.plasmaActivity, positiveFallback: rpc.nativeAccountEvidence))
                    continue
                } else if chain.usesRPCCatalog {
                    check = { try await index.hasActivity(chain: chain, owner: $0) }
                } else {
                    let client = try IndexedEVMClient(chain: chain, apiKey: ankrKey, alchemyAPIKey: chain == .unichain ? nil : alchemyKey)
                    check = { owner in
                        if [.story, .filecoin, .chiliz, .celo, .unichain].contains(chain) {
                            return try await client.hasAccountHistoryCounters(owner: owner)
                        }
                        for stream in chain.historyStreams {
                            if try await Self.firstHDHistoryPage({ cursor in
                                let page = try await client.history(owner: owner, stream: stream, cursor: cursor)
                                return (!page.events.isEmpty, page.next)
                            }) { return true }
                        }
                        return false
                    }
                }
            } else {
                // An unregistered future network cannot silently certify an empty account.
                check = { _ in throw AnkrError.wrongChain }
            }
            if (network == .arc || network == .robinhood), let alchemyKey, !alchemyKey.isEmpty {
                let history = try AlchemyHistoryClient(network: network == .arc ? .arc : .robinhood, apiKey: alchemyKey)
                sources.append(.init(network: network.id, check: check, batch: history.discoveryActivity))
            } else {
                sources.append(.init(network: network.id, check: check))
            }
        }
        return sources
    }

    private static func firstHDHistoryPage(_ page: (String?) async throws -> (Bool, String?)) async throws -> Bool {
        var cursor: String?, seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let (used, next) = try await page(cursor)
            if used { return true }
            if let next, !seen.insert(next).inserted { throw AnkrError.paginationLoop }
            cursor = next
        } while cursor != nil
        return false
    }
}

struct OathHDHistoryLookup: Sendable {
    let family: HDAccountFamily
    let vault: OathWalletVault
    let walletID: String
    let generation: UUID
    let pool: ElectrumPool?
    let solana: SolanaClient?
    let sources: [OathTokenRPCConfiguration.HDHistorySource]

    init(family: HDAccountFamily, vault: OathWalletVault, walletID: String, generation: UUID,
         configuration: OathTokenRPCConfiguration) throws {
        self.family = family
        self.vault = vault
        self.walletID = walletID
        self.generation = generation
        pool = UTXONetwork(rawValue: family.rawValue).map { ElectrumPool(network: $0) }
        solana = family == .solana ? try configuration.makeSolanaReceiptClient() : nil
        sources = family == .evm ? try configuration.hdHistorySources() : []
    }

    func lookup(account: Int, children: Range<Int>) async throws -> [HDDiscoveryPage] {
        if let pool, let network = UTXONetwork(rawValue: family.rawValue) {
            let descriptor = try await vault.hdDiscoveryDescriptor(walletID: walletID, generation: generation, network: network, account: UInt32(account))
            let result = try await Self.evidence(network: family.rawValue) { try await pool.hasAccountHistory(descriptor) }
            let paths = result == true ? HDAccountDiscovery.paths(family: family, account: account, child: 0) : []
            return [.init(paths: paths, complete: result != nil)]
        }
        let groups = children.map { HDAccountDiscovery.paths(family: family, account: account, child: $0) }
        let paths = groups.flatMap { $0 }
        let addresses = try await vault.hdDiscoveryAddresses(walletID: walletID, generation: generation,
            chain: family == .solana ? .solana : .ethereum, paths: paths)
        let states = try await activity(addresses: addresses)
        var offset = 0
        return groups.map { paths in
            let results = states[offset..<offset + paths.count]
            offset += paths.count
            return .init(paths: zip(paths, results).compactMap { $1 == true ? $0 : nil }, complete: !results.contains(nil))
        }
    }

    func activity(addresses: [String]) async throws -> [Bool?] {
        if let solana {
            return try await OathDiagnostics.withChain("solana") { try await solana.discoveryActivity(owners: addresses) }
        }
        guard family == .evm else { throw AnkrError.wrongChain }
        return try await Self.evmActivity(addresses, sources: sources)
    }

    static func evmActivity(_ addresses: [String], sources: [OathTokenRPCConfiguration.HDHistorySource]) async throws -> [Bool?] {
        guard let multichain = sources.first else { throw AnkrError.configurationMissing }
        var states = try await Self.check(multichain, addresses: addresses)
        // Refill each slot as soon as its explorer finishes. A slow index must
        // not hold up unrelated networks. Already proven paths are skipped.
        return try await withThrowingTaskGroup(of: ([Int], [Bool?]).self) { group in
            var next = 1
            func enqueue() {
                let pending = addresses.indices.filter { states[$0] != true }
                guard next < sources.count, !pending.isEmpty else { return }
                let source = sources[next]
                next += 1
                group.addTask {
                    let reply = try await Self.check(source, addresses: pending.map { addresses[$0] })
                    return (pending, reply)
                }
            }
            for _ in 0..<min(5, sources.count - 1) { enqueue() }
            for try await (indices, reply) in group {
                try Task.checkCancellation()
                for (i, value) in zip(indices, reply) where states[i] != true {
                    if value != false { states[i] = value }
                }
                if states.allSatisfy({ $0 == true }) {
                    group.cancelAll()
                    break
                }
                enqueue()
            }
            return states
        }
    }

    private static func check(_ source: OathTokenRPCConfiguration.HDHistorySource, addresses: [String]) async throws -> [Bool?] {
        try await OathDiagnostics.$chain.withValue(source.network) {
            if let batch = source.batch {
                do {
                    let used = try await batch(addresses)
                    return addresses.map { used.contains($0.lowercased()) }
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    OathDiagnostics.record(error, component: "hd_accounts", operation: "discover_history_batch", context: ["chain": source.network])
                    if let fallback = source.positiveFallback {
                        do {
                            let used = try await fallback(addresses)
                            return addresses.map { used.contains($0.lowercased()) ? true : nil }
                        } catch {
                            if Task.isCancelled || error is CancellationError { throw CancellationError() }
                            OathDiagnostics.record(error, component: "hd_accounts", operation: "discover_native_batch", context: ["chain": source.network])
                            return addresses.map { _ in nil }
                        }
                    }
                }
            }
            return try await HDAccountDiscovery.parallel(addresses, limit: 2) { address in
                try await evidence(network: source.network) { try await source.check(address) }
            }
        }
    }

    private static func evidence(network: String, _ check: @Sendable () async throws -> Bool) async throws -> Bool? {
        try await OathDiagnostics.$chain.withValue(network) {
            do { return try await check() }
            catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                OathDiagnostics.record(error, component: "hd_accounts", operation: "discover_history")
                return nil
            }
        }
    }
}
