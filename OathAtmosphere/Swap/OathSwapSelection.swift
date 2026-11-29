import Foundation
import OathDiagnostics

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

    func destination(for source: OathSwapAsset, walletNetworks: Set<String>) -> OathSwapAsset? {
        if let local = suggested[source.network.id]?.first(where: { $0.id != source.id }) { return local }
        if !source.isNative { return native(source.network) }
        let others = networks.filter { $0.id != source.network.id }
        let supported = others.filter { walletNetworks.contains($0.chain.id) }
        let pool = supported.isEmpty ? others : supported
        guard let network = pool.first(where: { $0.chain == .ethereum }) ?? pool.first else { return nil }
        return suggested[network.id]?.first ?? native(network)
    }

    func apply(to draft: inout OathSwapDraft, saved: OathSwapPair?, walletNetworks: Set<String>) {
        let oldSource = draft.source, oldDestination = draft.destination
        let owned = networks.filter { walletNetworks.contains($0.chain.id) }
        let pool = owned.isEmpty ? networks : owned
        let initial = pool.first { $0.chain == .ethereum } ?? pool.first
        draft.source = (oldSource?.token ?? saved?.pay).flatMap {
            resolve($0, fromWallet: oldSource == nil ? saved?.payFromWallet : oldSource?.walletDiscovered)
        } ?? initial.map(native)
        if oldDestination == nil, let saved { draft.automaticReceive = saved.automaticReceive }
        let restored = (oldDestination?.token ?? saved?.receive).flatMap {
            resolve($0, fromWallet: oldDestination == nil ? saved?.receiveFromWallet : oldDestination?.walletDiscovered)
        }
        if let source = draft.source {
            let preferred = destination(for: source, walletNetworks: walletNetworks)
            if draft.automaticReceive, draft.input.isEmpty, restored?.network.id != source.network.id,
               let preferred, preferred.network.id == source.network.id {
                draft.destination = preferred
            } else if let restored, restored.id != source.id, !draft.automaticReceive || restored.token.verificationStatus != "flagged" {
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
