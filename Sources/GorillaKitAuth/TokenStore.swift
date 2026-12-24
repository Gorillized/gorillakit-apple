import Foundation

// Snapshot of the persisted auth state. Mirrors what AuthClient writes
// to the keychain on every session creation / refresh / restore.
internal struct TokenSnapshot: Sendable, Equatable, Codable {
    let accessToken: String
    let accessExpiresAt: Date
    let refreshToken: String
    let principalID: UUID
    let scopes: [String]
}

// SignInMoments puts the sign-ins and sign-outs of a client in order, by
// when each was called. A sign-out ends the sign-ins called before it,
// and none called after.
internal final class SignInMoments: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0
    private var ended = 0

    func next() -> Int {
        lock.withLock {
            last += 1
            return last
        }
    }

    // signOut is the moment of a sign-out called now.
    func signOut() -> Int {
        lock.withLock {
            last += 1
            ended = last
            return last
        }
    }

    // end ends the sign-ins called before `moment`.
    func end(before moment: Int) {
        lock.withLock { ended = max(ended, moment) }
    }

    func hasEnded(_ moment: Int) -> Bool {
        lock.withLock { moment <= ended }
    }
}

// Keychain-backed storage actor for the snapshot. All disk-touching
// operations serialize through here so concurrent getToken / refresh /
// signOut callers cannot interleave a partial write.
//
// Storage layout: the whole snapshot is one keychain item
// (KeychainStorage.Account.session), so a save either lands whole or not
// at all. Earlier versions kept each field in its own item, and a save
// interrupted between items left a refresh token from one session next
// to an access token from another. load() moves such a session into the
// single item and deletes the old items.
internal actor TokenStore {
    private let keychain: KeychainStorage
    // sharedKeychain is where every project's session was kept before
    // each project had its own service; project is this store's project.
    private let sharedKeychain: KeychainStorage?
    private let project: UUID?

    init(keychain: KeychainStorage, sharedKeychain: KeychainStorage? = nil, project: UUID? = nil) {
        self.keychain = keychain
        self.sharedKeychain = sharedKeychain
        self.project = project
    }

    func load() -> TokenSnapshot? {
        let data: Data?
        do {
            data = try keychain.read(.session)
        } catch {
            // The keychain could not be read (locked, for one). Do not
            // fall back to the old items: that could save an older
            // session over a newer one.
            return nil
        }
        if let data {
            return try? Self.decoder.decode(TokenSnapshot.self, from: data)
        }
        guard let legacy = loadLegacy() else {
            return adoptShared()
        }
        // Move the session to the single item; if that fails, keep using
        // the old items and try again next time.
        if (try? save(legacy)) != nil {
            try? deleteLegacy()
        }
        return legacy
    }

    // adoptShared moves a session from the shared service when its
    // access token says it is this project's (a token issued before
    // projects is the default project's). Any other stays where it is.
    // Once this service has been signed out of (clear(), also on a
    // session the server ended), the shared one is not read again; while
    // this service holds a session, load() does not get here: an app extension still on an older
    // SDK keeps writing there, and its session must not come back after
    // a sign-out.
    private func adoptShared() -> TokenSnapshot? {
        guard let shared = sharedKeychain, let project,
              (try? keychain.read(.sharedDone)) == nil,
              let data = try? shared.read(.session),
              let snapshot = try? Self.decoder.decode(TokenSnapshot.self, from: data),
              TokenClaims(snapshot.accessToken)?.project == project else {
            return nil
        }
        if (try? save(snapshot)) != nil {
            try? shared.delete(.session)
        }
        return snapshot
    }

    // revision counts the changes this client made to the stored
    // session. What is published carries the revision it was read at, so
    // that an older state never lands on top of a newer one.
    private(set) var revision = 0
    // began is when the sign-in that opened the stored session began;
    // zero for one this client found in the keychain.
    private var began = 0

    // current is the stored session and the revision it is of.
    func current() -> (snapshot: TokenSnapshot?, revision: Int) {
        (load(), revision)
    }

    // save for the session a sign-in opened: nil, and nothing saved,
    // when someone signed out after that sign-in began.
    func save(_ snapshot: TokenSnapshot, began moment: Int, in moments: SignInMoments) throws
        -> (revision: Int, earlier: (snapshot: TokenSnapshot?, began: Int))? {
        guard !moments.hasEnded(moment) else { return nil }
        let earlier = (load(), began)
        try save(snapshot)
        began = moment
        revision += 1
        return (revision, earlier)
    }

    // undo takes back a save whose sign-in turned out to be let go: what
    // was stored before it is stored again, unless something newer is.
    func undo(_ snapshot: TokenSnapshot, to earlier: (snapshot: TokenSnapshot?, began: Int)) -> Int? {
        guard load()?.refreshToken == snapshot.refreshToken else { return nil }
        if let before = earlier.snapshot {
            try? save(before)
        } else {
            try? clear()
        }
        began = earlier.began
        revision += 1
        return revision
    }

    // replace saves what a refresh returned, only while the stored
    // session is still the one whose refresh token was sent.
    func replace(_ refreshToken: String, with snapshot: TokenSnapshot) throws -> Int? {
        guard load()?.refreshToken == refreshToken else { return nil }
        try save(snapshot)
        revision += 1
        return revision
    }

    // take removes the stored session for a sign-out called at
    // `moment` and returns it. Nil when a sign-in begun after that has
    // opened a session already: that one stays. `failure` is the
    // keychain refusing to forget it.
    func take(at moment: Int) -> (snapshot: TokenSnapshot?, revision: Int, failure: Error?)? {
        guard began < moment else { return nil }
        let snapshot = load()
        var failure: Error?
        do { try clear() } catch { failure = error }
        revision += 1
        return (snapshot, revision, failure)
    }

    // clear(where:) is for a session the server has ended: it goes only
    // if it is still the stored one.
    func clear(where isOver: (TokenSnapshot) -> Bool) -> (revision: Int, failure: Error?)? {
        guard let snapshot = load(), isOver(snapshot) else { return nil }
        var failure: Error?
        do { try clear() } catch { failure = error }
        revision += 1
        return (revision, failure)
    }

    func save(_ snapshot: TokenSnapshot) throws {
        try keychain.write(try Self.encoder.encode(snapshot), for: .session)
    }

    func clear() throws {
        try keychain.delete(.session)
        try deleteLegacy()
        markSharedDone()
    }

    private func markSharedDone() {
        if sharedKeychain != nil {
            try? keychain.write(Data([1]), for: .sharedDone)
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    // loadLegacy reads a session saved one field per item. A missing or
    // unreadable field means there is no usable session.
    private func loadLegacy() -> TokenSnapshot? {
        guard let accessData = try? keychain.read(.accessToken),
              let accessToken = String(data: accessData, encoding: .utf8),
              let expiresData = try? keychain.read(.accessExpiresAt),
              let expiresStr = String(data: expiresData, encoding: .utf8),
              let expiresEpoch = TimeInterval(expiresStr),
              let refreshData = try? keychain.read(.refreshToken),
              let refreshToken = String(data: refreshData, encoding: .utf8),
              let principalData = try? keychain.read(.principalID),
              let principalStr = String(data: principalData, encoding: .utf8),
              let principalID = UUID(uuidString: principalStr),
              let scopesData = try? keychain.read(.scopes)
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
    }

    private func deleteLegacy() throws {
        for a in KeychainStorage.Account.legacy {
            try keychain.delete(a)
        }
    }
}
