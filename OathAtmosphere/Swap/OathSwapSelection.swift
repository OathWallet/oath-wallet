import Foundation
import OathDiagnostics

/// Combine generated LI.FI and Uniswap coverage with direct THORChain routes.
/// Provider discovery belongs to the release tooling. Opening Home requires no quote or network read.
struct OathSwapChainCapability: Codable, Sendable {
    let chain: OathImportChain
    let liFiSwap, uniswapSwap: Bool
    let bridgeTo: [OathImportChain]

    static let destinations: [OathImportChain: Set<OathImportChain>] = {
        var coverage: [OathImportChain: Set<OathImportChain>] = OathDiagnostics.attempt("read_swap_chain_capabilities") {
            guard let url = Bundle.main.url(forResource: "SwapWalletNetworks", withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let rows = try JSONDecoder().decode([Self].self, from: Data(contentsOf: url))
            var result: [OathImportChain: Set<OathImportChain>] = [:]
            for row in rows where row.chain.isEnabled {
                var peers = Set(row.bridgeTo.filter(\.isEnabled))
                if row.liFiSwap || row.uniswapSwap { peers.insert(row.chain) }
                result[row.chain] = peers
            }
            return result
        } ?? [:]
        let networks = OathThorchainSwap.catalogNetworks
        let shared = Set(networks.map(\.chain))
        for network in networks {
            var peers = shared.subtracting([network.chain])
            if OathThorchainSwap.tokens(chain: network.id).contains(where: { !network.isNative($0.address) }) {
                peers.insert(network.chain)
            }
            coverage[network.chain, default: []].formUnion(peers)
        }
        return coverage
    }()
}

enum OathSwapWalletScope: Equatable, Sendable {
    case unrestricted
    case imported(Set<OathImportChain>)

    func includes(_ chain: OathImportChain) -> Bool {
        guard case .imported(let owned) = self else { return true }
        return owned.contains(chain)
    }

    func permits(from source: OathImportChain, to destination: OathImportChain) -> Bool {
        guard case .imported(let owned) = self else { return true }
        guard owned.contains(source), owned.contains(destination) else { return false }
        let routes = OathSwapChainCapability.destinations
        if routes[source]?.contains(destination) == true { return true }
        guard source != destination, owned.count > 2 else { return false }
        // Advanced routes may require a signature on an intermediate network.
        var visited: Set<OathImportChain> = [source]
        var remaining = [source]
        while let current = remaining.popLast() {
            for next in routes[current] ?? [] where owned.contains(next) && visited.insert(next).inserted {
                if next == destination { return true }
                remaining.append(next)
            }
        }
        return false
    }

    func canPay(on source: OathImportChain) -> Bool {
        guard case .imported(let owned) = self else { return true }
        return owned.contains(source) && OathSwapChainCapability.destinations[source]?.isDisjoint(with: owned) == false
    }

    var showsSwap: Bool {
        guard case .imported(let owned) = self else { return true }
        return owned.contains(where: canPay)
    }
}

/// Picker filters are display preferences, independent of the trading pair and Home filters.
enum OathSwapPickerPreference {
    static let wallet = "wallet"

    static func key(for side: OathSwapDraft.Side) -> String {
        "swap.picker.network.v1." + (side == .pay ? "pay" : "receive")
    }

    static func networkID(saved: String, available: [UInt64], fallback: UInt64?) -> UInt64? {
        if saved == wallet { return nil }
        // Missing preferences and networks removed from provider coverage are normal.
        guard let id = UInt64(saved), available.contains(id) else { return fallback }
        return id
    }
}

/// Store just the identities and public display metadata. Transfer amounts and accounts belong to the current review.
struct OathSwapPair: Codable, Sendable {
    let pay, receive: OathLiFiToken
    let automaticReceive: Bool
    let payFromWallet, receiveFromWallet: Bool?

    init?(_ draft: OathSwapDraft) {
        guard let source = draft.source, let destination = draft.destination, source.id != destination.id else { return nil }
        func metadata(_ token: OathLiFiToken) -> OathLiFiToken {
            .init(chainId: token.chainId, address: token.address, symbol: token.symbol, name: token.name,
                  decimals: token.decimals, logoURI: nil, verificationStatus: token.verificationStatus)
        }
        pay = metadata(source.token)
        receive = metadata(destination.token)
        automaticReceive = draft.automaticReceive
        payFromWallet = source.walletDiscovered
        receiveFromWallet = destination.walletDiscovered
    }

