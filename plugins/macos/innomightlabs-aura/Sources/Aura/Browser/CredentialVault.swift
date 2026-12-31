import Foundation
import Security

/// A site's sign-in. It prints and reflects as redacted, so it cannot end up in a log by being
/// interpolated or dumped, and it is deliberately not `Codable`.
struct Credential: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let username: String
    let password: String
    /// Anything else the form asked for, by its label, such as a workspace.
    var others: [String: String] = [:]
    /// Codes that are good once. Typed into the form and never saved.
    var oneTime: [String: String] = [:]

    var description: String { "Credential(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Saved sign-ins, one per host. The host is read from the browser, never typed by a person or
/// supplied by a storyboard.
protocol CredentialStoring: Sendable {
    func credential(for host: String) throws -> Credential?
    func save(_ credential: Credential, for host: String) throws
    func forget(host: String) throws
}

enum CredentialStoreError: Error, LocalizedError {
    case keychain(OSStatus)

    var errorDescription: String? {
        guard case .keychain(let status) = self else { return nil }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The Keychain could not be used: \(reason)."
    }
}

/// The login Keychain. Only Aura reads its items without macOS asking the person first.
///
/// The stricter data protection keychain was tried and refused (errSecMissingEntitlement): it
/// needs a provisioning profile this app's development signing does not have.
struct KeychainCredentialStore: CredentialStoring {
    var service = "com.innomightlabs.aura.signin"

    private struct Stored: Codable {
        let username: String
        let password: String
        var others: [String: String]?
    }

    private func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: host]
    }

    func credential(for host: String) throws -> Credential? {
        var lookup = query(host)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            throw CredentialStoreError.keychain(status)
        }
        return Credential(username: stored.username, password: stored.password, others: stored.others ?? [:])
    }

    func save(_ credential: Credential, for host: String) throws {
        try forget(host: host)
        var attributes = query(host)
        attributes[kSecAttrLabel as String] = "Aura sign-in for \(host)"
        attributes[kSecValueData as String] = try JSONEncoder().encode(
            Stored(username: credential.username, password: credential.password,
                   others: credential.others.isEmpty ? nil : credential.others)
        )
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
    }

    func forget(host: String) throws {
        let status = SecItemDelete(query(host) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychain(status)
        }
    }
}
