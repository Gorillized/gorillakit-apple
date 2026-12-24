import XCTest
@testable import GorillaKitAuth

// Task A.4 item 6: how the SDK keeps, refreshes and ends a session.
final class SessionLifecycleTests: XCTestCase {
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

    private func makeClient() -> AuthClient {
        AuthClient(
            config: AuthConfig.test(baseURL: baseURL, keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            keychain: keychain,
            clock: { Date() }
        )
    }

    private func seed(access: String, expiresIn: TimeInterval, refresh: String) async throws -> UUID {
        let id = UUID()
        try await TokenStore(keychain: keychain).save(TokenSnapshot(
            accessToken: access,
            accessExpiresAt: Date().addingTimeInterval(expiresIn),
            refreshToken: refresh,
            principalID: id,
            scopes: ["user"]
        ))
        return id
    }

    private func refreshBody(_ access: String, _ refresh: String) -> Data {
        encodeJSON(PostSessionRefreshResponse(accessToken: access, expiresIn: 900, refreshToken: refresh))
    }

    // The session is one keychain item, so a save lands whole or not at all.
    func testSessionIsOneKeychainItem() async throws {
        _ = try await seed(access: "a", expiresIn: 900, refresh: "r")
        XCTAssertNotNil(try keychain.read(.session))
        for a in KeychainStorage.Account.legacy {
            XCTAssertNil(try keychain.read(a), "\(a) written")
        }
    }

    // A session saved by an older SDK, one field per item, is moved
    // into the single item on first read, and the old items go.
    func testOldLayoutIsMovedAcross() async throws {
        let id = UUID()
        let exp = Date().addingTimeInterval(900).timeIntervalSince1970.rounded()
        try keychain.write(Data("old-access".utf8), for: .accessToken)
        try keychain.write(Data(String(exp).utf8), for: .accessExpiresAt)
        try keychain.write(Data("old-refresh".utf8), for: .refreshToken)
        try keychain.write(Data(id.uuidString.utf8), for: .principalID)
        try keychain.write(encodeJSON(["user"]), for: .scopes)

        let loaded = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(loaded?.accessToken, "old-access")
        XCTAssertEqual(loaded?.refreshToken, "old-refresh")
        XCTAssertEqual(loaded?.principalID, id)
        XCTAssertEqual(loaded?.accessExpiresAt.timeIntervalSince1970, exp)
        XCTAssertNotNil(try keychain.read(.session))
        for a in KeychainStorage.Account.legacy {
            XCTAssertNil(try keychain.read(a), "\(a) left behind")
        }
    }

    // Offline at launch: the person stays signed in.
    func testRestoreSessionKeepsTheSessionWhenOffline() async throws {
        let id = try await seed(access: "a", expiresIn: 10, refresh: "r")
        URLProtocolStub.reset { _ in .init(statusCode: 503, data: Data()) }
        let client = makeClient()
        do {
            try await client.restoreSession()
            XCTFail("expected the refresh error")
        } catch {}
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, id)
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.refreshToken, "r")
    }

    // A refresh token the server does not know signs the person out.
    func testUnknownRefreshTokenSignsOut() async throws {
        _ = try await seed(access: "a", expiresIn: 10, refresh: "r")
        URLProtocolStub.reset { _ in
            .init(statusCode: 404, data: problemJSON(code: "E_AUTH_SESSION_NOT_FOUND"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        let client = makeClient()
        do {
            _ = try await client.getToken()
            XCTFail("expected sessionNotFound")
        } catch AuthError.sessionNotFound {}
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertNil(stored)
    }

    // A server error on refresh keeps the session for the next try.
    func testServerErrorOnRefreshKeepsTheSession() async throws {
        _ = try await seed(access: "a", expiresIn: 10, refresh: "r")
        URLProtocolStub.reset { _ in .init(statusCode: 502, data: Data()) }
        let client = makeClient()
        _ = try? await client.getToken()
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.refreshToken, "r")
    }

    // A 401 from your API refreshes once and sends the request again.
    func testAuthorizedDataRetriesOnceAfter401() async throws {
        _ = try await seed(access: "old", expiresIn: 900, refresh: "r1")
        let apiCalls = AtomicInt()
        URLProtocolStub.reset { [self] request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: refreshBody("new", "r2"))
            }
            apiCalls.increment()
            let auth = request.value(forHTTPHeaderField: "Authorization")
            return .init(statusCode: auth == "Bearer new" ? 200 : 401, data: Data("ok".utf8))
        }
        let client = makeClient()
        let req = URLRequest(url: URL(string: "https://api.test/me")!)
        let (data, http) = try await client.authorizedData(for: req)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
        XCTAssertEqual(apiCalls.value, 2)
    }

    // A request made for one person is not sent with another's token, and
    // another's session is not forgotten.
    func testACallForSomeoneElseIsNotSent() async throws {
        let mine = try await seed(access: "a", expiresIn: 900, refresh: "r1")
        let calls = AtomicInt()
        URLProtocolStub.reset { _ in
            calls.increment()
            return .init(statusCode: 200, data: Data("ok".utf8))
        }
        let client = makeClient()
        let req = URLRequest(url: URL(string: "https://api.test/me")!)
        do {
            _ = try await client.authorizedData(for: req, as: UUID())
            XCTFail("sent as someone else")
        } catch AuthError.signedInAsAnother {}
        XCTAssertEqual(calls.value, 0)

        await client.forgetSession(of: UUID())
        let (_, http) = try await client.authorizedData(for: req, as: mine)
        XCTAssertEqual(http.statusCode, 200)

        await client.forgetSession(of: mine)
        do {
            _ = try await client.getToken()
            XCTFail("the session is still there")
        } catch AuthError.noSession {}
    }

    // A second 401 is returned, not retried again.
    func testAuthorizedDataRetriesOnlyOnce() async throws {
        _ = try await seed(access: "old", expiresIn: 900, refresh: "r1")
        let apiCalls = AtomicInt()
        URLProtocolStub.reset { [self] request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: refreshBody("new", "r2"))
            }
            apiCalls.increment()
            return .init(statusCode: 401, data: Data())
        }
        let client = makeClient()
        let (_, http) = try await client.authorizedData(for: URLRequest(url: URL(string: "https://api.test/me")!))
        XCTAssertEqual(http.statusCode, 401)
        XCTAssertEqual(apiCalls.value, 2)
    }

    // A client that finds the session already refreshed, by another
    // client on the same keychain such as an app extension, uses it and
    // does not send the old refresh token again, which the server would
    // take for theft. (Callers in one client that overlap a refresh join
    // it: RefreshStampedeTests.)
    func testAnotherClientUsesTheRefreshedSession() async throws {
        _ = try await seed(access: "old", expiresIn: 10, refresh: "r1")
        let refreshes = AtomicInt()
        URLProtocolStub.reset { [self] request in
            refreshes.increment()
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains("r1"), "sent \(body)")
            return .init(statusCode: 200, data: refreshBody("new", "r2"))
        }
        let client = makeClient()
        let first = try await client.getToken()
        // A second client on the same keychain, as an app extension
        // would be, finds the refreshed session and sends nothing.
        let second = try await makeClient().getToken()
        XCTAssertEqual(first, "new")
        XCTAssertEqual(second, "new")
        XCTAssertEqual(refreshes.value, 1)
    }

    func testDeleteAccountEndsTheSessionHere() async throws {
        _ = try await seed(access: "a", expiresIn: 900, refresh: "r")
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/v1/principal")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer a")
            let body = #"{"deleted_at":"2026-12-14T10:00:00.123456Z","removed":false,"restorable_until":"2027-01-13T10:00:00Z"}"#
            return .init(statusCode: 200, data: Data(body.utf8))
        }
        let client = makeClient()
        let result = try await client.deleteAccount()
        XCTAssertFalse(result.removed)
        XCTAssertNotNil(result.restorableUntil)
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertNil(stored)
        let s = await MainActor.run { client.session }
        XCTAssertNil(s)
    }

    // A refused delete keeps the person signed in.
    func testDeleteAccountRefusedKeepsTheSession() async throws {
        _ = try await seed(access: "a", expiresIn: 900, refresh: "r")
        URLProtocolStub.reset { _ in
            .init(statusCode: 403, data: problemJSON(code: "E_AUTH_FORBIDDEN"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        let client = makeClient()
        do {
            try await client.deleteAccount()
            XCTFail("expected forbidden")
        } catch AuthError.forbidden {}
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertNotNil(stored)
    }

    // Requests name the app and the device, for the session list.
    func testRequestsCarryTheDeviceName() async throws {
        _ = try await seed(access: "a", expiresIn: 10, refresh: "r")
        URLProtocolStub.reset { [self] _ in .init(statusCode: 200, data: refreshBody("n", "r2")) }
        _ = try await makeClient().getToken()
        let ua = URLProtocolStub.recordedRequests().first?.value(forHTTPHeaderField: "User-Agent") ?? ""
        XCTAssertTrue(ua.hasSuffix("GorillaKitAuth"), ua)
        XCTAssertTrue(ua.contains("("), ua)
    }

    // A 401 from your API after another client on the same keychain
    // already refreshed: the stored session is newer than the rejected
    // token, so it is used and the old refresh token is not sent again.
    func testRefreshAfter401UsesASessionRefreshedElsewhere() async throws {
        let id = try await seed(access: "old", expiresIn: 900, refresh: "r1")
        let store = TokenStore(keychain: keychain)
        let refreshes = AtomicInt()
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/refresh" {
                refreshes.increment()
                return .init(statusCode: 500, data: Data())
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                // An app extension refreshes while this request is out.
                let sem = DispatchSemaphore(value: 0)
                Task {
                    try? await store.save(TokenSnapshot(
                        accessToken: "new", accessExpiresAt: Date().addingTimeInterval(900),
                        refreshToken: "r2", principalID: id, scopes: ["user"]))
                    sem.signal()
                }
                sem.wait()
                return .init(statusCode: 401, data: Data())
            }
            return .init(statusCode: 200, data: Data("ok".utf8))
        }
        let (_, http) = try await makeClient().authorizedData(for: URLRequest(url: URL(string: "https://api.test/me")!))
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(refreshes.value, 0)
    }

    // A rate limit or a network error on refresh keeps the session.
    func testRateLimitAndNetworkErrorKeepTheSession() async throws {
        for answer in [429, -1] {
            _ = try await seed(access: "a", expiresIn: 10, refresh: "r")
            URLProtocolStub.reset { _ in
                answer < 0 ? .init(statusCode: 0, data: Data()) : .init(statusCode: answer, data: Data())
            }
            _ = try? await makeClient().getToken()
            let stored = await TokenStore(keychain: keychain).load()
            XCTAssertEqual(stored?.refreshToken, "r", "after \(answer)")
        }
        XCTAssertFalse(AuthError.rateLimited(retryAfter: nil).endsSession)
        XCTAssertFalse(AuthError.network(code: -1009).endsSession)
        XCTAssertFalse(AuthError.unauthorized.endsSession)
        XCTAssertTrue(AuthError.principalDeleted.endsSession)
    }

    // A failed refresh does not clear a session another client saved
    // meanwhile.
    func testFailedRefreshKeepsANewerSessionSavedElsewhere() async throws {
        _ = try await seed(access: "a", expiresIn: 10, refresh: "r1")
        let store = TokenStore(keychain: keychain)
        URLProtocolStub.reset { _ in
            let sem = DispatchSemaphore(value: 0)
            Task {
                try? await store.save(TokenSnapshot(
                    accessToken: "other", accessExpiresAt: Date().addingTimeInterval(900),
                    refreshToken: "r-other", principalID: UUID(), scopes: ["user"]))
                sem.signal()
            }
            sem.wait()
            return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_SESSION_REVOKED"),
                         headers: ["Content-Type": "application/problem+json"])
        }
        _ = try? await makeClient().getToken()
        let stored = await TokenStore(keychain: keychain).load()
        XCTAssertEqual(stored?.refreshToken, "r-other")
    }

    // deleteAccount refreshes once after a 401 (a clock behind the
    // server's, say) and tries again.
    func testDeleteAccountRetriesAfter401() async throws {
        _ = try await seed(access: "old", expiresIn: 900, refresh: "r1")
        URLProtocolStub.reset { [self] request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: refreshBody("new", "r2"))
            }
            if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" {
                return .init(statusCode: 401, data: problemJSON(code: "E_UNAUTHORIZED"),
                             headers: ["Content-Type": "application/problem+json"])
            }
            return .init(statusCode: 200, data: Data(#"{"deleted_at":"2026-12-14T10:00:00Z","removed":true}"#.utf8))
        }
        let result = try await makeClient().deleteAccount()
        XCTAssertTrue(result.removed)
    }

    // Signing in with restore asks the server to take the deletion back.
    func testSignInCanRestoreADeletedAccount() async throws {
        URLProtocolStub.reset { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if !body.contains(#""restore":true"#) {
                return .init(statusCode: 409, data: problemJSON(code: "E_AUTH_PRINCIPAL_DELETION_PENDING"),
                             headers: ["Content-Type": "application/problem+json"])
            }
            return .init(statusCode: 200, data: encodeJSON(PostSessionPasswordResponse(
                accessToken: "a", expiresIn: 900, factorId: UUID(), principalId: UUID(), refreshToken: "r")))
        }
        let client = makeClient()
        do {
            try await client.signInWithPassword(email: "x@example.com", password: "pw")
            XCTFail("expected principalDeletionPending")
        } catch AuthError.principalDeletionPending {}
        try await client.signInWithPassword(email: "x@example.com", password: "pw", restore: true)
        let s = await MainActor.run { client.session }
        XCTAssertNotNil(s)
    }

    // Enrolling an authenticator refreshes a token about to expire first.
    func testEnrolmentUsesAFreshToken() async throws {
        _ = try await seed(access: "old", expiresIn: 10, refresh: "r1")
        URLProtocolStub.reset { [self] request in
            if request.url?.path == "/v1/sessions/refresh" {
                return .init(statusCode: 200, data: refreshBody("new", "r2"))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new")
            return .init(statusCode: 500, data: Data())
        }
        _ = try? await makeClient().beginTOTPEnrolment(accountName: "x")
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, 2)
    }

    func testUserAgentTokenKeepsTheHeaderShape() {
        XCTAssertEqual(AuthClient.token("My App (beta)"), "My-App--beta-")
        XCTAssertTrue(AuthClient.userAgent.hasSuffix(" GorillaKitAuth"))
        XCTAssertFalse(AuthClient.userAgent.contains("-2;"), AuthClient.userAgent)
        XCTAssertEqual(AuthClient.token(""), "App")
    }
}