    static func saved(for wallet: String, defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: "swap.pair.v1." + wallet) else { return nil }
        return OathDiagnostics.attempt("read_swap_pair") { try JSONDecoder().decode(Self.self, from: data) }
    }

    func save(for wallet: String, defaults: UserDefaults = .standard) {
        guard let data = OathDiagnostics.attempt("encode_swap_pair", body: { try JSONEncoder().encode(self) }) else { return }
        defaults.set(data, forKey: "swap.pair.v1." + wallet)
    }
}

struct OathSwapOptions: Sendable {
    let networks: [OathSwapNetwork]
    let suggested: [UInt64: [OathSwapAsset]]
    let catalogs: [UInt64: [OathSwapAsset]]
    let canonical: @Sendable (String, OathImportChain) -> String?

    func native(_ network: OathSwapNetwork) -> OathSwapAsset {
        .init(network: network, token: network.nativeToken, walletReference: "native")
    }

    private func resolve(_ token: OathLiFiToken, fromWallet: Bool?) -> OathSwapAsset? {
        guard token.usable, let network = networks.first(where: { $0.id == token.chainId }) else { return nil }
        if network.isNative(token.address) { return native(network) }
        guard network.chain.supportsTokens, let reference = canonical(token.address, network.chain), reference != "native" else { return nil }
        if let rows = catalogs[network.id] {
            if let listed = rows.first(where: { $0.walletReference == reference }),
               fromWallet != true || listed.token.decimals == token.decimals {
                return .init(network: network, token: listed.token, walletReference: reference, walletDiscovered: fromWallet)
            }
            guard fromWallet == true else { return nil }
        }
        return .init(network: network, token: token, walletReference: reference, walletDiscovered: fromWallet)
    }

    func destination(for source: OathSwapAsset, walletNetworks: Set<String>, scope: OathSwapWalletScope = .unrestricted) -> OathSwapAsset? {
        if scope.permits(from: source.network.chain, to: source.network.chain) {
            if let local = suggested[source.network.id]?.first(where: { $0.id != source.id }) { return local }
            if !source.isNative { return native(source.network) }
        }
        let others = networks.filter { $0.id != source.network.id && scope.permits(from: source.network.chain, to: $0.chain) }
        let supported = others.filter { walletNetworks.contains($0.chain.id) }
        let pool = supported.isEmpty ? others : supported
        guard let network = pool.first(where: { $0.chain == .ethereum }) ?? pool.first else { return nil }
        return suggested[network.id]?.first ?? native(network)
    }

    func apply(to draft: inout OathSwapDraft, saved: OathSwapPair?, walletNetworks: Set<String>, scope: OathSwapWalletScope = .unrestricted) {
        let oldSource = draft.source, oldDestination = draft.destination
        let sources = networks.filter { scope.canPay(on: $0.chain) }
        let owned = sources.filter { walletNetworks.contains($0.chain.id) }
        let pool = owned.isEmpty ? sources : owned
        let initial = pool.first { $0.chain == .ethereum } ?? pool.first
        draft.source = (oldSource?.token ?? saved?.pay).flatMap {
            resolve($0, fromWallet: oldSource == nil ? saved?.payFromWallet : oldSource?.walletDiscovered)
        }.flatMap { scope.canPay(on: $0.network.chain) ? $0 : nil } ?? initial.map(native)
        if oldDestination == nil, let saved { draft.automaticReceive = saved.automaticReceive }
        let restored = (oldDestination?.token ?? saved?.receive).flatMap {
            resolve($0, fromWallet: oldDestination == nil ? saved?.receiveFromWallet : oldDestination?.walletDiscovered)
        }
        if let source = draft.source {
            let preferred = destination(for: source, walletNetworks: walletNetworks, scope: scope)
            if draft.automaticReceive, draft.input.isEmpty, restored?.network.id != source.network.id,
               let preferred, preferred.network.id == source.network.id {
                draft.destination = preferred
            } else if let restored, restored.id != source.id, scope.permits(from: source.network.chain, to: restored.network.chain),
                      !draft.automaticReceive || restored.token.verificationStatus != "flagged" {
                draft.destination = restored
            } else {
                draft.destination = preferred
                draft.automaticReceive = true
            }
        } else {
            draft.destination = nil
        }
        // The keypad can already have an amount while the first receive token is being fetched.
        let destinationChanged = oldDestination.map {
            $0.id != draft.destination?.id || $0.token.decimals != draft.destination?.token.decimals
        } ?? false
        if oldSource?.id != draft.source?.id || oldSource?.token.decimals != draft.source?.token.decimals || destinationChanged {
            draft.resetAmount()
        }
    }
}
