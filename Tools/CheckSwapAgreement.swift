import Foundation
import Security

/// The unsigned macOS host uses the login Keychain. The iOS data-protection
/// Keychain requires a signed entitlement. Exercise the production reset and its
/// exact service allowlist against uniquely scoped host items.
private struct HostCleanup: OathInstallationCredentialClearing {
    let namespace: String

    func clear() throws {
        for service in OathInstallationKeychainCleanup(namespace: namespace).services {
            let status = SecItemDelete(query(service) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
    }

    func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }
}

@main private struct CheckSwapAgreement {
    static func main() async throws {
        let namespace = "org.oathwallet.tests." + UUID().uuidString
        let cleanup = HostCleanup(namespace: namespace)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(namespace)
        let marker = cleanup.query(namespace + ".swap-agreement")
        let wallet = cleanup.query(namespace + ".wallet-vault")

        defer {
            SecItemDelete(marker as CFDictionary)
            SecItemDelete(wallet as CFDictionary)
            try? FileManager.default.removeItem(at: folder)
        }
        let installation = OathInstallationSecurity(keys: OathInstallationKeyFile(directory: folder), credentials: cleanup)
        try installation.prepare()
        let first = OathSwapAgreementStore(namespace: namespace)
        let initial = try await first.hasAccepted()
        let reopenedAfterClose = try await OathSwapAgreementStore(namespace: namespace).hasAccepted()
        precondition(!initial && !reopenedAfterClose)

        try await first.accept()
        try await OathSwapAgreementStore(namespace: namespace).accept()
        let reopenedAfterAcceptance = try await OathSwapAgreementStore(namespace: namespace).hasAccepted()
        precondition(reopenedAfterAcceptance)

        var item = wallet
        item[kSecValueData as String] = Data([1])
        precondition(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
        try installation.reset()
        precondition(SecItemCopyMatching(wallet as CFDictionary, nil) == errSecItemNotFound)
        let afterReset = try await OathSwapAgreementStore(namespace: namespace).hasAccepted()
        precondition(afterReset)
        print("Passed first use, dismissal, persistence, idempotent acceptance and reset retention with scoped host Keychain items.")
    }
}
