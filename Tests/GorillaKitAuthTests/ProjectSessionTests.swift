import XCTest
@testable import GorillaKitAuth

// Task A.3 slice 5 review: each project keeps its own session in the
// keychain, and the config is strict about what it accepts.
final class ProjectSessionTests: XCTestCase {
    private let projectA = UUID(uuidString: "0b7c2b1e-7a43-4c55-9d43-5a3f0e1c2d3b")!
    private let projectB = UUID(uuidString: "7d7c2b1e-7a43-4c55-9d43-5a3f0e1c2d3b")!
    private var services: [String] = []

    override func tearDown() async throws {
        for s in services {
            try? KeychainStorage(service: s, accessGroup: nil).deleteAll()
        }
        services = []
        URLProtocolStub.clear()
    }

    private func keychain(_ name: String = #function) -> KeychainStorage {
        let s = uniqueKeychainService(name)
        services.append(s)
        return KeychainStorage(service: s, accessGroup: nil)
    }

    private func document(url: String = "https://gk.example.test/auth", key: String? = "gk_pub_abc") -> Data {
        var doc: [String: Any] = [
            "gkit_config_version": 1,
            "project_id": projectA.uuidString,
            "blocks": ["auth": ["url": url, "project_id": projectA.uuidString]],
        ]
        if let key { doc["publishable_key"] = key }
        return try! JSONSerialization.data(withJSONObject: doc)
    }

    // jwt is an unsigned token with claims: the SDK reads claims, it
    // never checks signatures.
    private func jwt(_ claims: [String: Any]) -> String {
        let header = Data(#"{"alg":"RS256"}"#.utf8).base64URLEncodedString()
        let body = try! JSONSerialization.data(withJSONObject: claims).base64URLEncodedString()
        return "\(header).\(body).sig"
    }

    private func snapshot(_ access: String, expiresIn: TimeInterval = 900) -> TokenSnapshot {
        TokenSnapshot(
            accessToken: access,
            accessExpiresAt: Date().addingTimeInterval(expiresIn),
            refreshToken: "r-old",
            principalID: UUID(),
            scopes: ["user"]
        )
    }

    // MARK: - A session per project

    func testDocumentKeepsTheProjectsSessionApart() throws {
        let c = try AuthConfig(document: document())
        XCTAssertEqual(c.keychainService, "com.gorillakit.auth." + projectA.uuidString.lowercased())
        XCTAssertEqual(c.sharedKeychainService, "com.gorillakit.auth")
        let given = try AuthConfig(document: document(), keychainService: "com.example.mine")
        XCTAssertEqual(given.keychainService, "com.example.mine")
        XCTAssertNil(given.sharedKeychainService)
        let byHand = AuthConfig(baseURL: URL(string: "https://auth.test")!)
        XCTAssertEqual(byHand.keychainService, "com.gorillakit.auth")
        XCTAssertNil(byHand.sharedKeychainService)
    }

    // A session kept before each project had its own service moves to
    // the project its token names (none: the default project), and only
    // there.
    func testSessionMovesFromTheSharedServiceOnlyIntoItsProject() async throws {
        let shared = keychain()
        try await TokenStore(keychain: shared).save(snapshot(jwt(["sub": "x"])))

        let inB = await TokenStore(keychain: keychain(), sharedKeychain: shared, project: projectB).load()
        XCTAssertNil(inB)
        XCTAssertNotNil(try shared.read(.session))

        let own = keychain()
        let inDefault = await TokenStore(keychain: own, sharedKeychain: shared, project: TokenClaims.defaultProject).load()
        XCTAssertEqual(inDefault?.refreshToken, "r-old")
        XCTAssertNil(try shared.read(.session))
        XCTAssertNotNil(try own.read(.session))

        try await TokenStore(keychain: shared).save(snapshot(jwt(["sub": "x", "gkit_project": projectB.uuidString.lowercased()])))
        let notA = await TokenStore(keychain: keychain(), sharedKeychain: shared, project: projectA).load()
        XCTAssertNil(notA)
        let b = await TokenStore(keychain: keychain(), sharedKeychain: shared, project: projectB).load()
        XCTAssertEqual(b?.refreshToken, "r-old")

        // Whose an opaque token is cannot be told: it stays.
        try await TokenStore(keychain: shared).save(snapshot("opaque"))
        let opaque = await TokenStore(keychain: keychain(), sharedKeychain: shared, project: TokenClaims.defaultProject).load()
        XCTAssertNil(opaque)
        XCTAssertNotNil(try shared.read(.session))
    }

    // Once the project's service has held a session or been signed out
    // of, the shared one is not read again: an extension still on an
    // older SDK writing there must not sign the person back in.
    func testSharedServiceIsNotReadAfterTheFirstSessionOrSignOut() async throws {
        let shared = keychain()
        let own = keychain()
        let old = snapshot(jwt(["sub": "x"]))
        try await TokenStore(keychain: shared).save(old)
        let store = TokenStore(keychain: own, sharedKeychain: shared, project: TokenClaims.defaultProject)
        let adopted = await store.load()
        XCTAssertEqual(adopted?.refreshToken, "r-old")
        try await store.clear()
        try await TokenStore(keychain: shared).save(old) // the extension writes again
        let afterSignOut = await TokenStore(keychain: own, sharedKeychain: shared, project: TokenClaims.defaultProject).load()
        XCTAssertNil(afterSignOut)

        // A project that signed in on its own never reads the shared one.
        let fresh = keychain()
        let s2 = TokenStore(keychain: fresh, sharedKeychain: shared, project: TokenClaims.defaultProject)
        try await s2.save(snapshot(jwt(["sub": "y"])))
        try await s2.clear()
        let none = await s2.load()
        XCTAssertNil(none)
    }

    #if canImport(SwiftUI)
    // AuthScreen shows the project's methods unless told otherwise.
    @MainActor
    func testAuthScreenDefaultsToTheProjectsMethods() throws {
        var config = AuthConfig(baseURL: URL(string: "https://auth.test")!)
        config.enabledMethods = ["password", "totp"]
        let client = AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            keychain: keychain(),
            clock: { Date() }
        )
        let fromConfig = AuthScreenViewModel(auth: client, onComplete: { _ in })
        XCTAssertEqual(fromConfig.methods, [.password])
        let given = AuthScreenViewModel(auth: client, methods: [.apple], onComplete: { _ in })
        XCTAssertEqual(given.methods, [.apple])
    }
    #endif

