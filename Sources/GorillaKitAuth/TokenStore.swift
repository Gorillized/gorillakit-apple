import Foundation

// Snapshot of the persisted auth state. Mirrors what AuthClient writes
// to the keychain on every session creation / refresh / restore.
internal struct TokenSnapshot: Sendable, Equatable {
    let accessToken: String
    let accessExpiresAt: Date
    let refreshToken: String
    let principalID: UUID
    let scopes: [String]
}

// Keychain-backed storage actor for the snapshot. All disk-touching
// operations serialize through here so concurrent getToken / refresh /
// signOut callers cannot interleave a partial write.
//
// Storage layout: each TokenSnapshot field lives in a separate keychain
// item (see KeychainStorage.Account). Reading an inconsistent on-disk
// state — e.g., an access token without an expiry — surfaces as
// `nil` from `load()` rather than a partial snapshot, which the
// AuthClient interprets as "no session".
internal actor TokenStore {
    private let keychain: KeychainStorage

    init(keychain: KeychainStorage) {
        self.keychain = keychain
    }

    func load() -> TokenSnapshot? {
        do {
            guard let accessData = try keychain.read(.accessToken),
                  let accessToken = String(data: accessData, encoding: .utf8),
                  let expiresData = try keychain.read(.accessExpiresAt),
                  let expiresStr = String(data: expiresData, encoding: .utf8),
                  let expiresEpoch = TimeInterval(expiresStr),
                  let refreshData = try keychain.read(.refreshToken),
                  let refreshToken = String(data: refreshData, encoding: .utf8),
                  let principalData = try keychain.read(.principalID),
                  let principalStr = String(data: principalData, encoding: .utf8),
                  let principalID = UUID(uuidString: principalStr),
                  let scopesData = try keychain.read(.scopes)
            else {
                return nil
            }
            let scopes = (try? JSONDecoder().decode([String].self, from: scopesData)) ?? []
            return TokenSnapshot(
                accessToken: accessToken,
                accessExpiresAt: Date(timeIntervalSince1970: expiresEpoch),
                refreshToken: refreshToken,
                principalID: principalID,
                scopes: scopes
            )
        } catch {
            return nil
        }
    }

    func save(_ snapshot: TokenSnapshot) throws {
        try keychain.write(Data(snapshot.accessToken.utf8), for: .accessToken)
        try keychain.write(
            Data(String(snapshot.accessExpiresAt.timeIntervalSince1970).utf8),
            for: .accessExpiresAt
        )
        try keychain.write(Data(snapshot.refreshToken.utf8), for: .refreshToken)
        try keychain.write(Data(snapshot.principalID.uuidString.utf8), for: .principalID)
        try keychain.write(try JSONEncoder().encode(snapshot.scopes), for: .scopes)
    }

    func clear() throws {
        try keychain.deleteAll()
    }
}
