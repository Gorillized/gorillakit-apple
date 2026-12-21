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

        // Nonce binding: Apple is given the hash, the server is given
        // the raw nonce, and the hash of what the server got is what
        // Apple got. The hash itself must never be what is posted.
        let recorded = URLProtocolStub.recordedRequests()
        XCTAssertEqual(recorded.count, 1)
        let req: PostSessionAppleRequest = try decodeJSON(recorded[0].httpBody ?? Data())
        XCTAssertEqual(req.identityToken, driver.identityToken)
        let givenToApple = try XCTUnwrap(driver.observedHashedNonce)
        XCTAssertNotEqual(req.nonce, givenToApple)
        XCTAssertEqual(NonceGenerator.hashSHA256Hex(req.nonce), givenToApple)

        // Session is published.
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, principalID)
        XCTAssertEqual(s?.scopes, ["user"])
    }

    // The server computes the same hash (apple.HashNonce in Go, which
    // has the same test vector). If the two ever disagree, every Apple
    // sign-in fails, so the encoding is pinned on both sides.
    func testNonceHashIsLowercaseHexSHA256() {
        XCTAssertEqual(
            NonceGenerator.hashSHA256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        let nonce = NonceGenerator.make()
        XCTAssertEqual(nonce.hashed, NonceGenerator.hashSHA256Hex(nonce.raw))
        XCTAssertNotEqual(NonceGenerator.make().raw, nonce.raw)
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

    // An account with an authenticator: Apple sign-in throws
    // mfaRequired, and completing it sends the same Apple credential
    // again with the code, without a second Apple sheet.
    func testAppleSignInWithAnAuthenticatorCompletesWithTheCode() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let okResp = PostSessionAppleResponse(
            accessToken: "access-1", expiresIn: 900,
            principalId: principalID, refreshToken: "refresh-1"
        )
        URLProtocolStub.reset { request in
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            switch body?["mfa_code"] as? String {
            case "123456":
                return .init(statusCode: 200, data: encodeJSON(okResp))
            case .some:
                return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_MFA_INVALID"),
                             headers: ["Content-Type": "application/problem+json"])
            case .none:
                return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                             headers: ["Content-Type": "application/problem+json"])
            }
        }
        let driver = FakeAppleDriver()
        driver.authorizationCode = "apple-code"
        let client = makeClient(baseURL: baseURL, driver: driver)

        do {
            try await client.signInWithApple()
            XCTFail("signed in without the code")
        } catch AuthError.mfaRequired {
            // expected
        }
        let hashedFirst = driver.observedHashedNonce

        do {
            try await client.completeSignInWithApple(mfaCode: "000000")
            XCTFail("signed in with a wrong code")
        } catch AuthError.mfaInvalid {
            // expected; the credential is kept for another try
        }
        try await client.completeSignInWithApple(mfaCode: "123456")

        XCTAssertEqual(driver.observedHashedNonce, hashedFirst, "the Apple sheet was shown again")
        let recorded = URLProtocolStub.recordedRequests()
        XCTAssertEqual(recorded.count, 3)
        // Apple's authorization code goes with every try: the server
        // redeems it only once the sign-in succeeds.
        for request in recorded {
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            XCTAssertEqual(body?["authorization_code"] as? String, "apple-code")
        }
        let first: PostSessionAppleRequest = try decodeJSON(recorded[0].httpBody ?? Data())
        let last: PostSessionAppleRequest = try decodeJSON(recorded[2].httpBody ?? Data())
        XCTAssertEqual(last.identityToken, first.identityToken)
        XCTAssertEqual(last.nonce, first.nonce)
        XCTAssertEqual(last.mfaCode, "123456")
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, principalID)

        do {
            try await client.completeSignInWithApple(mfaCode: "123456")
            XCTFail("completed a sign-in that was already done")
        } catch AuthError.malformedRequest {
            // expected: nothing is waiting for a code any more
        }
    }

    func testAppleSignInWaitingForTheCodeEndsAtSignOut() async throws {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/apple" {
                return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                             headers: ["Content-Type": "application/problem+json"])
            }
            return .init(statusCode: 200, data: Data())
        }
        let client = makeClient(baseURL: URL(string: "https://auth.test")!)
        do {
            try await client.signInWithApple()
            XCTFail("signed in without the code")
        } catch AuthError.mfaRequired {
            // expected
        }
        try await client.signOut()
        do {
            try await client.completeSignInWithApple(mfaCode: "123456")
            XCTFail("the Apple credential outlived sign-out")
        } catch AuthError.malformedRequest {
            // expected
        }
    }

    func testCompleteSignInWithAppleWithNothingWaiting() async throws {
        let client = makeClient(baseURL: URL(string: "https://auth.test")!)
        do {
            try await client.completeSignInWithApple(mfaCode: "123456")
            XCTFail("expected malformedRequest")
        } catch AuthError.malformedRequest {
            XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
        }
    }

    func testRedeemMagicLinkSendsTheCode() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let resp = PostMagicLinkRedeemResponse(
            accessToken: "a", expiresIn: 900, kind: "signin",
            principalId: UUID(), refreshToken: "r"
        )
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: encodeJSON(resp)) }
        let client = makeClient(baseURL: baseURL)

        try await client.redeemMagicLink(token: "link-token", mfaCode: "123456")

        let req: PostMagicLinkRedeemRequest = try decodeJSON(
            URLProtocolStub.recordedRequests().first?.httpBody ?? Data())
        XCTAssertEqual(req.token, "link-token")
        XCTAssertEqual(req.mfaCode, "123456")
    }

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
