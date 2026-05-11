import XCTest
@testable import GorillaKitAuth

final class AuthClientTests: XCTestCase {
    private var keychainService: String!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        // Clear any keychain residue so a leaked item doesn't pollute
        // unrelated tests on the same machine.
        let storage = KeychainStorage(service: keychainService, accessGroup: nil)
        try? storage.deleteAll()
        URLProtocolStub.clear()
    }

    func testSignInWithApplePersistsAndPublishesSession() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let appleResp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 900,
            principalId: principalID,
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/apple")
            return .init(statusCode: 200, data: encodeJSON(appleResp))
        }
        let driver = FakeAppleDriver()
        let client = makeClient(baseURL: baseURL, driver: driver)

        try await client.signInWithApple()

        // Nonce binding: the value the SDK sends to /v1/sessions/apple
        // must match what the SDK passed to the Apple driver.
        let recorded = URLProtocolStub.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        let req: PostSessionAppleRequest = try decodeJSON(recorded[0].httpBody ?? Data())
        XCTAssertEqual(req.identityToken, driver.identityToken)
        XCTAssertEqual(req.nonce, driver.observedHashedNonce)

        // Session is published.
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, principalID)
        XCTAssertEqual(s?.scopes, ["user"])
    }

    func testGetTokenReturnsCachedWhenFresh() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let resp = PostSessionAppleResponse(
            accessToken: "access-fresh",
            expiresIn: 3600, // 1h, well above leeway
            principalId: principalID,
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: encodeJSON(resp))
        }
        let client = makeClient(baseURL: baseURL)
        try await client.signInWithApple()
        // Subsequent getToken should NOT issue a network call.
        URLProtocolStub.reset { request in
            XCTFail("unexpected network call to \(request.url?.path ?? "?")")
            return .init(statusCode: 500, data: Data())
        }
        let token = try await client.getToken()
        XCTAssertEqual(token, "access-fresh")
    }

    func testGetTokenRefreshesNearExpiry() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let signInResp = PostSessionAppleResponse(
            accessToken: "access-old",
            expiresIn: 30, // less than 60s leeway → triggers refresh
            principalId: principalID,
            refreshToken: "refresh-old"
        )
        let refreshResp = PostSessionRefreshResponse(
            accessToken: "access-new",
            expiresIn: 900,
            refreshToken: "refresh-new"
        )
        let dispatcherCount = AtomicInt()
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            dispatcherCount.increment()
            if path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(signInResp))
            }
            if path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: encodeJSON(refreshResp))
            }
            XCTFail("unexpected path \(path)")
            return .init(statusCode: 500, data: Data())
        }
        let client = makeClient(baseURL: baseURL)
        try await client.signInWithApple()
        let token = try await client.getToken()
        XCTAssertEqual(token, "access-new")
        XCTAssertEqual(dispatcherCount.value, 2)
    }

    func testSignOutClearsKeychainAndDropsSession() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let resp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 900,
            principalId: UUID(),
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(resp))
            }
            // /v1/sessions/revoke
            let revokeResp = PostSessionRevokeResponse(revokedCount: 1)
            return .init(statusCode: 200, data: encodeJSON(revokeResp))
        }
        let client = makeClient(baseURL: baseURL)
        try await client.signInWithApple()
        try await client.signOut()
        let s = await MainActor.run { client.session }
        XCTAssertNil(s)

        // Subsequent getToken with no stored snapshot throws .noSession.
        do {
            _ = try await client.getToken()
            XCTFail("expected getToken to throw .noSession")
        } catch let e as AuthError {
            XCTAssertEqual(e, .noSession)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testRestoreSessionUsesCachedWhenFresh() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let resp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 3600,
            principalId: principalID,
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: encodeJSON(resp))
        }
        // Sign in to seed the keychain.
        let signedIn = makeClient(baseURL: baseURL)
        try await signedIn.signInWithApple()

        // New client (simulated app launch); shares the same keychain
        // service.
        URLProtocolStub.reset { request in
            XCTFail("restoreSession should not hit the network when cache is fresh: \(request.url?.path ?? "?")")
            return .init(statusCode: 500, data: Data())
        }
        let restored = makeClient(baseURL: baseURL)
        try await restored.restoreSession()
        let s = await MainActor.run { restored.session }
        XCTAssertEqual(s?.principalID, principalID)
    }

    func testRestoreSessionRefreshesWhenNearExpiry() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let signInResp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 5, // expired-ish
            principalId: principalID,
            refreshToken: "refresh-1"
        )
        let refreshResp = PostSessionRefreshResponse(
            accessToken: "access-2",
            expiresIn: 3600,
            refreshToken: "refresh-2"
        )
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(signInResp))
            }
            return .init(statusCode: 200, data: encodeJSON(refreshResp))
        }
        let signedIn = makeClient(baseURL: baseURL)
        try await signedIn.signInWithApple()

        // Now restore from a fresh client; it should refresh.
        let restored = makeClient(baseURL: baseURL)
        try await restored.restoreSession()
        let s = await MainActor.run { restored.session }
        XCTAssertEqual(s?.principalID, principalID)
        let token = try await restored.getToken()
        XCTAssertEqual(token, "access-2")
    }

    func testRestoreSessionRejectsOnReplay() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let signInResp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 5,
            principalId: UUID(),
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(signInResp))
            }
            return .init(
                statusCode: 401,
                data: problemJSON(code: "E_AUTH_REFRESH_REPLAY"),
                headers: ["Content-Type": "application/problem+json"]
            )
        }
        let signedIn = makeClient(baseURL: baseURL)
        try await signedIn.signInWithApple()

        let restored = makeClient(baseURL: baseURL)
        do {
            try await restored.restoreSession()
            XCTFail("expected refreshReplay")
        } catch let e as AuthError {
            XCTAssertEqual(e, .refreshReplay)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        // Replay → keychain cleared.
        let s = await MainActor.run { restored.session }
        XCTAssertNil(s)
    }

    func testGetTokenAfterRevokedSurfacesSessionRevoked() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let signInResp = PostSessionAppleResponse(
            accessToken: "access-1",
            expiresIn: 5,
            principalId: UUID(),
            refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(signInResp))
            }
            return .init(
                statusCode: 401,
                data: problemJSON(code: "E_AUTH_SESSION_REVOKED"),
                headers: ["Content-Type": "application/problem+json"]
            )
        }
        let client = makeClient(baseURL: baseURL)
        try await client.signInWithApple()
        do {
            _ = try await client.getToken()
            XCTFail("expected sessionRevoked")
        } catch let e as AuthError {
            XCTAssertEqual(e, .sessionRevoked)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    // MARK: - Helpers

    private func makeClient(baseURL: URL, driver: AppleSignInDriver = FakeAppleDriver()) -> AuthClient {
        let session = URLProtocolStub.makeSession()
        let config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        let keychain = KeychainStorage(service: config.keychainService, accessGroup: nil)
        return AuthClient(
            config: config,
            urlSession: session,
            appleDriver: driver,
            keychain: keychain,
            clock: { Date() }
        )
    }
}

// Small atomic counter for tests that need to count cross-actor events.
final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return n
    }
    func increment() {
        lock.lock()
        defer { lock.unlock() }
        n += 1
    }
}
