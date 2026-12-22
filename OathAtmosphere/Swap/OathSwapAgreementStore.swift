import Foundation
import Security

/// One affirmative choice for Swap and Bridge on this device. The wallet-reset
/// credential allowlist deliberately excludes this service.
actor OathSwapAgreementStore {
    static let shared = OathSwapAgreementStore(namespace: OathInstallationSecurity.appNamespace)

    private let namespace: String
    private var accepted = false

    init(namespace: String) {
        self.namespace = namespace
    }

    private var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: namespace + ".swap-agreement",
         kSecAttrAccount as String: "accepted",
         kSecAttrSynchronizable as String: false]
    }

    func hasAccepted() throws -> Bool {
        if accepted { return true }
        let status = SecItemCopyMatching(identity as CFDictionary, nil)
        // Absence means the user still needs to decide. All other failures
        // remain retryable and cannot grant access to checkout.
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        accepted = true
        return true
    }

    func accept() throws {
        if accepted { return }
        var item = identity
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = Data([1])
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        accepted = true
    }
}
