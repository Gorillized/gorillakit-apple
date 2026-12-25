import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(AppKit)
import AppKit
#endif
@testable import GorillaKitAuth

// FactorsServer stands in for auth's /v1/factors routes: it keeps the
// account's methods and answers as the server would.
final class FactorsServer: @unchecked Sendable {
    private let lock = NSLock()
    private var methods: [[String: Any]]
    private(set) var linkBodies: [String: [String: String]] = [:]
    var code = "123456"
    // addEmailRefusal answers POST /v1/factors/email when set.
    var addEmailRefusal: (Int, String)?
    // tokenRefused refuses every token, and refreshing says the
    // session was revoked.
    var tokenRefused = false
    // passwordPrincipal is who POST /v1/sessions/password signs in.
    var passwordPrincipal = UUID()

    init(_ methods: [[String: Any]]) {
        self.methods = methods
    }

    func setMethods(_ m: [[String: Any]]) {
        lock.lock()
        defer { lock.unlock() }
        methods = m
    }

    var kinds: [String] {
        lock.lock()
        defer { lock.unlock() }
        return methods.compactMap { $0["kind"] as? String }
    }

    func handle(_ request: URLRequest) -> URLProtocolStub.StubbedResponse {
        lock.lock()
        defer { lock.unlock() }
        let path = request.url?.path ?? ""
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String] ?? [:]
        func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
            .init(statusCode: status, data: problemJSON(code: code), headers: ["Content-Type": "application/problem+json"])
        }
        if path == "/v1/sessions/refresh" {
            if tokenRefused {
                return problem(401, "E_AUTH_SESSION_REVOKED")
            }
            return .init(statusCode: 200, data: encodeJSON(
                PostSessionRefreshResponse(accessToken: "a2", expiresIn: 900, refreshToken: "r2")))
        }
        if path == "/v1/sessions/password" {
            return .init(statusCode: 200, data: encodeJSON(PostSessionPasswordResponse(
                accessToken: "b", expiresIn: 900, factorId: UUID(), principalId: passwordPrincipal, refreshToken: "rb")))
        }
        if tokenRefused && path.hasPrefix("/v1/factors") {
            return problem(401, "E_UNAUTHORIZED")
        }
        switch (request.httpMethod ?? "", path) {
        case ("GET", "/v1/factors"):
            return .init(statusCode: 200, data: try! JSONSerialization.data(withJSONObject: ["methods": methods]))
        case ("POST", "/v1/factors/apple"), ("POST", "/v1/factors/google"):
            let kind = String(path.dropFirst("/v1/factors/".count))
            linkBodies[kind] = body
            let id = UUID().uuidString.lowercased()
            methods.append(["kind": kind, "factor_id": id])
            return .init(statusCode: 200, data: Data(#"{"factor_id":"\#(id)","kind":"\#(kind)"}"#.utf8))
        case ("POST", "/v1/factors/provider"):
            linkBodies["provider"] = body
            let id = UUID().uuidString.lowercased()
            methods.append(["kind": "github", "factor_id": id])
            return .init(statusCode: 200, data: Data(#"{"factor_id":"\#(id)","kind":"github"}"#.utf8))
        case ("POST", "/v1/sign_in_providers/github/start"):
            linkBodies["start"] = body
            return .init(statusCode: 200, data: Data(
                #"{"authorize_url":"https://provider.test/a","expires_in":600}"#.utf8))
        case ("POST", "/v1/factors/email"):
            if let (status, code) = addEmailRefusal {
                return problem(status, code)
            }
            linkBodies["email"] = body
            return .init(statusCode: 202, data: Data())
        case ("POST", "/v1/factors/email/confirm"):
            guard body["code"] == code, let email = linkBodies["email"]?["email"] else {
                return problem(401, "E_AUTH_EMAIL_CODE_INVALID")
            }
            methods.removeAll { $0["kind"] as? String == "email" }
            methods.insert(["kind": "email", "email": email, "verified": true], at: 0)
            return .init(statusCode: 200, data: Data(#"{"email":"\#(email)","verified":true}"#.utf8))
        case ("DELETE", _):
            let id = String(path.dropFirst("/v1/factors/".count))
            let signIn = methods.filter { ["apple", "google", "github", "passkey", "password"].contains($0["kind"] as? String ?? "") }
            if signIn.count <= 1 && !methods.contains(where: { $0["kind"] as? String == "email" }) {
                return problem(409, "E_AUTH_LAST_SIGN_IN_METHOD")
            }
            methods.removeAll { $0["factor_id"] as? String == id }
            return .init(statusCode: 204, data: Data())
        default:
            return .init(statusCode: 404, data: Data())
        }
    }
}

@MainActor
final class SignInMethodsViewModelTests: XCTestCase {
    private var keychainService: String!
    private let passkeyID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
        try await TokenStore(keychain: keychain).save(TokenSnapshot(
            accessToken: "a",
            accessExpiresAt: Date().addingTimeInterval(900),
            refreshToken: "r",
            principalID: UUID(),
            scopes: ["user"]
        ))
    }

    override func tearDown() async throws {
        try? keychain.deleteAll()
        URLProtocolStub.clear()
    }

    private var keychain: KeychainStorage {
        KeychainStorage(service: keychainService, accessGroup: nil)
    }

    private func passkeyOnly() -> FactorsServer {
        FactorsServer([
            ["kind": "passkey", "factor_id": passkeyID.uuidString.lowercased(), "created_at": "2026-12-18T10:00:00Z"],
            ["kind": "totp", "factor_id": UUID().uuidString.lowercased()],
        ])
    }

    private func makeClient(
        _ server: FactorsServer,
        methods: [String]? = nil,
        rpID: String = "auth.test",
        apple: FakeAppleDriver = FakeAppleDriver(),
        passkey: FakePasskeyDriver = FakePasskeyDriver(),
        web: FakeWebDriver? = nil
    ) -> AuthClient {
        URLProtocolStub.reset { server.handle($0) }
        var config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!,
            webAuthnRPID: rpID,
            keychainService: keychainService
        )
        config.enabledMethods = methods
        if web != nil { config.signInReturnURL = URL(string: "divelab://sign-in") }
        return AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: apple,
            passkeyDriver: passkey,
            webDriver: web ?? FakeWebDriver { _ in throw CancellationError() },
            keychain: keychain,
            clock: { Date() }
        )
    }

    func testLoadListsOnlyWaysIn() async {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        XCTAssertEqual(vm.state, .loading)
        await vm.load()
        XCTAssertEqual(vm.state, .ready)
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.methods.count, 2)
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey"], "TOTP is not a way in")
        XCTAssertEqual(vm.rows[0].factorID, passkeyID)
        XCTAssertEqual(vm.rows[0].title, AuthScreenStrings.methodPasskey)
        XCTAssertNotNil(vm.rows[0].detail)
    }

    func testTheAccountsAddressIsListedButNotRemovable() async {
        let server = FactorsServer([
            ["kind": "email", "email": "pat@example.com", "verified": false],
            ["kind": "password", "factor_id": UUID().uuidString.lowercased()],
        ])
        let vm = SignInMethodsViewModel(client: makeClient(server))
        await vm.load()
        XCTAssertEqual(vm.rows.map(\.kind), ["email", "password"])
        XCTAssertNil(vm.rows[0].factorID)
        XCTAssertEqual(vm.rows[0].detail, String(format: AuthScreenStrings.methodNotVerified, "pat@example.com"))
        XCTAssertNotNil(vm.rows[1].factorID)
        XCTAssertFalse(vm.canAddEmail, "the account already has an address")
    }

    func testWhatCanBeAddedFollowsTheProjectAndTheApp() async {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        await vm.load()
        XCTAssertTrue(vm.canAddApple)
        XCTAssertFalse(vm.canAddGoogle, "Google needs the app's ID token provider")
        XCTAssertTrue(vm.canAddEmail)
        XCTAssertTrue(vm.canAddPasskey)

        let withGoogle = SignInMethodsViewModel(
            client: makeClient(passkeyOnly(), methods: ["google", "passkey"]),
            googleIDToken: { _ in "t" }
        )
        await withGoogle.load()
        XCTAssertTrue(withGoogle.canAddGoogle)
        XCTAssertFalse(withGoogle.canAddApple, "the project does not offer Apple")
        XCTAssertFalse(withGoogle.canAddEmail, "the project does not offer email")

        let noPasskeys = SignInMethodsViewModel(client: makeClient(passkeyOnly(), rpID: ""))
        XCTAssertFalse(noPasskeys.canAddPasskey, "passkeys are not set up")
    }

    func testAddAppleLinksAndReloads() async {
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server))
        await vm.load()
        await vm.addApple()
        XCTAssertEqual(vm.state, .ready)
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey", "apple"])
        XCTAssertFalse(vm.canAddApple)
    }

    func testCancellingTheAppleSheetIsNoError() async {
        let apple = FakeAppleDriver()
        apple.override = { _ in throw AuthError.appleSignInCancelled }
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server, apple: apple))
        await vm.load()
        await vm.addApple()
        XCTAssertEqual(vm.state, .ready)
        XCTAssertNil(vm.error)
        XCTAssertNil(server.linkBodies["apple"])
    }

    func testAddGoogleGivesTheProviderTheHashAndTheServerTheRawNonce() async throws {
        let server = passkeyOnly()
        var hashed: String?
        let vm = SignInMethodsViewModel(client: makeClient(server), googleIDToken: { h in
            hashed = h
            return "google.id.token"
        })
        await vm.load()
        await vm.addGoogle()
        let sent = try XCTUnwrap(server.linkBodies["google"])
        XCTAssertEqual(sent["id_token"], "google.id.token")
        XCTAssertEqual(NonceGenerator.hashSHA256Hex(sent["nonce"] ?? ""), hashed)
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey", "google"])
    }

    // The view passes the provider it was last given: the first one's web
    // session can be from before the view was in a window.
    func testAddGoogleAsksTheProviderItIsGivenNotTheFirst() async throws {
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server), googleIDToken: { _ in
            throw URLError(.unknown)
        })
        await vm.load()
        await vm.addGoogle(using: { _ in "fresh.id.token" })
        XCTAssertNil(vm.error)
        XCTAssertEqual(try XCTUnwrap(server.linkBodies["google"])["id_token"], "fresh.id.token")
    }

    func testEveryKindHasAMenuImageAndOnlyGooglesAndClaudesKeepTheirColours() {
        for kind in SignInMethodsViewModel.signInKinds {
            let renderer = ImageRenderer(content: MethodKindIcon.menuImage(for: kind))
            XCTAssertEqual(renderer.cgImage?.width, 22, kind)
            XCTAssertEqual(MethodKindIcon.keepsItsColours(kind), ["google", "claude"].contains(kind), kind)
        }
    }

    // GitHub, X, Claude and ChatGPT: offered to add where the project
    // has them and the app has a return URL.
    func testAddingAProviderLinksItAndCancellingIsNoError() async {
        let server = passkeyOnly()
        let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=github")
        let vm = SignInMethodsViewModel(client: makeClient(server, methods: ["github", "x"], web: web))
        await vm.load()
        XCTAssertEqual(vm.addableProviders, [.github, .x])
        XCTAssertTrue(vm.canAddAny)
        await vm.addProvider(.github)
        XCTAssertNil(vm.error)
        XCTAssertEqual(server.linkBodies["start"]?["purpose"], "link")
        XCTAssertEqual(server.linkBodies["provider"]?["ticket"], "t")
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey", "github"])
        XCTAssertEqual(vm.rows.last?.title, "GitHub")
        XCTAssertNotNil(vm.rows.last?.factorID, "it can be removed")
        XCTAssertEqual(vm.addableProviders, [.x])

        let closed = SignInMethodsViewModel(client: makeClient(
            passkeyOnly(), methods: ["github"], web: FakeWebDriver { _ in throw CancellationError() }))
        await closed.load()
        await closed.addProvider(.github)
        XCTAssertNil(closed.error)
        XCTAssertEqual(closed.state, .ready)

        let noReturn = SignInMethodsViewModel(client: makeClient(passkeyOnly(), methods: ["github"]))
        XCTAssertEqual(noReturn.addableProviders, [])
        let unknown = SignInMethodsViewModel(client: makeClient(passkeyOnly(), web: web))
        XCTAssertEqual(unknown.addableProviders, [], "not guessed at")
    }

    func testGoogleCancelledByThePersonSendsNothing() async {
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server), googleIDToken: { _ in nil })
        await vm.load()
        await vm.addGoogle()
        XCTAssertNil(server.linkBodies["google"])
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.state, .ready)
    }

    func testEmailCodeStepWrongThenRight() async {
        let server = passkeyOnly()
        let client = makeClient(server)
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()

        await vm.requestEmailCode(email: " pat@example.com ")
        XCTAssertEqual(vm.state, .awaitingEmailCode(email: "pat@example.com"))

        await vm.confirmEmailCode("000000")
        XCTAssertEqual(vm.error, .emailCodeInvalid)
        XCTAssertEqual(vm.state, .awaitingEmailCode(email: "pat@example.com"), "a wrong code keeps the code step")

        // A reload while the code is awaited keeps the step.
        await vm.load()
        XCTAssertEqual(vm.state, .awaitingEmailCode(email: "pat@example.com"))

        await vm.confirmEmailCode("123 456")
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.first?.kind, "email")
        XCTAssertEqual(vm.rows.first?.detail, "pat@example.com")
        XCTAssertNil(client.session, "confirming an address signed in")
    }

    func testCancellingTheCodeStep() async {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        await vm.load()
        await vm.requestEmailCode(email: "pat@example.com")
        vm.cancelEmailCode()
        XCTAssertEqual(vm.state, .ready)
        XCTAssertNil(vm.state.codeEmail)
    }

    func testRemovingTheLastWayInIsRefusedAndExplained() async {
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server))
        await vm.load()
        await vm.remove(factorID: passkeyID)
        XCTAssertEqual(vm.error, .lastSignInMethod)
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey"])
        vm.dismissError()
        XCTAssertNil(vm.error)
    }

    func testRemovingOneOfTwo() async {
        let server = passkeyOnly()
        let vm = SignInMethodsViewModel(client: makeClient(server))
        await vm.load()
        await vm.addApple()
        await vm.remove(factorID: passkeyID)
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.rows.map(\.kind), ["apple"])
        XCTAssertEqual(server.kinds, ["totp", "apple"])
    }

    // MARK: - Passkeys

    private func passkeyServer(_ id: UUID = UUID()) -> URLProtocolStub.Dispatcher {
        let server = passkeyOnly()
        return { request in
            switch request.url?.path {
            case "/v1/factors/webauthn/registration/begin":
                return .init(statusCode: 200, data: try! JSONSerialization.data(withJSONObject: [
                    "options": ["publicKey": [
                        "challenge": "Y2hhbGxlbmdlLWJ5dGVz",
                        "user": ["id": "dXNlci1pZA", "name": "pat", "displayName": "pat"],
                    ]],
                ]))
            case "/v1/factors/webauthn/registration/finish":
                return .init(statusCode: 200, data: encodeJSON(FactorRegistrationFinishResponse(factorId: id)))
            default:
                return server.handle(request)
            }
        }
    }

    func testAPasskeyIsNamedAsGivenElseByTheAddressElseByTheApp() async {
        for (given, address, expected) in [
            ("Pat's iPhone", "pat@example.com", "Pat's iPhone"),
            (nil, "pat@example.com", "pat@example.com"),
            (nil, nil, SignInMethodsViewModel.defaultPasskeyName),
        ] as [(String?, String?, String)] {
            let driver = FakePasskeyDriver()
            let server = passkeyOnly()
            if let address {
                server.setMethods([["kind": "email", "email": address, "verified": true]])
            }
            let client = makeClient(server, passkey: driver)
            let pk = passkeyServer()
            URLProtocolStub.reset { request in
                request.url?.path.hasPrefix("/v1/factors/webauthn") == true ? pk(request) : server.handle(request)
            }
            let vm = SignInMethodsViewModel(client: client, passkeyName: given)
            await vm.load()
            await vm.addPasskey()
            XCTAssertNil(vm.error)
            XCTAssertEqual(driver.registerObservedUserName, expected)
        }
        XCTAssertFalse(SignInMethodsViewModel.defaultPasskeyName.isEmpty)
    }

    func testCancellingThePasskeySheetIsNoError() async {
        let driver = FakePasskeyDriver()
        driver.registerError = AuthError.passkeyCancelled
        let client = makeClient(passkeyOnly(), passkey: driver)
        URLProtocolStub.reset(passkeyServer())
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        await vm.addPasskey()
        XCTAssertEqual(driver.registerCalls, 1)
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.state, .ready)
    }

    // MARK: - Refusals and failures

    func testARefusedAddressGoesBackToReady() async {
        for (status, code, expected) in [
            (409, "E_AUTH_EMAIL_ALREADY_SET", AuthError.emailAlreadySet),
            (429, "E_AUTH_RATE_LIMITED", .rateLimited(retryAfter: nil)),
        ] {
            let server = passkeyOnly()
            server.addEmailRefusal = (status, code)
            let vm = SignInMethodsViewModel(client: makeClient(server))
            await vm.load()
            await vm.requestEmailCode(email: "pat@example.com")
            XCTAssertEqual(vm.error, expected, code)
            XCTAssertEqual(vm.state, .ready, code)
            XCTAssertFalse(vm.loadFailed, code)
        }
    }

    func testWhatTheGoogleProviderThrowsIsShownAsItIs() async {
        struct Odd: Error {}
        let cases: [(Error, AuthError?)] = [
            (URLError(.notConnectedToInternet), .network(code: URLError.Code.notConnectedToInternet.rawValue)),
            (Odd(), .unexpectedStatus(status: 0, code: nil)),
            (AuthError.rateLimited(retryAfter: nil), .rateLimited(retryAfter: nil)),
            (CancellationError(), nil),
        ]
        for (thrown, expected) in cases {
            let server = passkeyOnly()
            let vm = SignInMethodsViewModel(client: makeClient(server), googleIDToken: { _ in throw thrown })
            await vm.load()
            await vm.addGoogle()
            XCTAssertEqual(vm.error, expected, "\(thrown)")
            XCTAssertNotEqual(vm.error, .googleTokenInvalid)
            XCTAssertNil(server.linkBodies["google"])
            XCTAssertEqual(vm.state, .ready)
        }
    }

    func testALoadFailureIsMarked() async {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        URLProtocolStub.reset { _ in .init(statusCode: 503, data: Data()) }
        await vm.load()
        XCTAssertEqual(vm.error, .unexpectedStatus(status: 503, code: nil))
        XCTAssertTrue(vm.loadFailed)
        vm.dismissError()
        XCTAssertNil(vm.error)
        XCTAssertFalse(vm.loadFailed)
    }

    func testAnUnverifiedAddressCanBeConfirmed() async {
        let server = passkeyOnly()
        server.setMethods([
            ["kind": "email", "email": "pat@example.com", "verified": false],
            ["kind": "passkey", "factor_id": passkeyID.uuidString.lowercased()],
        ])
        let vm = SignInMethodsViewModel(client: makeClient(server))
        await vm.load()
        let row = vm.rows[0]
        XCTAssertTrue(row.needsConfirming)
        XCTAssertEqual(row.email, "pat@example.com")
        XCTAssertFalse(vm.rows[1].needsConfirming)
        await vm.requestEmailCode(email: row.email ?? "")
        XCTAssertEqual(vm.state, .awaitingEmailCode(email: "pat@example.com"))
        await vm.confirmEmailCode("123456")
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.map(\.needsConfirming), [false, false])
        XCTAssertEqual(vm.rows.map(\.kind), ["email", "passkey"])
    }

    // MARK: - Following the session

    func testSigningOutDropsTheList() async throws {
        let client = makeClient(passkeyOnly())
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        XCTAssertFalse(vm.rows.isEmpty)
        try await client.signOut()
        XCTAssertEqual(vm.state, .signedOut)
        XCTAssertTrue(vm.methods.isEmpty)
        XCTAssertTrue(vm.rows.isEmpty)
        XCTAssertFalse(vm.canAddAny)
        XCTAssertNil(vm.error)
    }

    func testASessionEndingAnswerDropsTheList() async throws {
        let server = passkeyOnly()
        let client = makeClient(server)
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        XCTAssertFalse(vm.rows.isEmpty)
        server.tokenRefused = true
        await vm.remove(factorID: passkeyID)
        XCTAssertEqual(vm.state, .signedOut)
        XCTAssertTrue(vm.methods.isEmpty)
        XCTAssertFalse(vm.canAddAny)
        XCTAssertNil(vm.error, "the app's own sign-out handling takes over")
    }

    // An answer that the account is gone, with no published session,
    // leaves nothing to show.
    func testADeletedAccountAnswerWithNoSessionDropsTheList() async throws {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        await vm.load()
        XCTAssertFalse(vm.rows.isEmpty)
        URLProtocolStub.reset { _ in
            .init(statusCode: 403, data: problemJSON(code: "E_AUTH_PRINCIPAL_DELETED"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        await vm.remove(factorID: passkeyID)
        XCTAssertEqual(vm.state, .signedOut)
        XCTAssertTrue(vm.methods.isEmpty)
        XCTAssertNil(vm.error)
    }

    // While the client still holds the session (it signs out only on a
    // refresh's answer), the answer is shown with its own words.
    func testADeletedAccountAnswerIsShownWhileTheClientKeepsTheSession() async throws {
        let client = makeClient(passkeyOnly())
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        URLProtocolStub.reset { _ in
            .init(statusCode: 403, data: problemJSON(code: "E_AUTH_PRINCIPAL_DELETED"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        await vm.remove(factorID: passkeyID)
        XCTAssertEqual(vm.error, .principalDeleted)
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(SignInMethodsView.errorMessage(vm.error), AuthScreenStrings.errorPrincipalDeleted)
    }

    func testOpenedSignedOutShowsNothingToAdd() async throws {
        try keychain.deleteAll()
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        await vm.load()
        XCTAssertEqual(vm.state, .signedOut)
        XCTAssertFalse(vm.canAddAny)
        XCTAssertNil(vm.error)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
    }

    func testSomeoneElseSigningInReloads() async throws {
        let server = passkeyOnly()
        let client = makeClient(server)
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey"])

        server.setMethods([["kind": "email", "email": "sam@example.com", "verified": true]])
        try await client.signInWithPassword(email: "sam@example.com", password: "pw")
        XCTAssertTrue(vm.methods.isEmpty, "the other account's list was kept")
        await vm.reload?.value
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.map(\.detail), ["sam@example.com"])
    }

    func testTheSamePersonsRefreshDoesNotReload() async throws {
        let client = makeClient(passkeyOnly())
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        try await client.restoreSession()
        XCTAssertNil(vm.reload)
        XCTAssertEqual(vm.state, .ready)
    }

    func testSigningInAfterSigningOutLoadsAgain() async throws {
        let server = passkeyOnly()
        try keychain.deleteAll()
        let client = makeClient(server)
        let vm = SignInMethodsViewModel(client: client)
        await vm.load()
        XCTAssertEqual(vm.state, .signedOut)
        try await client.signInWithPassword(email: "pat@example.com", password: "pw")
        await vm.reload?.value
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey"])
    }

    // Someone else signs in on the client without a sign-out first, and
    // the view was made before any session was published: the list's
    // owner was recorded when it loaded, so the change is noticed.
    func testSomeoneElseSigningInIsNoticedWhenTheViewCameFirst() async throws {
        let server = passkeyOnly()
        let client = makeClient(server)
        let vm = SignInMethodsViewModel(client: client)
        XCTAssertNil(client.session)
        await vm.load()
        XCTAssertEqual(vm.rows.map(\.kind), ["passkey"])
        server.setMethods([["kind": "email", "email": "sam@example.com", "verified": true]])
        try await client.signInWithPassword(email: "sam@example.com", password: "pw")
        await vm.reload?.value
        XCTAssertEqual(vm.rows.map(\.detail), ["sam@example.com"])
    }

    func testNoVerifyWhereTheProjectSendsNoEmail() async {
        let server = FactorsServer([
            ["kind": "email", "email": "pat@example.com", "verified": false],
            ["kind": "password", "factor_id": UUID().uuidString.lowercased()],
        ])
        let vm = SignInMethodsViewModel(client: makeClient(server, methods: ["password"]))
        await vm.load()
        XCTAssertEqual(vm.rows.map(\.kind), ["email", "password"])
        XCTAssertFalse(vm.rows[0].needsConfirming, "the email routes are closed without magic_link")
        XCTAssertFalse(vm.canAddEmail)
    }

    // MARK: - Work overtaken by a change of session

    // blockWhile runs work to the end from inside the stub's dispatcher,
    // so it happens while that request is out (SessionLifecycleTests'
    // pattern). The work must send no request: the stub is serial.
    nonisolated private static func blockWhile(_ work: @escaping @Sendable () async -> Void) {
        let sem = DispatchSemaphore(value: 0)
        Task {
            await work()
            sem.signal()
        }
        waitBriefly(sem, "the work done while the request was out")
    }

    // waitBriefly waits on sem, failing the test rather than hanging the
    // stub's serial queue (and so the whole run) if it never comes.
    nonisolated private static func waitBriefly(_ sem: DispatchSemaphore, _ what: String) {
        if sem.wait(timeout: .now() + 5) == .timedOut {
            XCTFail("timed out waiting for \(what)")
        }
    }

    // signOutQuietly signs out without a request: with nothing stored,
    // signOut revokes nothing and only publishes nil.
    nonisolated private static func signOutQuietly(_ client: AuthClient, _ keychain: KeychainStorage) async {
        try? keychain.deleteAll()
        try? await client.signOut()
    }

    func testSigningOutWhileTheListLoadsShowsNothing() async throws {
        let server = passkeyOnly()
        let client = makeClient(server)
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        let keychain = self.keychain
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/factors" {
                Self.blockWhile { await Self.signOutQuietly(client, keychain) }
            }
            return server.handle(request)
        }
        await vm.load()
        XCTAssertEqual(vm.state, .signedOut)
        XCTAssertTrue(vm.methods.isEmpty, "the signed-out account's list was shown")
    }

    func testSomeoneElseSigningInWhileTheListLoadsShowsTheirList() async throws {
        let server = passkeyOnly()
        let client = makeClient(server)
        try await client.restoreSession()
        let vm = SignInMethodsViewModel(client: client)
        let store = TokenStore(keychain: keychain)
        let lists = AtomicInt()
        let release = DispatchSemaphore(value: 0)
        URLProtocolStub.reset { request in
            guard request.url?.path == "/v1/factors" else { return server.handle(request) }
            lists.increment()
            if lists.value == 1 {
                // Sam signs in while Pat's list is out.
                Self.blockWhile {
                    try? await store.save(TokenSnapshot(
                        accessToken: "sam", accessExpiresAt: Date().addingTimeInterval(900),
                        refreshToken: "rs", principalID: UUID(), scopes: ["user"]))
                    try? await client.restoreSession()
                }
                return server.handle(request)
            }
            // Sam's list waits until the test has looked.
            Self.waitBriefly(release, "the test to look at the dropped list")
            server.setMethods([["kind": "email", "email": "sam@example.com", "verified": true]])
            return server.handle(request)
        }
        await vm.load()
        XCTAssertTrue(vm.methods.isEmpty, "Pat's list was shown after Sam signed in")
        XCTAssertEqual(vm.state, .loading)
        release.signal()
        await vm.reload?.value
        XCTAssertEqual(vm.state, .ready)
        XCTAssertEqual(vm.rows.map(\.detail), ["sam@example.com"])
    }

    func testSigningOutWhileACodeIsAskedForShowsNothing() async throws {
        for refused in [false, true] {
            let server = passkeyOnly()
            if refused {
                server.addEmailRefusal = (409, "E_AUTH_EMAIL_ALREADY_SET")
            }
            try await TokenStore(keychain: keychain).save(TokenSnapshot(
                accessToken: "a", accessExpiresAt: Date().addingTimeInterval(900),
                refreshToken: "r", principalID: UUID(), scopes: ["user"]))
            let client = makeClient(server)
            try await client.restoreSession()
            let vm = SignInMethodsViewModel(client: client)
            await vm.load()
            let keychain = self.keychain
            URLProtocolStub.reset { request in
                if request.url?.path == "/v1/factors/email" {
                    Self.blockWhile { await Self.signOutQuietly(client, keychain) }
                }
                return server.handle(request)
            }
            await vm.requestEmailCode(email: "pat@example.com")
            XCTAssertEqual(vm.state, .signedOut, "refused: \(refused)")
            XCTAssertNil(vm.error, "refused: \(refused)")
        }
    }

    #if canImport(SwiftUI) && canImport(AppKit)
    func testTheViewRendersEachState() async {
        let vm = SignInMethodsViewModel(client: makeClient(passkeyOnly()))
        render(vm)
        await vm.load()
        render(vm)
        await vm.requestEmailCode(email: "pat@example.com")
        render(vm)
        await vm.remove(factorID: passkeyID)
        render(vm)
        try? keychain.deleteAll()
        await vm.load()
        XCTAssertEqual(vm.state, .signedOut)
        render(vm)
    }

    private func render(_ vm: SignInMethodsViewModel) {
        let host = NSHostingController(rootView: Form { SignInMethodsView(viewModel: vm) })
        host.view.frame = NSRect(origin: .zero, size: CGSize(width: 420, height: 600))
        host.view.layoutSubtreeIfNeeded()
    }
    #endif
}
