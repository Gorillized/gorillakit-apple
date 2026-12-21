import Foundation
@testable import GorillaKitAuth

// FakeAppleDriver lets tests inject a known identity-token / hashedNonce
// without spinning up the real ASAuthorizationController flow. The
// `signIn` block can be customised to assert on the hashedNonce
// produced by the SDK (closing the nonce-binding loop).
final class FakeAppleDriver: AppleSignInDriver, @unchecked Sendable {
    let identityToken: String
    let user: String
    let email: String?
    var observedHashedNonce: String?
    var authorizationCode: String? = nil
    var override: (@Sendable (String) async throws -> AppleIdentityResult)?

    init(identityToken: String = "fake.identity.token", user: String = "001234.abcdef", email: String? = nil) {
        self.identityToken = identityToken
        self.user = user
        self.email = email
    }

    func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
        if let o = override {
            return try await o(hashedNonce)
        }
        observedHashedNonce = hashedNonce
        return AppleIdentityResult(
            identityToken: identityToken,
            hashedNonce: hashedNonce,
            user: user,
            email: email,
            authorizationCode: authorizationCode
        )
    }
}

// Per-test in-memory keychain. Avoids polluting the runner's keychain
// (which on macOS is a system-wide store) and removes the need for
// matching kSecAttrAccessGroup setup. Implementation walks the same
// surface as KeychainStorage so tests can inject this in place.
//
// The KeychainStorage type used by AuthClient is a struct; this fake
// replaces it via an associated factory. To keep the SDK's surface
// minimal we expose KeychainStorage directly to AuthClient and let
// tests run it against the real keychain — but the Keychain test
// suite uses real KeychainStorage with a per-test `service` value to
// avoid cross-test contamination.

extension AuthConfig {
    // Test helper: build a config pointing at an arbitrary base URL with
    // a per-test keychain service so concurrent tests don't share items.
    static func test(baseURL: URL, keychainService: String, refreshLeeway: TimeInterval = 60) -> AuthConfig {
        AuthConfig(
            baseURL: baseURL,
            appleServiceID: "com.gorillakit.test",
            keychainService: keychainService,
            keychainAccessGroup: nil,
            refreshLeeway: refreshLeeway
        )
    }
}

// Deterministic clock that tests can advance.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }

    func set(_ d: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = d
    }
}

// Per-test unique keychain service name — defeats cross-test
// contamination on the real keychain without per-test setup.
func uniqueKeychainService(_ test: String = #function) -> String {
    "com.gorillakit.auth.test." + test + "." + UUID().uuidString
}

// JSON helpers.
func encodeJSON<T: Encodable>(_ value: T) -> Data {
    let enc = JSONEncoder()
    return try! enc.encode(value)
}

func decodeJSON<T: Decodable>(_ data: Data) throws -> T {
    try JSONDecoder().decode(T.self, from: data)
}

// Convenience to build a problem+json body matching the shared/errors
// shape: `{ "code": "...", "title": "...", "detail": "..." }`.
func problemJSON(code: String, message: String = "test") -> Data {
    let dict: [String: String] = ["code": code, "title": message, "detail": message]
    return try! JSONSerialization.data(withJSONObject: dict)
}
