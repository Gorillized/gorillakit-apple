import XCTest
@testable import GorillaKitAuth

// FakeWebDriver stands in for the web sign-in sheet: it notes what it
// was asked to show and answers with the address the test gives.
final class FakeWebDriver: WebSignInDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var shownURLs: [URL] = []
    private var schemes: [String] = []
    private let answer: @Sendable (URL) async throws -> URL

    init(_ answer: @escaping @Sendable (URL) async throws -> URL) {
        self.answer = answer
    }

    // coming back at `url`.
    convenience init(back url: String) {
        self.init { _ in URL(string: url)! }
    }

    var shown: [URL] { lock.withLock { shownURLs } }
    var callbackSchemes: [String] { lock.withLock { schemes } }

    func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
        lock.withLock {
            shownURLs.append(url)
            schemes.append(callbackScheme)
        }
        return try await answer(url)
    }
}

// Signing in with GitHub, X, Claude and ChatGPT through AuthClient.
final class ProviderSignInTests: XCTestCase {
    private var keychainService: String!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    // MARK: - The whole way

    func testASignInSendsTheChallengeThenTheTicketWithItsVerifier() async throws {
        answer()
        let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t-1&gk_provider=github")
        let client = makeClient(web)
        let credential = try await client.authorizeWithProvider(.github)
        try await client.signInWithProvider(credential, termsAgreed: "v1")

        XCTAssertEqual(web.shown.map(\.absoluteString), ["https://provider.test/authorize?state=s"])
        XCTAssertEqual(web.callbackSchemes, ["divelab"])
        let requests = URLProtocolStub.recordedRequests()
        XCTAssertEqual(requests.map { $0.url?.path }, ["/v1/sign_in_providers/github/start", "/v1/sessions/provider"])
        let start = try body(requests[0]), finish = try body(requests[1])
        XCTAssertEqual(start["return_to"] as? String, "divelab://sign-in")
        XCTAssertEqual(start["purpose"] as? String, "sign_in")
        XCTAssertEqual(finish["ticket"] as? String, "t-1")
        let verifier = try XCTUnwrap(finish["verifier"] as? String)
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertEqual(start["code_challenge"] as? String, ProviderVerifier.challenge(for: verifier))
        XCTAssertNil(start["verifier"], "the verifier leaves the app only with the ticket")
        XCTAssertNil(finish["restore"])
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: AuthClient.termsAgreedHeader), "v1")
        let session = await MainActor.run { client.session }
        XCTAssertEqual(session?.principalID, principalID)
    }

    // The challenge is the one of RFC 7636, appendix B.
    func testTheChallengeIsS256() {
        XCTAssertEqual(
            ProviderVerifier.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertNotEqual(ProviderVerifier.make().verifier, ProviderVerifier.make().verifier)
    }

    func testPrintingACredentialShowsNoSecret() {
        let credential = ProviderCredential(provider: .x, ticket: "secret-ticket", verifier: "secret-verifier")
        let pending = PrimaryPending(factorKind: .x, email: "", provider: credential)
        for text in ["\(credential)", String(reflecting: credential), "\(pending)", String(reflecting: pending)] {
            XCTAssertFalse(text.contains("secret"), text)
        }
        var dumped = ""
        dump(credential, to: &dumped)
        XCTAssertFalse(dumped.contains("secret"), dumped)
    }

    // MARK: - Not coming back with a ticket

    func testClosingThePageAndSayingNoAreBothCancelled() async {
        answer()
        let closed = FakeWebDriver { _ in throw CancellationError() }
        let refused = FakeWebDriver(back: "divelab://sign-in?gk_signin_error=cancelled&gk_provider=x")
        for web in [closed, refused] {
            await assertThrows(.providerSignInCancelled(.x)) {
                _ = try await self.makeClient(web).authorizeWithProvider(.x)
            }
        }
    }

    // Cancelled before there is a page: a cancelled request must not
    // read as a network failure.
    func testCancellingWhileAuthIsAskedIsCancelled() async throws {
        let asked = expectation(description: "auth was asked")
        URLProtocolStub.reset { _ in
            asked.fulfill()
            Thread.sleep(forTimeInterval: 1)
            return .init(statusCode: 500, data: Data())
        }
        let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=x")
        let client = makeClient(web)
        let asking = Task { try await client.authorizeWithProvider(.x) }
        await fulfillment(of: [asked], timeout: 5)
        asking.cancel()
        await assertThrows(.providerSignInCancelled(.x)) { _ = try await asking.value }
        XCTAssertEqual(web.shown, [])
    }

    func testOtherAnswersFail() async {
        answer()
        for back in [
            "divelab://sign-in?gk_signin_error=failed&gk_provider=x",
            "divelab://sign-in?gk_provider=x",
            "divelab://sign-in?gk_ticket=&gk_provider=x",
            "divelab://sign-in?gk_ticket=t",
            "divelab://sign-in?gk_ticket=t&gk_ticket=u&gk_provider=x",
            "divelab://sign-in?gk_ticket=t&gk_ticket=&gk_provider=x",
            "divelab://sign-in?gk_ticket=t&gk_provider=x&gk_provider=x",
            "divelab://sign-in?gk_ticket=t&gk_provider=github&gk_provider=x",
            "divelab://sign-in?gk_signin_error=cancelled&gk_signin_error=failed&gk_provider=x",
            "divelab://sign-in?gk_ticket=t&gk_provider=github",
            "divelab://elsewhere?gk_ticket=t&gk_provider=x",
            "divelab://sign-in/more?gk_ticket=t&gk_provider=x",
            "other://sign-in?gk_ticket=t&gk_provider=x",
        ] {
            await assertFails(.x, back) {
                _ = try await self.makeClient(FakeWebDriver(back: back)).authorizeWithProvider(.x)
            }
        }
        await assertFails(.x, "no sheet") {
            _ = try await self.makeClient(FakeWebDriver { _ in throw WebSignInError(description: "no") })
                .authorizeWithProvider(.x)
        }
    }

    // The return URL's own query is kept, and a slash after a bare
    // host changes nothing.
    func testTheReturnAddressMayHaveAQueryOfItsOwn() {
        let expected = URL(string: "divelab://sign-in?from=app")!
        for back in ["divelab://sign-in?from=app&gk_ticket=t&gk_provider=claude",
                     "DIVELAB://sign-in/?gk_provider=claude&gk_ticket=t"] {
            XCTAssertEqual(
                ProviderReturn.read(URL(string: back)!, expecting: expected, provider: .claude), .ticket("t"))
        }
    }

    // The system's sheet takes only web addresses: anything else is
    // refused before it.
    func testOnlyAWebAddressIsShown() async {
        for address in ["file:///etc/passwd", "javascript:alert(1)", "http://provider.test/a", "", "https://"] {
            answer(page: address)
            let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=x")
            await assertFails(.x, address) { _ = try await self.makeClient(web).authorizeWithProvider(.x) }
            XCTAssertEqual(web.shown, [], address)
        }
        answer(page: "http://localhost:8080/authorize")
        let local = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=x")
        _ = try? await makeClient(local).authorizeWithProvider(.x)
        XCTAssertEqual(local.shown.count, 1, "a server on this machine is fine")
    }

    // MARK: - The return URL

    func testWithoutAnAddressInTheAppsSchemeNothingIsAsked() async {
        answer()
        for address in [nil, "https://example.com/back", "javascript:x", "no-scheme"] {
            let web = FakeWebDriver(back: "divelab://sign-in")
            let client = makeClient(web, returnURL: address)
            XCTAssertNil(client.config.providerCallback, address ?? "none")
            await assertFails(.github, address ?? "none") { _ = try await client.authorizeWithProvider(.github) }
            XCTAssertEqual(web.shown, [])
        }
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, 0)
    }

    func testTheConfigDocumentTakesAReturnURLAndTheNewMethods() throws {
        let document = Data("""
            {"gkit_config_version":1,"publishable_key":"gk_pub_x",
             "blocks":{"auth":{"url":"https://auth.test","enabled_methods":["github","x","claude","chatgpt","totp"]}}}
            """.utf8)
        let config = try AuthConfig(document: document, signInReturnURL: URL(string: "DiveLab://sign-in"))
        XCTAssertEqual(config.providerCallback?.scheme, "divelab")
        XCTAssertEqual(config.enabledFactors, [.github, .x, .claude, .chatgpt])
        XCTAssertNil(try AuthConfig(document: document).providerCallback)
    }

    // MARK: - Refusals

    func testTheServersRefusalsHaveCasesOfTheirOwn() async {
        for (status, code, expected) in [
            (401, "E_AUTH_PROVIDER_TICKET_INVALID", AuthError.providerTicketInvalid),
            (400, "E_AUTH_RETURN_URL_NOT_ALLOWED", .returnURLNotAllowed),
            (503, "E_AUTH_PROVIDER_UNAVAILABLE", .providerUnavailable),
            (409, "E_AUTH_NO_ACCOUNT", .noAccount),
        ] {
            XCTAssertEqual(AuthErrorMapper.map(status: status, code: code), expected)
            XCTAssertFalse(expected.refusesTheToken)
            XCTAssertFalse(expected.endsSession)
        }
        XCTAssertTrue(AuthError.providerUnavailable.isRetryable)
        XCTAssertEqual(
            AuthError.providerSignInFailed(.chatgpt, message: "").errorDescription,
            "Couldn\u{2019}t sign in with ChatGPT. Try again.")
    }

    // MARK: - Adding one to an account

    func testLinkingAsksForTheLinkPurposeAndSendsTheTicketSignedIn() async throws {
        let factor = UUID()
        answer(factor: factor)
        let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t-2&gk_provider=chatgpt")
        let client = makeClient(web)
        await assertThrows(.noSession) { _ = try await client.linkProvider(.chatgpt) }
        XCTAssertEqual(web.shown, [], "a signed-out person sees no page")

        try await client.signInWithEmailCode(email: "a@b.co", code: "123456")
        let linked = try await client.linkProvider(.chatgpt)
        XCTAssertEqual(linked, factor)
        let requests = URLProtocolStub.recordedRequests()
        XCTAssertEqual(try body(requests[1])["purpose"] as? String, "link")
        let link = try XCTUnwrap(requests.last)
        XCTAssertEqual(link.url?.path, "/v1/factors/provider")
        XCTAssertEqual(link.value(forHTTPHeaderField: "Authorization"), "Bearer a")
        let sent = try body(link)
        XCTAssertEqual(sent["ticket"] as? String, "t-2")
        XCTAssertEqual(
            try body(requests[1])["code_challenge"] as? String,
            ProviderVerifier.challenge(for: try XCTUnwrap(sent["verifier"] as? String)))
    }

    // Only linking says who is signed in as it starts.
    func testOnlyTheLinkPurposeStartsWithTheSession() async throws {
        answer()
        let client = makeClient(FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=x"))
        await assertThrows(.noSession) { _ = try await client.authorizeWithProvider(.x, purpose: .link) }
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, 0)

        try await client.signInWithEmailCode(email: "a@b.co", code: "123456")
        _ = try await client.authorizeWithProvider(.x)
        _ = try await client.authorizeWithProvider(.x, purpose: .link)
        let starts = URLProtocolStub.recordedRequests().filter { $0.url?.path.hasSuffix("/start") == true }
        XCTAssertEqual(starts.map { $0.value(forHTTPHeaderField: "Authorization") }, [nil, "Bearer a"])
        XCTAssertEqual(try starts.map { try body($0)["purpose"] as? String }, ["sign_in", "link"])
    }

    // A token auth no longer takes is refreshed and the start sent once
    // more, as in every other signed-in call.
    func testAnExpiredTokenIsRefreshedAsLinkingStarts() async throws {
        let principal = principalID.uuidString
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/start") {
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new" else {
                    return .init(statusCode: 401, data: Data())
                }
                return .init(statusCode: 200, data: Data(
                    #"{"authorize_url":"https://provider.test/a","expires_in":600}"#.utf8))
            }
            let token = path == "/v1/sessions/email_code" ? "old" : "new"
            return .init(statusCode: 200, data: Data(
                #"{"access_token":"\#(token)","refresh_token":"r","expires_in":900,"principal_id":"\#(principal)"}"#.utf8))
        }
        let web = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=x")
        let client = makeClient(web)
        try await client.signInWithEmailCode(email: "a@b.co", code: "123456")
        _ = try await client.authorizeWithProvider(.x, purpose: .link)
        let starts = URLProtocolStub.recordedRequests().filter { $0.url?.path.hasSuffix("/start") == true }
        XCTAssertEqual(starts.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer old", "Bearer new"])
        XCTAssertEqual(web.shown.count, 1)
    }

    // MARK: - Signing out meanwhile

    // The answer of a sign-in that was under way as the app signed out
    // must not sign the person in: whichever way it was, it is dropped
    // and its session ended on the server.
    func testASignOutDropsTheSignInUnderWay() async throws {
        let ways: [(String, @Sendable (AuthClient) async throws -> Void)] = [
            ("/v1/sessions/provider", {
                try await $0.signInWithProvider(ProviderCredential(provider: .x, ticket: "t", verifier: "v")) }),
            ("/v1/sessions/google", { try await $0.signInWithGoogle(idToken: "i", nonce: "n") }),
            ("/v1/sessions/password", { try await $0.signInWithPassword(email: "a@b.co", password: "p") }),
            ("/v1/sessions/email_code", { try await $0.signInWithEmailCode(email: "a@b.co", code: "123456") }),
            ("/v1/sessions/magic_link/redeem", { _ = try await $0.redeemMagicLink(token: "l") }),
            ("/v1/sessions/terms", { _ = try await $0.agreeToTerms(ticket: "t", version: "v") }),
            ("/v1/sessions/apple", { try await $0.signInWithApple() }),
        ]
        for (path, signIn) in ways {
            let asked = expectation(description: "asked \(path)"), revoked = expectation(description: "revoked \(path)")
            let answered = DispatchSemaphore(value: 0)
            let principal = principalID.uuidString
            URLProtocolStub.reset { request in
                if request.url?.path == "/v1/sessions/revoke" {
                    revoked.fulfill()
                    return .init(statusCode: 200, data: Data(#"{"revoked":true}"#.utf8))
                }
                asked.fulfill()
                _ = answered.wait(timeout: .now() + 5)
                return .init(statusCode: 200, data: Data(
                    #"{"access_token":"late","refresh_token":"late-r","expires_in":900,"principal_id":"\#(principal)","factor_id":"\#(principal)","kind":"signin"}"#.utf8))
            }
            let client = makeClient(FakeWebDriver(back: "divelab://sign-in"))
            let signingIn = Task { try await signIn(client) }
            await fulfillment(of: [asked], timeout: 5)
            try await client.signOut()
            answered.signal()
            do {
                try await signingIn.value
                XCTFail("\(path) signed in")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(path): \(error)")
            }
            let session = await MainActor.run { client.session }
            XCTAssertNil(session, path)
            await assertThrows(.noSession) { _ = try await client.getToken() }
            await fulfillment(of: [revoked], timeout: 5)
            let revoke = try XCTUnwrap(URLProtocolStub.recordedRequests().last)
            XCTAssertEqual(revoke.value(forHTTPHeaderField: "Authorization"), "Bearer late", path)
            XCTAssertEqual(try body(revoke)["refresh_token"] as? String, "late-r", path)

            // Signing in afterwards works as ever.
            answer()
            try await client.signInWithEmailCode(email: "a@b.co", code: "123456")
            let after = await MainActor.run { client.session }
            XCTAssertNotNil(after, path)
            try await client.signOut()
        }
    }

    // MARK: - Making the account from a sign-in code

    func testCreateAccountIsSentOnlyWhenAsked() async throws {
        answer()
        let client = makeClient(FakeWebDriver(back: "divelab://sign-in"))
        try await client.signInWithEmailCode(email: "a@b.co", code: "123 456")
        try await client.signInWithEmailCode(email: "a@b.co", code: "123456", createAccount: true)
        let bodies = try URLProtocolStub.recordedRequests().map(body)
        XCTAssertNil(bodies[0]["create_account"])
        XCTAssertEqual(bodies[1]["create_account"] as? Bool, true)
        XCTAssertEqual(bodies.map { $0["code"] as? String }, ["123456", "123456"])

        answer()
        _ = try? await client.redeemMagicLink(token: "link")
        _ = try? await client.redeemMagicLink(token: "link", createAccount: true)
        XCTAssertEqual(
            try URLProtocolStub.recordedRequests().map { try body($0)["create_account"] as? Bool }, [nil, true])
    }

    // MARK: - Helpers

    private func makeClient(_ web: WebSignInDriver, returnURL: String? = "divelab://sign-in") -> AuthClient {
        let config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!, keychainService: keychainService,
            signInReturnURL: returnURL.flatMap { URL(string: $0) })
        return AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            webDriver: web, keychain: KeychainStorage(service: keychainService, accessGroup: nil),
            clock: { Date() })
    }

    private func answer(page: String = "https://provider.test/authorize?state=s", factor: UUID = UUID()) {
        let principal = principalID.uuidString
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/start") {
                return .init(statusCode: 200, data: Data(#"{"authorize_url":"\#(page)","expires_in":600}"#.utf8))
            }
            if path == "/v1/factors/provider" {
                return .init(statusCode: 200, data: Data(
                    #"{"factor_id":"\#(factor.uuidString)","kind":"chatgpt"}"#.utf8))
            }
            return .init(statusCode: 200, data: Data(
                #"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principal)"}"#.utf8))
        }
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func assertThrows(
        _ expected: AuthError, line: UInt = #line, _ work: () async throws -> Void
    ) async {
        do {
            try await work()
            XCTFail("nothing was thrown", line: line)
        } catch {
            XCTAssertEqual(error as? AuthError, expected, line: line)
        }
    }

    private func assertFails(
        _ provider: SignInProvider, _ what: String, line: UInt = #line, _ work: () async throws -> Void
    ) async {
        do {
            try await work()
            XCTFail("nothing was thrown: \(what)", line: line)
        } catch AuthError.providerSignInFailed(let named, _) {
            XCTAssertEqual(named, provider, what, line: line)
        } catch {
            XCTFail("\(error): \(what)", line: line)
        }
    }
}