    // MARK: - Strict config

    func testAuthURLMustBeHTTPS() throws {
        XCTAssertThrowsError(try AuthConfig(document: document(url: "http://auth.example.test"))) { err in
            XCTAssertEqual(err as? AuthConfigError, .insecureURL("http://auth.example.test"))
        }
        for ok in ["http://localhost:8080/auth", "http://127.0.0.1:8080", "http://[::1]:8080"] {
            XCTAssertNoThrow(try AuthConfig(document: document(url: ok)), ok)
        }
    }

    func testPublishableKeyIsRequired() throws {
        XCTAssertThrowsError(try AuthConfig(document: document(key: nil))) { err in
            XCTAssertEqual(err as? AuthConfigError, .noPublishableKey)
        }
        XCTAssertEqual(try AuthConfig(document: document(key: nil), publishableKey: "gk_pub_given").publishableKey, "gk_pub_given")
        XCTAssertEqual(try AuthConfig(document: document(), publishableKey: "gk_pub_given").publishableKey, "gk_pub_given")
        XCTAssertThrowsError(try AuthConfig(document: document(key: nil), publishableKey: "gk_sec_oops")) { err in
            XCTAssertEqual(err as? AuthConfigError, .notPublishable)
        }
    }

    // A secret key in a config built by hand is never sent.
    func testHandBuiltSecretKeyIsNeverSent() async throws {
        URLProtocolStub.reset { _ in .init(statusCode: 202, data: Data()) }
        let client = AuthClient(
            config: AuthConfig(baseURL: URL(string: "https://auth.test")!, publishableKey: "gk_sec_oops"),
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            keychain: keychain(),
            clock: { Date() }
        )
        do {
            try await client.requestMagicLink(email: "a@example.test")
            XCTFail("expected notPublishable")
        } catch let err as AuthConfigError {
            XCTAssertEqual(err, .notPublishable)
        }
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    // The leeway is at most half the token's lifetime: a token that
    // lives a minute is not refreshed on every call.
    func testLeewayIsAtMostHalfTheLifetime() async throws {
        let kc = keychain()
        let now = Int(Date().timeIntervalSince1970)
        let token = jwt(["iat": now, "exp": now + 60])
        try await TokenStore(keychain: kc).save(snapshot(token, expiresIn: 60))
        URLProtocolStub.reset { _ in
            XCTFail("refreshed a token with a minute left of its minute")
            return .init(statusCode: 500, data: Data())
        }
        let client = AuthClient(
            config: AuthConfig(baseURL: URL(string: "https://auth.test")!, refreshLeeway: 60),
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            keychain: kc,
            clock: { Date() }
        )
        let got = try await client.getToken()
        XCTAssertEqual(got, token)
        XCTAssertEqual(AuthConfig(baseURL: URL(string: "https://a.test")!, refreshLeeway: 60).leeway(for: "opaque"), 60)
    }
}
