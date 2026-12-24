import XCTest
@testable import GorillaKitAuth

// Task A.3 slice 5: the SDK configures itself from the project's config
// document (gkit.json, src/host/project/config.go) and sends the
// project's publishable key with every request to auth.
final class ConfigDocumentTests: XCTestCase {
    private var keychainService: String!
    private let projectID = UUID(uuidString: "0b7c2b1e-7a43-4c55-9d43-5a3f0e1c2d3b")!
    private let key = "gk_pub_abc123"

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    private var keychain: KeychainStorage {
        KeychainStorage(service: keychainService, accessGroup: nil)
    }

    // document is what the host returns from gkit.host.project.create:
    // the auth block is the host's url plus what auth's ensure returned.
    private func document(
        version: Any = 1,
        key: String? = "gk_pub_abc123",
        auth: [String: Any]? = nil,
        blocks extra: [String: Any] = [:]
    ) -> Data {
        var blocks: [String: Any] = extra
        blocks["auth"] = auth ?? [
            "url": "https://gk.example.test/auth",
            "project_id": projectID.uuidString.lowercased(),
            "issuer": "https://auth.example.test/v1/projects/\(projectID.uuidString.lowercased())",
            "jwks_url": "https://auth.example.test/v1/projects/\(projectID.uuidString.lowercased())/jwks.json",
            "base_url": "https://auth.example.test",
            "enabled_methods": ["apple", "password", "magic_link", "totp"],
            "passkey_rp_id": "example.test",
        ]
        var doc: [String: Any] = [
            "gkit_config_version": version,
            "host": "https://gk.example.test",
            "project": "bravo",
            "project_id": projectID.uuidString.lowercased(),
            "blocks": blocks,
        ]
        if let key { doc["publishable_key"] = key }
        return try! JSONSerialization.data(withJSONObject: doc)
    }

