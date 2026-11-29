import Foundation
import OathDatabase
import OathBitcoin

/// Exercise the production receive resolver against a real temporary SQLite
/// database, including a reopened pool and an unavailable vault fallback.
/// Fixed test material only; no device, Keychain, wallet credentials or network.
enum CheckReceivePreparation {
    enum Failure: Error { case unexpectedVaultAccess }

    static func copy(_ holding: Holding, walletID: String, database: OathDatabase) async throws -> OathCopiedReceiveAddress {
        let snapshot = try await database.snapshot(walletID: walletID, currency: "USD")
        return try await OathReceivePreparation.prepareCopy(for: holding, in: snapshot, database: database,
            prepareBitcoin: { throw Failure.unexpectedVaultAccess }, prepareSolana: { throw Failure.unexpectedVaultAccess })
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oath-receive-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.sqlite")
        let db = try await OathDatabase.open(at: url)
        for network in UTXONetwork.allCases {
            let id = network.rawValue
            try await db.seed(networks: [.init(id: id, name: id, family: "utxo", symbol: id,
                decimals: 8, derivationPath: "fixture", logo: id, sortOrder: 0)], assets: [
                    .init(id: id + ":native", networkID: id, reference: "native", name: id, symbol: id, decimals: 8)])
            let descriptor = try network.wallet(seed: Data(0..<32))
            let original = try BitcoinKeys.addresses(branch: descriptor.branches[0], range: 0..<1)[0]
            try await db.importWalletIfNeeded(.init(id: id, name: "Fixture", kind: "hd", vaultReference: "fixture-" + id, createdAt: 1),
                accounts: [.init(id: id, walletID: id, networkID: id, address: original.address, derivationPath: original.path)])
            let first = try await OathReceivePreparation.bitcoin(database: db, accountID: id, walletID: id, network: network) {
                try await db.prepareBitcoin(accountID: id, descriptor: descriptor)
            }
            precondition(first.state.descriptor == descriptor)
            let type = descriptor.types.first(where: { $0 != first.state.preferredType }) ?? first.state.preferredType
            let selected = try await OathReceivePreparation.bitcoin(database: db, accountID: id, walletID: id, network: network, type: type) {
                throw Failure.unexpectedVaultAccess
            }
            precondition(selected.state.preferredType == type)
            let reopened = try await OathDatabase.open(at: url)
            let start = ContinuousClock.now
            let again = try await OathReceivePreparation.bitcoin(database: reopened, accountID: id, walletID: id, network: network) {
                throw Failure.unexpectedVaultAccess
            }
            print("Host prepared \(id) receive after database reopen: \(start.duration(to: .now))")
            precondition(again.address == selected.address && again.state.preferredType == type,
                         "Reopening must retain the preferred type and unused address without entering the vault")
            let holding = try CheckReceiveSelection.holding(account: id, network: id, address: original.address, reference: "native")
            let copied = try await copy(holding, walletID: id, database: reopened)
            precondition(copied.payload == selected.address.address && copied.address.address == copied.payload)
            precondition(copied.address.path == selected.address.path && copied.address.accountID == id)
            guard case .bitcoin(let state) = copied.variant, state.preferredType == type else {
                preconditionFailure("The banner must open Receive on the copied address type")
            }
            do {
                _ = try await OathReceivePreparation.bitcoin(database: reopened, accountID: id, walletID: "different-wallet", network: network) {
                    throw Failure.unexpectedVaultAccess
                }
                preconditionFailure("Foreign wallet metadata must not resolve")
            } catch StoreError.conflictingIdentity { }
        }

        let phantom = SolanaReceiveAddress(path: "m/44'/501'/0'/0'", address: "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk")
        let trust = SolanaReceiveAddress(path: "m/44'/501'/0'", address: "GjJyeC1r2RgkuoCWMyPYkCWSGSGLcz266EaAkLA27AhL")
        try await db.seed(networks: [.init(id: "solana", name: "Solana", family: "account", symbol: "SOL", decimals: 9,
            derivationPath: trust.path, logo: "solana", sortOrder: 0)], assets: [
                .init(id: "solana:native", networkID: "solana", reference: "native", name: "Solana", symbol: "SOL", decimals: 9)])
        try await db.importWalletIfNeeded(.init(id: "solana", name: "Fixture", kind: "hd", vaultReference: "fixture-solana", createdAt: 1),
            accounts: [.init(id: "solana", walletID: "solana", networkID: "solana", address: trust.address, derivationPath: trust.path)])
        let first = try await OathReceivePreparation.solana(database: db, accountID: "solana", walletID: "solana") {
            try await db.prepareSolanaReceive(accountID: "solana", addresses: [phantom, trust], preferredPath: phantom.path)
        }
        precondition(first.selected == phantom, "First preparation uses the actual derived preference, not the old profile")
        for reference in ["native", "fixture-mint"] {
            let asset = try CheckReceiveSelection.holding(account: "solana", network: "solana", address: trust.address, reference: reference)
            let copied = try await copy(asset, walletID: "solana", database: db)
            precondition(copied.payload == phantom.address && copied.address.address == phantom.address)
            precondition(copied.address.path == phantom.path && copied.address.assetID == asset.assetID)
            guard case .solana(let state) = copied.variant, state.selected == phantom else {
                preconditionFailure("Both SOL and SPL tokens must open Receive on the copied owner")
            }
        }
        let changed = try await OathReceivePreparation.solana(database: db, accountID: "solana", walletID: "solana", path: trust.path) {
            throw Failure.unexpectedVaultAccess
        }
        precondition(changed.selected == trust)
        let reopened = try await OathDatabase.open(at: url)
        let start = ContinuousClock.now
        let again = try await OathReceivePreparation.solana(database: reopened, accountID: "solana", walletID: "solana") {
            throw Failure.unexpectedVaultAccess
        }
        print("Host prepared Solana receive after database reopen: \(start.duration(to: .now))")
        precondition(again.selected == trust)
        do {
            _ = try await OathReceivePreparation.solana(database: db, accountID: "solana", walletID: "different-wallet") {
                throw Failure.unexpectedVaultAccess
            }
            preconditionFailure("Foreign wallet metadata must not resolve")
        } catch StoreError.conflictingIdentity { }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await OathReceivePreparation.solana(database: db, accountID: "solana", walletID: "solana", path: phantom.path) {
                throw Failure.unexpectedVaultAccess
            }
        }
        do { _ = try await cancelled.value; preconditionFailure("Cancelled receive must not change the path") }
        catch is CancellationError { }
        let unchanged = try await db.solanaReceiveState(accountID: "solana")
        precondition(unchanged?.selected == trust)

        let raw = "0:" + String(repeating: "ab", count: 32)
        try await db.seed(networks: [.init(id: "ton", name: "TON", family: "ton", symbol: "TON", decimals: 9,
            derivationPath: "fixture", logo: "ton", sortOrder: 0)], assets: [
                .init(id: "ton:native", networkID: "ton", reference: "native", name: "Toncoin", symbol: "TON", decimals: 9)])
        try await db.importWalletIfNeeded(.init(id: "ton", name: "Fixture", kind: "watchOnly", vaultReference: "ton", createdAt: 1),
            accounts: [.init(id: "ton", walletID: "ton", networkID: "ton", address: raw, derivationPath: "fixture")])
        let ton = try CheckReceiveSelection.holding(account: "ton", network: "ton", address: raw, reference: "native")
        let tonCopy = try await copy(ton, walletID: "ton", database: db)
        let presentation = try await db.receivePresentation(accountID: "ton", address: tonCopy.address.address)
        precondition(tonCopy.address.address == raw && tonCopy.payload != raw && tonCopy.payload == presentation.address,
                     "The full friendly address in the banner must match the sheet's QR payload")
        print("Passed receive preparation for four UTXO networks, Solana and TON, including copied address routing.")
    }
}
