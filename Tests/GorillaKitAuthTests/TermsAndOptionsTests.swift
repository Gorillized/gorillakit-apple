import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

// The client's side of the terms gate and of GET /v1/sign_in_options,
// and the sign-in window's theme.
final class TermsAndOptionsTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!
    private let problemType = ["Content-Type": "application/problem+json"]

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    private func makeClient() -> AuthClient {
        AuthClient(
            config: AuthConfig.test(baseURL: baseURL, keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
    }

    // MARK: - The refusal's data

    func testTermsRequiredCarriesItsData() {
        let body = Data("""
            {"type":"about:blank","title":"Terms","status":401,"code":"E_AUTH_TERMS_REQUIRED","detail":"d",
             "data":{"terms_ticket":"tk","terms_version":"2026-12-23","terms_url":"https://example.com/terms",
                     "privacy_url":"https://example.com/privacy","new_account":true,"expires_in":900}}
            """.utf8)
        let err = AuthErrorMapper.map(status: 401, body: body, contentType: "application/problem+json; charset=utf-8")
        guard case .termsRequired(let required) = err else { return XCTFail("\(err)") }
        XCTAssertEqual(required.ticket, "tk")
        XCTAssertEqual(required.terms.version, "2026-12-23")
        XCTAssertEqual(required.terms.termsLink, URL(string: "https://example.com/terms"))
        XCTAssertEqual(required.terms.privacyLink, URL(string: "https://example.com/privacy"))
        XCTAssertTrue(required.newAccount)
        XCTAssertEqual(required.expiresIn, 900)
    }

    func testARefusalWithoutItsTicketCannotBeActedOn() {
        let body = Data(#"{"code":"E_AUTH_TERMS_REQUIRED","data":{"terms_version":"1"}}"#.utf8)
        XCTAssertEqual(
            AuthErrorMapper.map(status: 401, body: body, contentType: "application/problem+json"),
            .unexpectedStatus(status: 401, code: "E_AUTH_TERMS_REQUIRED"))
        let mismatch = Data(#"{"code":"E_AUTH_TERMS_VERSION_MISMATCH"}"#.utf8)
        XCTAssertEqual(
            AuthErrorMapper.map(status: 409, body: mismatch, contentType: "application/problem+json"),
            .unexpectedStatus(status: 409, code: "E_AUTH_TERMS_VERSION_MISMATCH"))
    }

    func testMismatchAndDeadTicket() {
        let mismatch = Data(#"{"code":"E_AUTH_TERMS_VERSION_MISMATCH","data":{"terms_version":"2","terms_url":"https://example.com/t2"}}"#.utf8)
        XCTAssertEqual(
            AuthErrorMapper.map(status: 409, body: mismatch, contentType: "application/problem+json"),
            .termsVersionMismatch(ProjectTerms(version: "2", termsURL: "https://example.com/t2", privacyURL: nil)))
        XCTAssertEqual(
            AuthErrorMapper.map(status: 401, body: problemJSON(code: "E_AUTH_TERMS_TICKET_INVALID"),
                                contentType: "application/problem+json"),
            .termsTicketInvalid)
    }

    func testOtherProblemsAndBodiesStillMap() {
        // A body that is not a problem document maps by status alone.
        XCTAssertEqual(
            AuthErrorMapper.map(status: 401, body: Data("nope".utf8), contentType: "text/plain"),
            AuthErrorMapper.map(status: 401, code: nil))
        XCTAssertEqual(
            AuthErrorMapper.map(status: 401, body: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                                contentType: "application/problem+json"), .mfaRequired)
        // A problem with data of another shape is still read.
        let odd = Data(#"{"code":"E_AUTH_MFA_INVALID","data":{"something":[1,2]}}"#.utf8)
        XCTAssertEqual(
            AuthErrorMapper.map(status: 401, body: odd, contentType: "application/problem+json"), .mfaInvalid)
        // Retry-After reaches the rate-limit case.
        XCTAssertEqual(
            AuthErrorMapper.map(status: 429, body: problemJSON(code: "E_RATE_LIMITED"),
                                contentType: "application/problem+json", retryAfter: " 42 "),
            .rateLimited(retryAfter: 42))
    }

    func testRetryAfterAsADate() {
        // Sun, 06 Nov 1994 08:49:37 GMT is 784111777.
        let then = Date(timeIntervalSince1970: 784_111_777)
        let header = "Sun, 06 Nov 1994 08:49:37 GMT"
        XCTAssertEqual(AuthErrorMapper.retryAfterSeconds(header, now: then.addingTimeInterval(-90)), 90)
        XCTAssertEqual(AuthErrorMapper.retryAfterSeconds(header, now: then.addingTimeInterval(5)), 0, "a past date is now")
        XCTAssertEqual(AuthErrorMapper.retryAfterSeconds("120", now: then), 120)
        XCTAssertNil(AuthErrorMapper.retryAfterSeconds("-3", now: then))
        XCTAssertNil(AuthErrorMapper.retryAfterSeconds("inf", now: then))
        XCTAssertNil(AuthErrorMapper.retryAfterSeconds("nan", now: then))
        XCTAssertEqual(AuthErrorMapper.retryAfterSeconds("1e300", now: then), 86_400, "a day at most")
        XCTAssertNil(AuthErrorMapper.retryAfterSeconds("soon", now: then))
        // Through the mapper, a date far ahead gives a wait.
        let err = AuthErrorMapper.map(
            status: 429, body: problemJSON(code: "E_RATE_LIMITED"),
            contentType: "application/problem+json", retryAfter: "Fri, 31 Dec 2100 23:59:59 GMT")
        guard case .rateLimited(let wait?) = err else { return XCTFail("\(err)") }
        XCTAssertGreaterThan(wait, 0)
    }

    func testOnlyWebLinksBecomeLinks() {
        let terms = ProjectTerms(version: "1", termsURL: "javascript:alert(1)", privacyURL: "  ")
        XCTAssertNil(terms.termsLink)
        XCTAssertNil(terms.privacyLink)
        XCTAssertNil(ProjectTerms(version: "1", termsURL: "file:///etc/passwd", privacyURL: nil).termsLink)
        XCTAssertNotNil(ProjectTerms(version: "1", termsURL: "http://localhost:8080/t", privacyURL: nil).termsLink)
    }

    // MARK: - The client

    func testSignInThrowsTermsRequiredAndAgreeingStoresTheSession() async throws {
        let principalID = UUID()
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/terms" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return .init(statusCode: 200, data: Data("""
                    {"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\(principalID.uuidString)","created":true}
                    """.utf8))
            }
            return .init(statusCode: 401, data: Data("""
                {"code":"E_AUTH_TERMS_REQUIRED","data":{"terms_ticket":"tk","terms_version":"v1","new_account":true,"expires_in":900}}
                """.utf8), headers: ["Content-Type": "application/problem+json"])
        }
        let client = makeClient()
        var required: TermsRequired?
        do {
            try await client.signInWithEmailCode(email: "alex@example.com", code: "482915")
            XCTFail("signed in without the terms")
        } catch AuthError.termsRequired(let r) {
            required = r
        }
        let stopped = try XCTUnwrap(required)
        let before = await MainActor.run { client.session }
        XCTAssertNil(before)

        let created = try await client.agreeToTerms(ticket: stopped.ticket, version: stopped.terms.version)
        XCTAssertTrue(created)
        let session = await MainActor.run { client.session }
        XCTAssertEqual(session?.principalID, principalID)
    }

    func testTheTermsHeaderIsSentOnlyWhenGiven() async throws {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data("""
                {"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\(UUID().uuidString)"}
                """.utf8))
        }
        let client = makeClient()
        try await client.signInWithEmailCode(email: "a@example.com", code: "111111", termsAgreed: "v1")
        try await client.signInWithGoogle(idToken: "t", nonce: "n", termsAgreed: "")
        try await client.signInWithApple(termsAgreed: "v1")
        try await client.signInWithApple()
        let sent = URLProtocolStub.recordedRequests().map { $0.value(forHTTPHeaderField: AuthClient.termsAgreedHeader) }
        XCTAssertEqual(sent, ["v1", nil, "v1", nil])
    }

    func testSignInOptionsAreReadWithoutASessionAndRemembered() async throws {
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sign_in_options")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            // The publishable key is what names the project.
            XCTAssertEqual(request.value(forHTTPHeaderField: AuthConfig.projectKeyHeader), "gk_pub_test")
            return .init(statusCode: 200, data: Data(
                #"{"methods":["apple","passkey"],"google_client_ids":[],"terms_version":"v1"}"#.utf8))
        }
        var config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        config.publishableKey = "gk_pub_test"
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        XCTAssertNil(client.cachedSignInOptions)
        let options = try await client.signInOptions()
        XCTAssertEqual(options.methods, ["apple", "passkey"])
        XCTAssertEqual(options.termsVersion, "v1")
        XCTAssertNil(options.termsUrl)
        XCTAssertEqual(client.cachedSignInOptions?.methods, ["apple", "passkey"])

        // A failure keeps the last answer.
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        do {
            _ = try await client.signInOptions()
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? AuthError, .unexpectedStatus(status: 500, code: nil))
        }
        XCTAssertEqual(client.cachedSignInOptions?.methods, ["apple", "passkey"])
    }

    func testTermsStatusAndAcceptUseTheSession() async throws {
        URLProtocolStub.reset { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/sessions/apple"):
                return .init(statusCode: 200, data: Data("""
                    {"access_token":"acc","refresh_token":"r","expires_in":900,"principal_id":"\(UUID().uuidString)"}
                    """.utf8))
            case ("GET", "/v1/terms"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer acc")
                return .init(statusCode: 200, data: Data(#"{"required":true,"terms_version":"v2","agreed_version":"v1"}"#.utf8))
            case ("POST", "/v1/terms"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer acc")
                return .init(statusCode: 200, data: Data(#"{"required":false,"terms_version":"v2","agreed_version":"v2"}"#.utf8))
            default:
                return .init(statusCode: 404, data: Data())
            }
        }
        let client = makeClient()
        try await client.signInWithApple()
        let status = try await client.termsStatus()
        XCTAssertTrue(status.required)
        XCTAssertEqual(status.termsVersion, "v2")
        let after = try await client.acceptTerms(version: "v2")
        XCTAssertFalse(after.required)
        let post = URLProtocolStub.recordedRequests().last
        let sent = (try? JSONSerialization.jsonObject(with: post?.httpBody ?? Data())) as? [String: Any]
        XCTAssertEqual(sent?["version"] as? String, "v2")
    }

    // MARK: - Words

    func testEveryNewErrorHasWords() {
        let terms = ProjectTerms(version: "1", termsURL: nil, privacyURL: nil)
        let cases: [AuthError] = [
            .googleSignInCancelled, .googleSignInFailed(message: "x"),
            .termsRequired(TermsRequired(ticket: "t", terms: terms, newAccount: true, expiresIn: 900)),
            .termsVersionMismatch(terms), .termsTicketInvalid,
            .emailCodeInvalid, .principalDeletionPending, .rateLimited(retryAfter: nil),
        ]
        for c in cases {
            XCTAssertFalse(c.errorDescription?.isEmpty ?? true, "\(c)")
        }
        XCTAssertNotEqual(AuthError.waitMessage(30), AuthError.waitMessage(120))
        XCTAssertNotEqual(AuthError.waitMessage(60), AuthError.waitMessage(120))
        XCTAssertTrue(AuthError.waitMessage(600).contains("10"))
    }

    func testFactorKindsFromTheServersNames() {
        XCTAssertEqual(FactorKind(method: "apple"), .apple)
        XCTAssertEqual(FactorKind(method: "google"), .google)
        XCTAssertEqual(FactorKind(method: "passkey"), .passkey)
        XCTAssertEqual(FactorKind(method: "magic_link"), .magicLink)
        XCTAssertEqual(FactorKind(method: "password"), .password)
        XCTAssertNil(FactorKind(method: "totp"))
    }

    #if canImport(SwiftUI)

    // MARK: - The theme

    func testThePlainTheme() {
        let theme = AuthScreenTheme.default
        XCTAssertEqual(theme.appName, "")
        XCTAssertNil(theme.logo)
        XCTAssertNil(theme.layout)
        XCTAssertEqual(theme.effectiveLayout, .circles, "with nothing chosen the layout is circles")
        XCTAssertEqual(theme.palette(for: .light), .standardLight)
        XCTAssertEqual(theme.palette(for: .dark), .standardDark)
        // With no accent, links are ink and the main button is ink on
        // light and white on dark.
        XCTAssertEqual(theme.accentColor(for: .light), AuthScreenPalette.standardLight.ink)
        XCTAssertEqual(theme.accentColor(for: .dark), AuthScreenPalette.standardDark.ink)
        XCTAssertEqual(theme.mainFill(for: .light), AuthScreenPalette.standardLight.ink)
        XCTAssertEqual(theme.mainText(for: .light), AuthScreenPalette.hex(0xFFFFFF))
        XCTAssertEqual(theme.mainFill(for: .dark), AuthScreenPalette.hex(0xFFFFFF))
        XCTAssertEqual(theme.mainText(for: .dark), AuthScreenPalette.standardDark.actionText)
        // The names of the old look still work.
        XCTAssertEqual(AuthScreenPalette.ledgerLight, .standardLight)
        XCTAssertEqual(AuthScreenPalette.ledgerDark, .standardDark)
    }

    func testAccentAndAppearance() {
        let navy = AuthScreenPalette.hex(0x1F3A7A)
        let pale = AuthScreenPalette.hex(0xC9E6FF)
        var theme = AuthScreenTheme(appName: "Example", logo: .asset("Logo"), accent: navy, accentDark: pale)
        XCTAssertEqual(theme.accentColor(for: .light), navy)
        XCTAssertEqual(theme.accentColor(for: .dark), pale)
        // The accent fills the main button in light, with white text;
        // in dark the main button is white, and the pale accent is for
        // links, ticks and the "Last used" circle.
        XCTAssertEqual(theme.mainFill(for: .light), navy)
        XCTAssertEqual(theme.mainText(for: .light), AuthScreenPalette.hex(0xFFFFFF))
        XCTAssertEqual(theme.mainFill(for: .dark), AuthScreenPalette.hex(0xFFFFFF))
        XCTAssertEqual(theme.mainText(for: .dark), AuthScreenPalette.standardDark.actionText)
        XCTAssertEqual(theme.markFill(for: .dark), pale)
        XCTAssertNotEqual(theme.markText(for: .dark), AuthScreenPalette.hex(0xFFFFFF))

        // With no dark accent, navy cannot be read on the dark card: a
        // light tint of it is made. A pale accent can, and stays.
        theme.accentDark = nil
        XCTAssertEqual(theme.accentColor(for: .dark), AuthScreenTheme.tint(of: navy))
        XCTAssertNotEqual(theme.accentColor(for: .dark), navy)
        theme.accent = pale
        XCTAssertEqual(theme.accentColor(for: .dark), pale)
        // In light the accent is the app's choice, whatever it is.
        XCTAssertEqual(theme.accentColor(for: .light), pale)
        theme.accent = navy
        XCTAssertLessThan(AuthError.waitMessage(.infinity).count, 200, "an endless wait is still a sentence")

        theme.appearance = .dark
        XCTAssertEqual(theme.resolved(.light), .dark)
        XCTAssertEqual(theme.palette(for: .light), .standardDark)
        theme.appearance = .light
        XCTAssertEqual(theme.resolved(.dark), .light)
        theme.appearance = .system
        XCTAssertEqual(theme.resolved(.dark), .dark)
    }

    func testTheIconsPathsParse() {
        // One square, drawn with each straight command, then closed.
        let square = SVGPath.path("M0 0H10V10L0 10Z")
        XCTAssertEqual(square.boundingRect, CGRect(x: 0, y: 0, width: 10, height: 10))
        // Relative commands and a curve.
        let relative = SVGPath.path("m2 2h4v4h-4zM0,0c1 0 2 1 2 2s1 2 2 2")
        XCTAssertFalse(relative.isEmpty)
        XCTAssertEqual(relative.boundingRect.maxX, 6, accuracy: 0.001)
        XCTAssertTrue(SVGPath.path("").isEmpty)
    }

    #endif
}