    private func makeClient(_ config: AuthConfig, passkey: PasskeyDriver = UnsupportedPasskeyDriver()) -> AuthClient {
        AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            passkeyDriver: passkey,
            keychain: keychain,
            clock: { Date() }
        )
    }

    private func config() throws -> AuthConfig {
        try AuthConfig(document: document(), keychainService: keychainService)
    }

    private func seed(access: String, expiresIn: TimeInterval, refresh: String) async throws {
        try await TokenStore(keychain: keychain).save(TokenSnapshot(
            accessToken: access,
            accessExpiresAt: Date().addingTimeInterval(expiresIn),
            refreshToken: refresh,
            principalID: UUID(),
            scopes: ["user"]
        ))
    }

    private func tokens(_ access: String, _ refresh: String) -> Data {
        encodeJSON(PostSessionRefreshResponse(accessToken: access, expiresIn: 900, refreshToken: refresh))
    }

    private func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: status, data: problemJSON(code: code), headers: ["Content-Type": "application/problem+json"])
    }

    // MARK: - Reading the document

    func testDocumentConfiguresTheClient() throws {
        let c = try config()
        XCTAssertEqual(c.baseURL.absoluteString, "https://gk.example.test/auth")
        XCTAssertEqual(c.publishableKey, key)
        XCTAssertEqual(c.projectID, projectID)
        XCTAssertEqual(c.webAuthnRPID, "example.test")
        XCTAssertEqual(c.enabledMethods, ["apple", "password", "magic_link", "totp"])
        XCTAssertEqual(c.enabledFactors, [.apple, .password, .magicLink])
        XCTAssertEqual(c.appleServiceID, "")
        XCTAssertEqual(c.keychainService, keychainService)
    }

    // A document from a host that does not add the block's url still
    // works from auth's own base_url.
    func testBaseURLWhenTheBlockHasNoURL() throws {
        let c = try AuthConfig(document: document(auth: ["base_url": "https://auth.example.test", "project_id": projectID.uuidString]))
        XCTAssertEqual(c.baseURL.absoluteString, "https://auth.example.test")
        XCTAssertNil(c.enabledMethods)
        XCTAssertEqual(c.enabledFactors, [.apple, .google, .passkey, .password, .magicLink], "none that needs setting up")
        XCTAssertEqual(c.webAuthnRPID, "")
    }

    // Other blocks' entries are not read, whatever their shape.
    func testOtherBlocksAreIgnored() throws {
        let c = try AuthConfig(document: document(blocks: ["survey": ["url": 7, "x": [1, 2]], "errors": "odd"]))
        XCTAssertEqual(c.baseURL.absoluteString, "https://gk.example.test/auth")
    }

    func testRefusesAnotherVersion() {
        XCTAssertThrowsError(try AuthConfig(document: document(version: 2))) { err in
            XCTAssertEqual(err as? AuthConfigError, .unsupportedVersion(2))
            XCTAssertTrue((err as? AuthConfigError)?.errorDescription?.contains("version 2") ?? false)
        }
        let unversioned = try! JSONSerialization.data(withJSONObject: ["blocks": ["auth": ["url": "https://a.test"]]])
        XCTAssertThrowsError(try AuthConfig(document: unversioned)) { err in
            guard case .invalid = err as? AuthConfigError else { return XCTFail("\(err)") }
        }
    }

    func testRefusesADocumentWithoutAuth() {
        let noAuth = try! JSONSerialization.data(withJSONObject: [
            "gkit_config_version": 1, "blocks": ["survey": ["url": "https://gk.example.test/survey"]],
        ])
        XCTAssertThrowsError(try AuthConfig(document: noAuth)) { err in
            XCTAssertEqual(err as? AuthConfigError, .noAuthBlock)
        }
        let noBlocks = try! JSONSerialization.data(withJSONObject: ["gkit_config_version": 1])
        XCTAssertThrowsError(try AuthConfig(document: noBlocks)) { err in
            XCTAssertEqual(err as? AuthConfigError, .noAuthBlock)
        }
    }

    func testRefusesASecretKey() {
        XCTAssertThrowsError(try AuthConfig(document: document(key: "gk_sec_oops"))) { err in
            XCTAssertEqual(err as? AuthConfigError, .notPublishable)
        }
    }

    func testRefusesMismatchedProjects() {
        let other = UUID().uuidString
        XCTAssertThrowsError(try AuthConfig(document: document(auth: ["url": "https://a.test", "project_id": other]))) { err in
            guard case .invalid = err as? AuthConfigError else { return XCTFail("\(err)") }
        }
    }

    func testRefusesAnAuthBlockWithoutAURL() {
        XCTAssertThrowsError(try AuthConfig(document: document(auth: ["project_id": projectID.uuidString]))) { err in
            guard case .invalid = err as? AuthConfigError else { return XCTFail("\(err)") }
        }
        XCTAssertThrowsError(try AuthConfig(document: document(auth: ["url": "not a url"]))) { err in
            guard case .invalid = err as? AuthConfigError else { return XCTFail("\(err)") }
        }
    }

    func testLoadReadsTheBundleResource() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try document().write(to: dir.appendingPathComponent("gkit.json"))
        let bundle = try XCTUnwrap(Bundle(path: dir.path))
        let c = try AuthConfig.load(bundle: bundle, keychainService: keychainService)
        XCTAssertEqual(c.publishableKey, key)
        XCTAssertThrowsError(try AuthConfig.load(resource: "missing", bundle: bundle)) { err in
            XCTAssertEqual(err as? AuthConfigError, .resourceNotFound("missing.json"))
        }
    }

    // MARK: - Requests

    // Every request to auth goes to the auth block's url with the
    // publishable key; a request to the app's own API does not get it.
    func testEveryRequestCarriesTheKeyAtTheBlocksURL() async throws {
        let principal = UUID()
        let beginBody = try JSONSerialization.data(withJSONObject: [
            "options": ["publicKey": ["challenge": "dGVzdC1jaGFsbGVuZ2U", "allowCredentials": []]],
        ])
        URLProtocolStub.reset { [self] request in
            switch request.url?.path {
            case "/auth/v1/sessions/password":
                return .init(statusCode: 200, data: encodeJSON(PostSessionPasswordResponse(
                    accessToken: "a1", expiresIn: 900, factorId: UUID(), principalId: principal, refreshToken: "r1")))
            case "/auth/v1/sessions/magic_link/request":
                return .init(statusCode: 202, data: Data())
            case "/auth/v1/factors/webauthn/assertion/begin":
                return .init(statusCode: 200, data: beginBody)
            case "/auth/v1/sessions/webauthn":
                return .init(statusCode: 200, data: encodeJSON(PostSessionWebAuthnResponse(
                    accessToken: "a2", expiresIn: 5, factorId: UUID(), principalId: principal, refreshToken: "r2")))
            case "/auth/v1/sessions/refresh":
                return .init(statusCode: 200, data: tokens("a3", "r3"))
            case "/auth/v1/sessions/revoke":
                return .init(statusCode: 200, data: Data(#"{"revoked_count":1}"#.utf8))
            case "/auth/v1/principal":
                return .init(statusCode: 200, data: Data(#"{"deleted_at":"2026-12-15T10:00:00Z","removed":true}"#.utf8))
            case "/me":
                return .init(statusCode: 200, data: Data())
            default:
                XCTFail("unexpected \(request.url?.absoluteString ?? "nil")")
                return .init(statusCode: 500, data: Data())
            }
        }
        let client = makeClient(try config(), passkey: FakePasskeyDriver())
        try await client.signInWithPassword(email: "a@example.test", password: "pw")
        try await client.requestMagicLink(email: "a@example.test")
        try await client.signInWithPasskey()
        // The passkey session's token expires within the leeway: this
        // refreshes.
        _ = try await client.getToken()
        _ = try await client.authorizedData(for: URLRequest(url: URL(string: "https://api.test/me")!))
        try await client.signOut()
        try await client.signInWithPassword(email: "a@example.test", password: "pw")
        try await client.deleteAccount()

        var seen = Set<String>()
        for r in URLProtocolStub.recordedRequests() {
            let url = try XCTUnwrap(r.url)
            if url.host == "api.test" {
                XCTAssertNil(r.value(forHTTPHeaderField: AuthConfig.projectKeyHeader), "the app's API got the key")
                continue
            }
            XCTAssertEqual(url.host, "gk.example.test", url.absoluteString)
            XCTAssertTrue(url.path.hasPrefix("/auth/v1/"), url.absoluteString)
            XCTAssertEqual(r.value(forHTTPHeaderField: AuthConfig.projectKeyHeader), key, url.path)
            seen.insert(url.path)
        }
        XCTAssertEqual(seen, [
            "/auth/v1/sessions/password", "/auth/v1/sessions/magic_link/request",
            "/auth/v1/factors/webauthn/assertion/begin", "/auth/v1/sessions/webauthn",
            "/auth/v1/sessions/refresh", "/auth/v1/sessions/revoke", "/auth/v1/principal",
        ])
    }

    // The config built by hand keeps working and sends no key.
    func testAConfigWithoutAKeySendsNone() async throws {
        URLProtocolStub.reset { _ in .init(statusCode: 202, data: Data()) }
        let client = makeClient(AuthConfig(baseURL: URL(string: "https://auth.test")!, keychainService: keychainService))
        try await client.requestMagicLink(email: "a@example.test")
        let r = try XCTUnwrap(URLProtocolStub.recordedRequests().first)
        XCTAssertNil(r.value(forHTTPHeaderField: AuthConfig.projectKeyHeader))
    }

    // MARK: - Errors

    // A resource server that could not confirm the session answers 401
    // E_AUTH_SESSION_UNCONFIRMED: refreshed once and sent again.
    func testSessionUnconfirmedRefreshesOnce() async throws {
        try await seed(access: "old", expiresIn: 900, refresh: "r1")
        let refreshes = AtomicInt()
        URLProtocolStub.reset { [self] request in
            if request.url?.path == "/auth/v1/sessions/refresh" {
                refreshes.increment()
                return .init(statusCode: 200, data: tokens("new", "r2"))
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer new" {
                return .init(statusCode: 200, data: Data("ok".utf8))
            }
            return problem(401, "E_AUTH_SESSION_UNCONFIRMED")
        }
        let client = makeClient(try config())
        let (data, http) = try await client.authorizedData(for: URLRequest(url: URL(string: "https://api.test/me")!))
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
        XCTAssertEqual(refreshes.value, 1)
        XCTAssertEqual(AuthErrorMapper.map(status: 401, code: "E_AUTH_SESSION_UNCONFIRMED"), .sessionUnconfirmed)
    }

    // Auth unable to check the session for a moment answers 503
    // E_AUTH_SESSION_CHECK_UNAVAILABLE: worth another try, not a sign-out.
    func testSessionCheckUnavailableIsRetryableAndKeepsTheSession() async throws {
        try await seed(access: "old", expiresIn: 10, refresh: "r1")
        URLProtocolStub.reset { [self] _ in problem(503, "E_AUTH_SESSION_CHECK_UNAVAILABLE") }
        let client = makeClient(try config())
        do {
            _ = try await client.getToken()
            XCTFail("expected sessionCheckUnavailable")
        } catch let err as AuthError {
            XCTAssertEqual(err, .sessionCheckUnavailable)
            XCTAssertTrue(err.isRetryable)
            XCTAssertFalse(err.endsSession)
        }
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.refreshToken, "r1")

        // The same answer from the app's API is handed back as it is.
        try await seed(access: "fresh", expiresIn: 900, refresh: "r1")
        let (_, http) = try await client.authorizedData(for: URLRequest(url: URL(string: "https://api.test/me")!))
        XCTAssertEqual(http.statusCode, 503)
        let still = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(still?.refreshToken, "r1")
    }

    func testRetryableErrors() {
        XCTAssertTrue(AuthError.network(code: -1009).isRetryable)
        XCTAssertTrue(AuthError.rateLimited(retryAfter: nil).isRetryable)
        XCTAssertTrue(AuthError.unexpectedStatus(status: 502, code: nil).isRetryable)
        XCTAssertFalse(AuthError.unexpectedStatus(status: 400, code: nil).isRetryable)
        XCTAssertFalse(AuthError.sessionRevoked.isRetryable)
        XCTAssertFalse(AuthError.sessionUnconfirmed.isRetryable)
    }

    // MARK: - Signing out

    // An expired access token is refreshed before the revocation, which
    // the server takes only from a signed-in caller, and the revocation
    // names the refresh token the refresh handed out.
    func testSignOutWithAnExpiredTokenStillEndsTheSessionOnTheServer() async throws {
        try await seed(access: "old", expiresIn: -60, refresh: "r1")
        let revoked = AtomicInt()
        URLProtocolStub.reset { [self] request in
            switch request.url?.path {
            case "/auth/v1/sessions/refresh":
                return .init(statusCode: 200, data: tokens("new", "r2"))
            case "/auth/v1/sessions/revoke":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                XCTAssertTrue(body.contains("r2"), body)
                revoked.increment()
                return .init(statusCode: 200, data: Data(#"{"revoked_count":1}"#.utf8))
            default:
                return .init(statusCode: 500, data: Data())
            }
        }
        let client = makeClient(try config())
        try await client.signOut()
        XCTAssertEqual(revoked.value, 1)
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertNil(stored)
    }

    // A revocation refused as unauthorised (the token was revoked or
    // not confirmed) is sent once more after a refresh.
    func testSignOutRetriesARefusedRevocationAfterARefresh() async throws {
        try await seed(access: "a", expiresIn: 900, refresh: "r1")
        let revoked = AtomicInt()
        URLProtocolStub.reset { [self] request in
            switch request.url?.path {
            case "/auth/v1/sessions/refresh":
                return .init(statusCode: 200, data: tokens("new", "r2"))
            case "/auth/v1/sessions/revoke":
                if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                    return problem(401, "E_UNAUTHORIZED")
                }
                revoked.increment()
                return .init(statusCode: 200, data: Data(#"{"revoked_count":1}"#.utf8))
            default:
                return .init(statusCode: 500, data: Data())
            }
        }
        let client = makeClient(try config())
        try await client.signOut()
        XCTAssertEqual(revoked.value, 1)
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertNil(stored)
    }
}
