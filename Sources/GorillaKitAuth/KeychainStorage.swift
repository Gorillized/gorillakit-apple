import Foundation
import Security

// Thin Keychain wrapper around `kSecClassGenericPassword`. Each item is
// keyed by `(service, account)` — `service` is taken from
// AuthConfig.keychainService, `account` is one of the SDK's known keys
// (see KeychainStorage.Account).
//
// Accessibility: every item is created with
// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so the credential
// is unreadable from a backup transferred to a new device but available
// to the app while the device is unlocked, which is the right tradeoff
// for an auth refresh token.
//
// Errors are surfaced as Swift errors (KeychainError) rather than raw
// OSStatus values so call sites can pattern-match.
internal struct KeychainStorage: Sendable {
    enum Account: String, Sendable {
        // The whole session as one JSON item (see TokenStore).
        case session = "gkit-auth.session"
        // One field per item: the layout before `session`, read once to
        // move an existing session across.
        case accessToken = "gkit-auth.accessToken"
        case accessExpiresAt = "gkit-auth.accessExpiresAt"
        case refreshToken = "gkit-auth.refreshToken"
        case principalID = "gkit-auth.principalId"
        case scopes = "gkit-auth.scopes"
        // Set once this service has been signed out of: from then on
        // the shared service is not read (TokenStore).
        case sharedDone = "gkit-auth.sharedDone"

        static let legacy: [Account] = [.accessToken, .accessExpiresAt, .refreshToken, .principalID, .scopes]
    }

    enum KeychainError: Error, Equatable {
        case unhandled(OSStatus)
    }

    let service: String
    let accessGroup: String?

    init(service: String, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    func write(_ value: Data, for account: Account) throws {
        var query = baseQuery(for: account)
        query[kSecValueData as String] = value
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            // Update path — SecItemUpdate rejects kSecAttrAccessible as an
            // attribute, so the update dictionary carries only the value.
            let update: [String: Any] = [kSecValueData as String: value]
            let updateStatus = SecItemUpdate(baseQuery(for: account) as CFDictionary, update as CFDictionary)
            if updateStatus != errSecSuccess {
                throw KeychainError.unhandled(updateStatus)
            }
        default:
            throw KeychainError.unhandled(status)
        }
    }

    func read(_ account: Account) throws -> Data? {
        var query = baseQuery(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unhandled(status)
        }
    }

    func delete(_ account: Account) throws {
        let status = SecItemDelete(baseQuery(for: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw KeychainError.unhandled(status)
        }
    }

    func deleteAll() throws {
        for a in [Account.session, Account.sharedDone] + Account.legacy {
            try delete(a)
        }
    }

    private func baseQuery(for account: Account) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue
        ]
        if let group = accessGroup {
            q[kSecAttrAccessGroup as String] = group
        }
        return q
    }
}
