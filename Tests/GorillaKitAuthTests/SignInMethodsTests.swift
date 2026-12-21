import XCTest
@testable import GorillaKitAuth

// The signed-in person's ways in: listing, linking Apple and Google,
// adding an email address with its code, adding a passkey, removing one.
final class SignInMethodsTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!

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

    private func makeClient(
        apple: FakeAppleDriver = FakeAppleDriver(),
        passkey: FakePasskeyDriver = FakePasskeyDriver()
    ) -> AuthClient {
        let config = AuthConfig(
            baseURL: baseURL,
            appleServiceID: "com.gorillakit.test",
            webAuthnRPID: "auth.test",
            publishableKey: "gk_pub_test",
            keychainService: keychainService,
            keychainAccessGroup: nil
        )
        return AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: apple,
            passkeyDriver: passkey,
            keychain: keychain,
            clock: { Date() }
        )
    }

    @discardableResult
    private func seed(access: String = "a", refresh: String = "r") async throws -> TokenSnapshot {
        let snap = TokenSnapshot(
            accessToken: access,
            accessExpiresAt: Date().addingTimeInterval(900),
            refreshToken: refresh,
            principalID: UUID(),
            scopes: ["user"]
        )
        try await TokenStore(keychain: keychain).save(snap)
        return snap
    }

    private static let problemHeaders = ["Content-Type": "application/problem+json"]

    private static func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: status, data: problemJSON(code: code), headers: Self.problemHeaders)
    }

    private func body(_ request: URLRequest) -> [String: String] {
        let obj = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return (obj as? [String: String]) ?? [:]
    }

    private static func linked(_ id: UUID, _ kind: String) -> Data {
        encodeJSON(LinkedFactorResponse(factorId: id, kind: kind))
    }

    // MARK: - Request shapes

    func testListSendsTheTokenAndReadsTheMethods() async throws {
        try await seed()
        let id = UUID()
        URLProtocolStub.reset { request in
            let json = """
            {"methods":[{"kind":"email","email":"pat@example.com","verified":true},
            {"kind":"passkey","factor_id":"\(id.uuidString.lowercased())",
             "created_at":"2026-12-18T10:00:00.123456Z","last_used_at":"2026-12-18T11:00:00Z"}]}
            """
            return .init(statusCode: 200, data: Data(json.utf8))
        }
        let methods = try await makeClient().listSignInMethods()

        let req = try XCTUnwrap(URLProtocolStub.recordedRequests().first)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/v1/factors")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer a")
        XCTAssertEqual(req.value(forHTTPHeaderField: AuthConfig.projectKeyHeader), "gk_pub_test")
        XCTAssertNil(req.httpBody)
        XCTAssertEqual(methods.map(\.kind), ["email", "passkey"])
        XCTAssertEqual(methods[0].email, "pat@example.com")
        XCTAssertEqual(methods[0].verified, true)
        XCTAssertNil(methods[0].factorId)
        XCTAssertEqual(methods[1].factorId, id)
        XCTAssertNotNil(methods[1].createdAt)
        XCTAssertNotNil(methods[1].lastUsedAt)
    }

    func testLinkAppleSendsTheTokenAndAFreshRawNonce() async throws {
        try await seed()
        let id = UUID()
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/factors/apple")
            return .init(statusCode: 200, data: Self.linked(id, "apple"))
        }
        let apple = FakeAppleDriver(identityToken: "apple.id.token")
        let client = makeClient(apple: apple)

        let got = try await client.linkApple()
        let first = apple.observedHashedNonce
        try await client.linkApple()

        XCTAssertEqual(got, id)
        let reqs = URLProtocolStub.recordedRequests()
        XCTAssertEqual(reqs.count, 2)
        XCTAssertEqual(reqs[0].httpMethod, "POST")
        XCTAssertEqual(reqs[0].value(forHTTPHeaderField: "Authorization"), "Bearer a")
        let sent = body(reqs[0])
        XCTAssertEqual(sent["identity_token"], "apple.id.token")
        // The server gets the raw nonce; Apple got its hash.
        let raw = try XCTUnwrap(sent["nonce"])
        XCTAssertEqual(NonceGenerator.hashSHA256Hex(raw), first)
        XCTAssertNotEqual(raw, first)
        XCTAssertNotEqual(body(reqs[1])["nonce"], raw, "each link needs a new nonce")
    }

    func testLinkAppleSignedOutShowsNoAppleSheet() async throws {
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        let apple = FakeAppleDriver()
        do {
            try await makeClient(apple: apple).linkApple()
            XCTFail("expected noSession")
        } catch AuthError.noSession {}
        XCTAssertNil(apple.observedHashedNonce)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    func testLinkGooglePostsTheTokenAndTheRawNonce() async throws {
        try await seed()
        let id = UUID()
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: Self.linked(id, "google")) }
        let got = try await makeClient().linkGoogle(idToken: "google.id.token", nonce: "raw-nonce")
        XCTAssertEqual(got, id)
        let req = try XCTUnwrap(URLProtocolStub.recordedRequests().first)
        XCTAssertEqual(req.url?.path, "/v1/factors/google")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer a")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(body(req), ["id_token": "google.id.token", "nonce": "raw-nonce"])
    }

    // Adding an address and confirming it never signs in: whatever the
    // answer carries, the stored and published session stay as they were.
    func testAddingAndConfirmingAnEmailNeverChangesTheSession() async throws {
        let before = try await seed()
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/factors/email":
                return .init(statusCode: 202, data: Data())
            case "/v1/factors/email/confirm":
                let json = #"{"email":"pat@example.com","verified":true,"access_token":"other","refresh_token":"other","expires_in":900,"principal_id":"9b2c6f3e-1d7a-4c55-9a0e-2f1c3b4d5e6f"}"#
                return .init(statusCode: 200, data: Data(json.utf8))
            default:
                XCTFail("unexpected \(request.url?.path ?? "")")
                return .init(statusCode: 500, data: Data())
            }
        }
        let client = makeClient()
        try await client.addEmail("  pat@example.com ")
        let email = try await client.confirmEmail(code: " 123 456 ")

        XCTAssertEqual(email, "pat@example.com")
        let reqs = URLProtocolStub.recordedRequests()
        XCTAssertEqual(body(reqs[0]), ["email": "pat@example.com"])
        XCTAssertEqual(body(reqs[1]), ["code": "123456"])
        XCTAssertEqual(reqs.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer a", "Bearer a"])
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.accessToken, before.accessToken)
        XCTAssertEqual(stored?.refreshToken, before.refreshToken)
        XCTAssertEqual(stored?.principalID, before.principalID)
        let published = await MainActor.run { client.session }
        XCTAssertNil(published, "confirming an address published a session")
    }

    func testRemoveSendsADeleteForTheFactor() async throws {
        try await seed()
        URLProtocolStub.reset { _ in .init(statusCode: 204, data: Data()) }
        let id = UUID()
        try await makeClient().removeSignInMethod(factorID: id)
        let req = try XCTUnwrap(URLProtocolStub.recordedRequests().first)
        XCTAssertEqual(req.httpMethod, "DELETE")
        XCTAssertEqual(req.url?.path, "/v1/factors/\(id.uuidString.lowercased())")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer a")
    }

    func testEnrollPasskeyRunsTheRegistrationWithTheToken() async throws {
        try await seed()
        let id = UUID()
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer a")
            if request.url?.path == "/v1/factors/webauthn/registration/begin" {
                return .init(statusCode: 200, data: Self.registrationBegin)
            }
            return .init(statusCode: 200, data: encodeJSON(FactorRegistrationFinishResponse(factorId: id)))
        }
        let driver = FakePasskeyDriver()
        let got = try await makeClient(passkey: driver).enrollPasskey(displayName: "pat@example.com")
        XCTAssertEqual(got, id)
        XCTAssertEqual(driver.registerObservedUserName, "pat@example.com")
        XCTAssertEqual(driver.registerObservedRPID, "auth.test")
    }

    private static let registrationBegin = try! JSONSerialization.data(withJSONObject: [
        "options": ["publicKey": [
            "challenge": "Y2hhbGxlbmdlLWJ5dGVz",
            "user": ["id": "dXNlci1pZA", "name": "pat", "displayName": "pat"],
        ]],
    ])

    // MARK: - A refused token is refreshed once

    func testEveryCallRefreshesOnceAfterARefusedToken() async throws {
        let calls: [(String, (AuthClient) async throws -> Void)] = [
            ("list", { _ = try await $0.listSignInMethods() }),
            ("apple", { try await $0.linkApple() }),
            ("google", { try await $0.linkGoogle(idToken: "g", nonce: "n") }),
            ("addEmail", { try await $0.addEmail("pat@example.com") }),
            ("confirmEmail", { try await $0.confirmEmail(code: "123456") }),
            ("remove", { try await $0.removeSignInMethod(factorID: UUID()) }),
        ]
        for (name, call) in calls {
            try? keychain.deleteAll()
            try await seed(access: "old", refresh: "r1")
            URLProtocolStub.reset { request in
                switch request.url?.path {
                case "/v1/sessions/refresh":
                    return .init(statusCode: 200, data: encodeJSON(
                        PostSessionRefreshResponse(accessToken: "new", expiresIn: 900, refreshToken: "r2")))
                default:
                    guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new" else {
                        return .init(statusCode: 401, data: problemJSON(code: "E_UNAUTHORIZED"),
                                     headers: ["Content-Type": "application/problem+json"])
                    }
                    let ok: String
                    switch request.url?.path {
                    case "/v1/factors": ok = #"{"methods":[]}"#
                    case "/v1/factors/email/confirm": ok = #"{"email":"pat@example.com","verified":true}"#
                    default: ok = #"{"factor_id":"9b2c6f3e-1d7a-4c55-9a0e-2f1c3b4d5e6f","kind":"x"}"#
                    }
                    return .init(statusCode: 200, data: Data(ok.utf8))
                }
            }
            do {
                try await call(makeClient())
            } catch {
                XCTFail("\(name): \(error)")
                continue
            }
            let reqs = URLProtocolStub.recordedRequests()
            XCTAssertEqual(reqs.map { $0.url?.path == "/v1/sessions/refresh" }, [false, true, false], name)
            XCTAssertEqual(reqs.first?.httpBody, reqs.last?.httpBody, "\(name): the retry sent another body")
            XCTAssertEqual(reqs.last?.httpMethod, reqs.first?.httpMethod, name)
        }
    }

    // A second refusal is thrown, not retried again.
    func testARefusedTokenIsRetriedOnlyOnce() async throws {
        try await seed(access: "old", refresh: "r1")
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: encodeJSON(
                    PostSessionRefreshResponse(accessToken: "new", expiresIn: 900, refreshToken: "r2")))
            }
            return .init(statusCode: 401, data: problemJSON(code: "E_UNAUTHORIZED"),
                         headers: ["Content-Type": "application/problem+json"])
        }
        do {
            _ = try await makeClient().listSignInMethods()
            XCTFail("expected unauthorized")
        } catch AuthError.unauthorized {}
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, 3)
    }

    // Every refusal of the token is refreshed once: auth's own, a
    // session a server could not confirm, and a bare 401 (a proxy's).
    // A 401 with a code about something else is not.
    func testWhichRefusalsAreRefreshed() async throws {
        let refusals: [(String, URLProtocolStub.StubbedResponse, Bool)] = [
            ("E_UNAUTHORIZED", Self.problem(401, "E_UNAUTHORIZED"), true),
            ("E_AUTH_SESSION_UNCONFIRMED", Self.problem(401, "E_AUTH_SESSION_UNCONFIRMED"), true),
            ("bare 401", .init(statusCode: 401, data: Data(), headers: [:]), true),
            ("E_AUTH_GOOGLE_TOKEN_INVALID", Self.problem(401, "E_AUTH_GOOGLE_TOKEN_INVALID"), false),
            ("E_SOMETHING_ELSE", Self.problem(401, "E_SOMETHING_ELSE"), false),
        ]
        for (name, refusal, refreshed) in refusals {
            try? keychain.deleteAll()
            try await seed(access: "old", refresh: "r1")
            URLProtocolStub.reset { request in
                if request.url?.path == "/v1/sessions/refresh" {
                    return .init(statusCode: 200, data: encodeJSON(
                        PostSessionRefreshResponse(accessToken: "new", expiresIn: 900, refreshToken: "r2")))
                }
                if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                    return refusal
                }
                return .init(statusCode: 200, data: Self.linked(UUID(), "google"))
            }
            let result = try? await makeClient().linkGoogle(idToken: "g", nonce: "n")
            let paths = URLProtocolStub.recordedRequests().compactMap { $0.url?.path }
            if refreshed {
                XCTAssertNotNil(result, name)
                XCTAssertEqual(paths, ["/v1/factors/google", "/v1/sessions/refresh", "/v1/factors/google"], name)
            } else {
                XCTAssertNil(result, name)
                XCTAssertEqual(paths, ["/v1/factors/google"], name)
            }
        }
    }

    // A 401 about the request itself (a wrong code) is not retried: that
    // would spend a second of the code's five tries.
    func testAWrongCodeIsNotSentTwice() async throws {
        try await seed()
        URLProtocolStub.reset { _ in Self.problem(401, "E_AUTH_EMAIL_CODE_INVALID") }
        do {
            try await makeClient().confirmEmail(code: "000000")
            XCTFail("expected emailCodeInvalid")
        } catch AuthError.emailCodeInvalid {}
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, 1)
    }

    // The passkey's registration finishes with a refreshed token: the
    // person is not asked for a second passkey.
    func testEnrollPasskeyRefreshesARefusedTokenWithoutASecondCeremony() async throws {
        try await seed(access: "old", refresh: "r1")
        let id = UUID()
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/refresh":
                return .init(statusCode: 200, data: encodeJSON(
                    PostSessionRefreshResponse(accessToken: "new", expiresIn: 900, refreshToken: "r2")))
            case "/v1/factors/webauthn/registration/begin":
                return .init(statusCode: 200, data: Self.registrationBegin)
            default:
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new" else {
                    return .init(statusCode: 401, data: problemJSON(code: "E_UNAUTHORIZED"),
                                 headers: ["Content-Type": "application/problem+json"])
                }
                return .init(statusCode: 200, data: encodeJSON(FactorRegistrationFinishResponse(factorId: id)))
            }
        }
        let driver = FakePasskeyDriver()
        let got = try await makeClient(passkey: driver).enrollPasskey(displayName: "pat")
        XCTAssertEqual(got, id)
        XCTAssertEqual(driver.registerCalls, 1)
        let paths = URLProtocolStub.recordedRequests().compactMap { $0.url?.path }
        XCTAssertEqual(paths, [
            "/v1/factors/webauthn/registration/begin",
            "/v1/factors/webauthn/registration/finish",
            "/v1/sessions/refresh",
            "/v1/factors/webauthn/registration/finish",
        ])
    }

    // A token refused at the start of registration is refreshed before
    // the ceremony; the person is asked for one passkey.
    func testEnrollPasskeyRefreshesATokenRefusedAtBegin() async throws {
        try await seed(access: "old", refresh: "r1")
        let id = UUID()
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: encodeJSON(
                    PostSessionRefreshResponse(accessToken: "new", expiresIn: 900, refreshToken: "r2")))
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new" else {
                return Self.problem(401, "E_UNAUTHORIZED")
            }
            if request.url?.path == "/v1/factors/webauthn/registration/begin" {
                return .init(statusCode: 200, data: Self.registrationBegin)
            }
            return .init(statusCode: 200, data: encodeJSON(FactorRegistrationFinishResponse(factorId: id)))
        }
        let driver = FakePasskeyDriver()
        let got = try await makeClient(passkey: driver).enrollPasskey(displayName: "pat")
        XCTAssertEqual(got, id)
        XCTAssertEqual(driver.registerCalls, 1)
        let paths = URLProtocolStub.recordedRequests().compactMap { $0.url?.path }
        XCTAssertEqual(paths, [
            "/v1/factors/webauthn/registration/begin",
            "/v1/sessions/refresh",
            "/v1/factors/webauthn/registration/begin",
            "/v1/factors/webauthn/registration/finish",
        ])
    }

    // MARK: - Typed refusals

    func testIdentityTakenAndLastSignInMethodAreTypedAndKeepTheSession() async throws {
        try await seed()
        URLProtocolStub.reset { request in
            if request.httpMethod == "DELETE" {
                return Self.problem(409, "E_AUTH_LAST_SIGN_IN_METHOD")
            }
            return Self.problem(409, "E_AUTH_IDENTITY_TAKEN")
        }
        let client = makeClient()
        do {
            try await client.linkGoogle(idToken: "g", nonce: "n")
            XCTFail("expected identityTaken")
        } catch AuthError.identityTaken {}
        do {
            try await client.linkApple()
            XCTFail("expected identityTaken")
        } catch AuthError.identityTaken {}
        do {
            try await client.confirmEmail(code: "123456")
            XCTFail("expected identityTaken")
        } catch AuthError.identityTaken {}
        do {
            try await client.removeSignInMethod(factorID: UUID())
            XCTFail("expected lastSignInMethod")
        } catch AuthError.lastSignInMethod {}
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.accessToken, "a")
        XCTAssertFalse(AuthError.identityTaken.refusesTheToken)
        XCTAssertFalse(AuthError.lastSignInMethod.endsSession)
    }

    @MainActor
    func testTheRefusalsHaveClearMessages() {
        XCTAssertEqual(AuthError.identityTaken.errorDescription, AuthScreenStrings.errorIdentityTaken)
        XCTAssertEqual(AuthError.lastSignInMethod.errorDescription, AuthScreenStrings.errorLastSignInMethod)
        XCTAssertEqual(SignInMethodsView.errorTitle(.lastSignInMethod), AuthScreenStrings.methodsLastTitle)
        XCTAssertEqual(SignInMethodsView.errorMessage(.lastSignInMethod), AuthScreenStrings.methodsLastMessage)
        XCTAssertEqual(SignInMethodsView.errorTitle(.identityTaken), AuthScreenStrings.methodsErrorTitle)
        XCTAssertEqual(SignInMethodsView.errorMessage(.identityTaken), AuthScreenStrings.errorIdentityTaken)
        XCTAssertEqual(SignInMethodsView.errorTitle(.network(code: -1), loading: true), AuthScreenStrings.methodsLoadErrorTitle)
        XCTAssertEqual(SignInMethodsView.errorTitle(.lastSignInMethod, loading: true), AuthScreenStrings.methodsLastTitle)
    }
}
