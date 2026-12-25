import XCTest
import CryptoKit
@testable import GorillaKitAuth

// The sign-in window's state machine, driven against a stubbed server.
@MainActor
final class AuthScreenViewModelTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        let storage = KeychainStorage(service: keychainService, accessGroup: nil)
        try? storage.deleteAll()
        URLProtocolStub.clear()
    }

    // MARK: - The two first views

    func testChangingViewsKeepsTheEmailAndClearsTheError() async {
        let vm = makeViewModel(methods: [.apple, .magicLink])
        vm.email = "alex@example"
        await vm.continueWithEmail()
        XCTAssertEqual(vm.entryProblem, .invalidEmail)
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty, "a bad address was sent")

        vm.email = "alex@example.com"
        vm.show(.signUp)
        XCTAssertEqual(vm.view, .signUp)
        XCTAssertEqual(vm.email, "alex@example.com")
        XCTAssertNil(vm.entryProblem)
        vm.show(.signIn)
        XCTAssertEqual(vm.view, .signIn)
        XCTAssertEqual(vm.email, "alex@example.com")
    }

    func testModeChoosesTheFirstView() {
        XCTAssertEqual(makeViewModel(methods: [.apple], mode: .signUp).view, .signUp)
        XCTAssertEqual(makeViewModel(methods: [.apple]).view, .signIn)
    }

    func testLooksLikeEmail() {
        for good in ["a@b.co", "alex.smith+dive@example.com"] {
            XCTAssertTrue(AuthScreenViewModel.looksLikeEmail(good), good)
        }
        for bad in ["", "alex", "alex@example", "@example.com", "a b@example.com", "a@b@c.com", "a@.com", "a@b."] {
            XCTAssertFalse(AuthScreenViewModel.looksLikeEmail(bad), bad)
        }
    }

    // MARK: - Which rows show

    func testRowsFollowTheMethodsTheTermsAndTheGoogleProvider() {
        let all: Set<FactorKind> = [.apple, .google, .passkey, .magicLink, .password]

        // Without terms: every row on both views; Google only with the
        // app's provider.
        var vm = makeViewModel(methods: all, google: true)
        XCTAssertEqual(vm.rows(for: .signIn), [.apple, .google, .passkey])
        XCTAssertEqual(vm.rows(for: .signUp), [.apple, .google, .passkey])
        XCTAssertFalse(vm.showsTermsTick)
        XCTAssertTrue(vm.showsEmail)
        XCTAssertTrue(vm.showsPassword)
        vm.show(.signUp)
        XCTAssertFalse(vm.showsPassword, "a password is only for signing in")
        XCTAssertFalse(vm.showsTermsTick, "no terms, no tick box")

        vm = makeViewModel(methods: all, google: false)
        XCTAssertEqual(vm.rows(for: .signIn), [.apple, .passkey])
        XCTAssertFalse(vm.hasGoogle)

        // With terms: no passkey on Sign up, and the tick box there.
        vm = makeViewModel(methods: all, google: true, terms: terms())
        XCTAssertEqual(vm.rows(for: .signIn), [.apple, .google, .passkey])
        XCTAssertEqual(vm.rows(for: .signUp), [.apple, .google])
        XCTAssertFalse(vm.showsTermsTick, "the tick box is the Sign up view's")
        vm.show(.signUp)
        XCTAssertTrue(vm.showsTermsTick)
        XCTAssertEqual(vm.rows, [.apple, .google])

        // Only what is offered.
        vm = makeViewModel(methods: [.passkey], google: true)
        XCTAssertEqual(vm.rows(for: .signIn), [.passkey])
        XCTAssertFalse(vm.showsEmail)
        vm = makeViewModel(methods: [.password])
        XCTAssertEqual(vm.rows, [])
        XCTAssertTrue(vm.showsEmail)
        vm.show(.signUp)
        XCTAssertFalse(vm.showsEmail, "a password cannot make an account")
        vm = makeViewModel(methods: [])
        XCTAssertEqual(vm.rows, [])
        XCTAssertFalse(vm.showsEmail)
    }

    func testLoadOptionsReadsTheProjectsMethodsAndTerms() async {
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sign_in_options")
            XCTAssertEqual(request.httpMethod, "GET")
            return .init(statusCode: 200, data: Data("""
                {"methods":["apple","google","magic_link","totp"],"google_client_ids":["ios-client"],
                 "terms_version":"2026-12-23","terms_url":"https://example.com/terms","privacy_url":"https://example.com/privacy"}
                """.utf8))
        }
        let client = makeClient()
        var asked: GoogleSignInRequest?
        let vm = AuthScreenViewModel(
            auth: client,
            google: { request in
                asked = request
                throw CancellationError()
            },
            onComplete: { _ in })
        XCTAssertNil(vm.methods, "nothing is known before auth answers")
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.apple, .google, .magicLink])
        XCTAssertEqual(vm.terms, terms())
        XCTAssertEqual(vm.rows(for: .signIn), [.apple, .google])

        // The provider is handed the project's client ids.
        await vm.signInWithGoogle()
        XCTAssertEqual(asked?.clientIDs, ["ios-client"])

        // A window opened again draws from the last answer at once.
        let again = AuthScreenViewModel(auth: client, onComplete: { _ in })
        XCTAssertEqual(again.methods, [.apple, .google, .magicLink])
        XCTAssertEqual(again.terms, terms())
    }

    func testAnExplicitListOverridesTheMethodsButNotTheTerms() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data("""
                {"methods":["apple","google","magic_link"],"google_client_ids":[],"terms_version":"2026-12-23","terms_url":"https://example.com/terms"}
                """.utf8))
        }
        let vm = AuthScreenViewModel(auth: makeClient(), methods: [.passkey], onComplete: { _ in })
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.passkey])
        XCTAssertEqual(vm.terms?.version, "2026-12-23")
        XCTAssertNil(vm.terms?.privacyURL)
    }

    func testWhenAuthCannotBeReachedEveryWayIsOffered() async {
        URLProtocolStub.reset { _ in .init(statusCode: 503, data: Data()) }
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.apple, .google, .passkey, .magicLink, .password])
        XCTAssertNil(vm.terms)

        // What the config document said is kept.
        var config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        config.enabledMethods = ["apple", "google"]
        let fromConfig = AuthScreenViewModel(auth: makeClient(config: config), onComplete: { _ in })
        XCTAssertEqual(fromConfig.methods, [.apple, .google])
        await fromConfig.loadOptions()
        XCTAssertEqual(fromConfig.methods, [.apple, .google])
    }

    // MARK: - Apple

    func testAppleSignsInAndReportsTheSession() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.appleOK()) }
        var completed: Session?
        let vm = makeViewModel(methods: [.apple], onComplete: { completed = $0 })
        await vm.signInWithApple()
        guard case .signedIn(let session) = vm.state else {
            return XCTFail("state is \(vm.state)")
        }
        XCTAssertEqual(session.principalID, principalID)
        XCTAssertEqual(completed?.principalID, principalID)
        XCTAssertNil(vm.activity)
    }

    func testClosingApplesSheetShowsNoError() async {
        let driver = FakeAppleDriver()
        driver.override = { _ in throw AuthError.appleSignInCancelled }
        let vm = makeViewModel(methods: [.apple], client: makeClient(driver: driver))
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertNil(vm.error)
    }

    func testARefusalIsShownOnTheViewItHappenedOn() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 401, data: problemJSON(code: "E_AUTH_APPLE_TOKEN_INVALID"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        let vm = makeViewModel(methods: [.apple])
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.error, .appleTokenInvalid)
    }

    // MARK: - The terms header

    func testTheTermsHeaderGoesWithASignUpThatTickedTheBox() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.appleOK()) }
        let vm = makeViewModel(methods: [.apple], mode: .signUp, terms: terms())
        vm.agreesToTerms = true
        await vm.signInWithApple()
        XCTAssertEqual(termsHeader(of: "/v1/sessions/apple"), "2026-12-23")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testNoTermsHeaderWithoutTheTickOrOnSignIn() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.appleOK()) }
        // Sign up, box not ticked.
        var vm = makeViewModel(methods: [.apple], mode: .signUp, terms: terms())
        await vm.signInWithApple()
        XCTAssertNotNil(request(to: "/v1/sessions/apple"), "nothing was sent")
        XCTAssertNil(termsHeader(of: "/v1/sessions/apple"))

        // Sign in, though the box was ticked on the other view.
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.appleOK()) }
        vm = makeViewModel(methods: [.apple], mode: .signUp, terms: terms())
        vm.agreesToTerms = true
        vm.show(.signIn)
        await vm.signInWithApple()
        XCTAssertNotNil(request(to: "/v1/sessions/apple"), "nothing was sent")
        XCTAssertNil(termsHeader(of: "/v1/sessions/apple"))
    }

    func testATickIsForTheTermsThePersonSaw() async {
        // The window opened with what it knew; auth then names newer
        // terms. The tick does not carry over to them.
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(
                #"{"methods":["apple"],"google_client_ids":[],"terms_version":"2027-01-15"}"#.utf8))
        }
        let vm = AuthScreenViewModel(auth: makeClient(), mode: .signUp, onComplete: { _ in })
        vm.setOptionsForTesting(methods: [.apple], terms: terms())
        vm.agreesToTerms = true
        await vm.loadOptions()
        XCTAssertEqual(vm.terms?.version, "2027-01-15")
        XCTAssertFalse(vm.agreesToTerms)

        // The same terms again leave the tick alone.
        vm.agreesToTerms = true
        await vm.loadOptions()
        XCTAssertTrue(vm.agreesToTerms)
    }

    func testTheTermsHeaderGoesAgainWithTheAuthenticatorCode() async {
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["mfa_code"] != nil {
                return .init(statusCode: 200, data: encodeJSON(PostSessionPasswordResponse(
                    accessToken: "a", expiresIn: 900, factorId: UUID(),
                    principalId: self.principalID, refreshToken: "r")))
            }
            return self.problem(401, "E_AUTH_MFA_REQUIRED")
        }
        let vm = AuthScreenViewModel(
            auth: makeClient(), mode: .signUp, methods: [.google],
            google: { request in GoogleCredential(idToken: "g") },
            onComplete: { _ in })
        vm.setOptionsForTesting(methods: [.google], terms: terms())
        vm.agreesToTerms = true
        await vm.signInWithGoogle()
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        let sent = URLProtocolStub.recordedRequests().map { $0.value(forHTTPHeaderField: "Gk-Terms-Agreed") }
        XCTAssertEqual(sent, ["2026-12-23", "2026-12-23"])
    }

    func testTheTermsHeaderGoesWithTheEmailedCodeNotTheRequestForIt() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/magic_link/request" {
                return .init(statusCode: 202, data: Data())
            }
            return .init(statusCode: 200, data: self.emailCodeOK())
        }
        let vm = makeViewModel(methods: [.magicLink], mode: .signUp, terms: terms())
        vm.email = " alex@example.com "
        vm.agreesToTerms = true
        await vm.continueWithEmail()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.email, "alex@example.com")
        XCTAssertEqual(body(of: "/v1/sessions/magic_link/request")?["kind"] as? String, "signup")
        XCTAssertEqual(body(of: "/v1/sessions/magic_link/request")?["code_only"] as? Bool, true, "no link in an app's email")

        await vm.submitCode("482 915")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(termsHeader(of: "/v1/sessions/email_code"), "2026-12-23")
        XCTAssertEqual(body(of: "/v1/sessions/email_code")?["code"] as? String, "482915")
    }

    func testATickedSignUpTheServerStillStopsShowsTheStep() async {
        // The terms changed between the window's reading them and the
        // sign-up: the header names an old version, so the server asks.
        URLProtocolStub.reset { _ in self.termsRequired(version: "2027-01-15", newAccount: true) }
        let vm = makeViewModel(methods: [.apple], mode: .signUp, terms: terms())
        vm.agreesToTerms = true
        await vm.signInWithApple()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(prompt.terms.version, "2027-01-15")
        XCTAssertFalse(prompt.ticked, "the newer terms were never ticked")
    }

    // MARK: - The terms step

    func testTermsRequiredThenAgreeingOpensTheSession() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/terms" {
                return .init(statusCode: 200, data: Data("""
                    {"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\(self.principalID.uuidString)","created":true}
                    """.utf8))
            }
            return self.termsRequired(version: "2026-12-23", newAccount: true)
        }
        var completed: Session?
        let vm = makeViewModel(methods: [.apple], onComplete: { completed = $0 })
        await vm.signInWithApple()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(prompt.newAccount)
        XCTAssertEqual(prompt.ticket, "ticket-1")
        XCTAssertEqual(prompt.terms, terms())
        XCTAssertEqual(prompt.phase, .asking)
        XCTAssertNil(completed)
        XCTAssertNil(vm.error)

        // Not without the tick.
        await vm.agreeToTerms()
        XCTAssertNil(body(of: "/v1/sessions/terms"))

        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .signedIn(let session) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(session.principalID, principalID)
        XCTAssertEqual(completed?.principalID, principalID)
        let sent = body(of: "/v1/sessions/terms")
        XCTAssertEqual(sent?["ticket"] as? String, "ticket-1")
        XCTAssertEqual(sent?["version"] as? String, "2026-12-23")
    }

    func testAnExistingAccountIsAskedAgainAndCanLeave() async {
        URLProtocolStub.reset { _ in self.termsRequired(version: "2027-01-15", newAccount: false) }
        let vm = makeViewModel(methods: [.apple], mode: .signUp)
        await vm.signInWithApple()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(prompt.newAccount)

        vm.leaveTerms()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.view, .signIn)
    }

    func testChangedTermsAreShownUntickedAndTheTicketGoesAgain() async {
        URLProtocolStub.reset { request in
            guard request.url?.path == "/v1/sessions/terms" else {
                return self.termsRequired(version: "2026-12-23", newAccount: true)
            }
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["version"] as? String == "2027-01-15" {
                return .init(statusCode: 200, data: self.emailCodeOK())
            }
            return .init(statusCode: 409, data: Data("""
                {"code":"E_AUTH_TERMS_VERSION_MISMATCH","title":"t","detail":"d",
                 "data":{"terms_version":"2027-01-15","terms_url":"https://example.com/terms-2","privacy_url":"https://example.com/privacy"}}
                """.utf8), headers: ["Content-Type": "application/problem+json"])
        }
        let vm = makeViewModel(methods: [.apple])
        await vm.signInWithApple()
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(prompt.phase, .changed)
        XCTAssertFalse(prompt.ticked)
        XCTAssertEqual(prompt.ticket, "ticket-1", "the ticket still works")
        XCTAssertEqual(prompt.terms.version, "2027-01-15")
        XCTAssertEqual(prompt.terms.termsURL, "https://example.com/terms-2")
        XCTAssertNil(vm.error, "the step says it in its own words")

        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        let posts = URLProtocolStub.recordedRequests().filter { $0.url?.path == "/v1/sessions/terms" }
        XCTAssertEqual(posts.count, 2)
    }

    func testADeadTicketLeavesOnlyStartAgain() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/terms" {
                return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_TERMS_TICKET_INVALID"),
                             headers: ["Content-Type": "application/problem+json"])
            }
            return self.termsRequired(version: "2026-12-23", newAccount: true)
        }
        let vm = makeViewModel(methods: [.apple], mode: .signUp)
        await vm.signInWithApple()
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(prompt.phase, .timedOut)
        XCTAssertFalse(prompt.ticked)

        // Nothing more is sent for this ticket.
        let before = URLProtocolStub.recordedRequests().count
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, before)

        vm.leaveTerms()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.view, .signIn)
    }

    func testAnotherFailureAtTheTermsStepKeepsTheStep() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/terms" {
                return .init(statusCode: 500, data: Data())
            }
            return self.termsRequired(version: "2026-12-23", newAccount: true)
        }
        let vm = makeViewModel(methods: [.apple])
        await vm.signInWithApple()
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(prompt.ticked)
        XCTAssertEqual(vm.error, .unexpectedStatus(status: 500, code: nil))
    }

    // MARK: - The emailed code

    func testAWrongCodeStaysOnTheStepUntilThePersonTypesAgain() async {
        let vm = await codeStep { _ in
            .init(statusCode: 401, data: problemJSON(code: "E_AUTH_EMAIL_CODE_INVALID"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        await vm.submitCode("111111")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .wrong)
        XCTAssertNil(vm.error, "the step says it in its own words")

        vm.codeChanged(to: "1")
        guard case .emailCode(let typing) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(typing.phase, .entering)
    }

    func testAFailedResendIsNotHiddenBehindTheWrongCode() async {
        let vm = await codeStep { request in
            request.url?.path == "/v1/sessions/email_code"
                ? self.problem(401, "E_AUTH_EMAIL_CODE_INVALID")
                : .init(statusCode: 500, data: Data())
        }
        await vm.submitCode("111111")
        // Now asking for a new code fails.
        URLProtocolStub.reset { _ in
            .init(statusCode: 429, data: problemJSON(code: "E_RATE_LIMITED"),
                  headers: ["Content-Type": "application/problem+json", "Retry-After": "60"])
        }
        await vm.resendCode()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .entering, "the step still says the code is wrong")
        XCTAssertEqual(vm.error, .rateLimited(retryAfter: 60))
    }

    func testAnEmailedCodeOutOfTriesAtTheAuthenticatorStepAsksForANewOne() async {
        let vm = await codeStep { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            return sent?["mfa_code"] == nil
                ? self.problem(401, "E_AUTH_MFA_REQUIRED")
                : self.problem(401, "E_AUTH_EMAIL_CODE_INVALID")
        }
        await vm.submitCode("482915")
        await vm.submitMFA(code: "000000")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .expired)
        XCTAssertEqual(entry.email, "alex@example.com")
        XCTAssertNil(vm.error)
    }

    func testASecondActionWaitsForTheFirst() async {
        let vm = await codeStep { _ in self.problem(401, "E_AUTH_EMAIL_CODE_INVALID") }
        vm.setActivityForTesting(.code)
        let before = URLProtocolStub.recordedRequests().count
        await vm.submitCode("482915")
        await vm.resendCode()
        await vm.didReceiveMagicLinkToken("t")
        vm.useAnotherWay()
        XCTAssertEqual(URLProtocolStub.recordedRequests().count, before)
        guard case .emailCode = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testALinkThatArrivesOffTheCodeStepIsLeftAlone() async {
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        let vm = makeViewModel(methods: [.magicLink])
        await vm.didReceiveMagicLinkToken("t")
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
        XCTAssertEqual(vm.state, .entry)
    }

    func testNothingThatCarriesASecretPrintsIt() {
        let pending = PrimaryPending(
            factorKind: .password, email: "alex@example.com", password: "hunter2hunter2",
            emailCode: "482915", google: GoogleCredential(idToken: "google.id.token"), googleNonce: "raw-nonce")
        let terms = ProjectTerms(version: "v1", termsURL: nil, privacyURL: nil)
        let required = TermsRequired(ticket: "ticket-secret", terms: terms, newAccount: true, expiresIn: 900)
        let prompt = TermsPrompt(ticket: "ticket-secret", terms: terms, newAccount: true)
        let enrolment = AuthScreenViewModel.TOTPEnrolmentArtefacts(
            enrolmentToken: "enrol-token", provisioningURI: "otpauth://totp/x?secret=JBSWY3DP",
            secretBase32: "JBSWY3DP", qrCodePngBase64: "cXItYnl0ZXM=")
        let things: [Any] = [
            pending,
            AuthScreenViewModel.State.mfaPrompt(pending: pending),
            AuthScreenViewModel.State.restorePrompt(pending: pending),
            GoogleCredential(idToken: "google.id.token"),
            required,
            AuthError.termsRequired(required),
            prompt,
            AuthScreenViewModel.State.terms(prompt),
            enrolment,
            AuthScreenViewModel.State.mfaEnrolPending(enrolment: enrolment),
            AuthScreenViewModel.State.mfaEnrolDone(recoveryCodes: ["rcv-code-one", "rcv-code-two"]),
            AgentUserCode("bcdf-ghjk"),
        ]
        let secrets = [
            "hunter2hunter2", "482915", "google.id.token", "raw-nonce", "ticket-secret",
            "enrol-token", "JBSWY3DP", "cXItYnl0ZXM=", "rcv-code-one", "rcv-code-two", "BCDF", "GHJK",
        ]
        for thing in things {
            var dumped = ""
            dump(thing, to: &dumped)
            for text in ["\(thing)", String(describing: thing), String(reflecting: thing), dumped] {
                for secret in secrets {
                    XCTAssertFalse(text.contains(secret), text)
                }
            }
        }
        // What is safe to see is still there.
        XCTAssertTrue("\(AuthError.termsRequired(required))".contains("v1"))
    }

    // MARK: - Typing the code

    private func codePosts() -> [String] {
        URLProtocolStub.recordedRequests()
            .filter { $0.url?.path == "/v1/sessions/email_code" }
            .compactMap { request in
                let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
                return sent?["code"] as? String
            }
    }

    func testASeventhKeyAfterAWrongCodeSendsNothing() async {
        let vm = await codeStep { _ in self.problem(401, "E_AUTH_EMAIL_CODE_INVALID") }
        for typed in ["4", "48", "482", "4829", "48291"] {
            XCTAssertNil(vm.codeChanged(to: typed))
        }
        await vm.codeChanged(to: "482915")?.value
        XCTAssertEqual(codePosts(), ["482915"])
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .wrong)
        XCTAssertEqual(vm.code, "", "the refused digits are cleared")

        // A field that still held the refused digits and took one more
        // key: cleaned, that is the refused code again. Nor do more
        // keys after it send anything.
        for typed in ["4829157", "48291573", "482915"] {
            await vm.codeChanged(to: typed)?.value
        }
        XCTAssertEqual(codePosts(), ["482915"], "the refused code was sent again")
    }

    func testAFreshCodeAfterAWrongOneIsSentOnce() async {
        let vm = await codeStep { _ in self.problem(401, "E_AUTH_EMAIL_CODE_INVALID") }
        await vm.codeChanged(to: "482915")?.value
        for typed in ["1", "13", "135", "1357", "13579"] {
            XCTAssertNil(vm.codeChanged(to: typed))
        }
        guard case .emailCode(let typing) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(typing.phase, .entering, "typing clears the wrong mark")
        await vm.codeChanged(to: "135790")?.value
        // The field reports the same text once more, as fields do.
        await vm.codeChanged(to: "135790")?.value
        XCTAssertEqual(codePosts(), ["482915", "135790"])
    }

    func testAPastedCodeIsCleanedAndSentOnce() async {
        var vm = await codeStep { _ in .init(statusCode: 200, data: self.emailCodeOK()) }
        await vm.codeChanged(to: "482 915")?.value
        XCTAssertEqual(codePosts(), ["482915"])
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }

        vm = await codeStep { _ in .init(statusCode: 200, data: self.emailCodeOK()) }
        await vm.codeChanged(to: "Your code is 482 915")?.value
        XCTAssertEqual(codePosts(), ["482915"])
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testTheButtonSendsTheSameCodeAgainWhenAsked() async {
        // After a lost connection the digits stay, and typing does not
        // send them again; the person presses Continue.
        let posts = Counter()
        let vm = await codeStep { _ in
            posts.next() == 1
                ? .init(statusCode: 503, data: Data())
                : .init(statusCode: 200, data: self.emailCodeOK())
        }
        await vm.codeChanged(to: "482915")?.value
        XCTAssertEqual(vm.code, "482915")
        XCTAssertNotNil(vm.error)
        XCTAssertNil(vm.codeChanged(to: "4829157"))
        await vm.submitCode()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(codePosts(), ["482915", "482915"])
    }

    func testANewCodeEmptiesTheField() async {
        let vm = await codeStep { _ in self.problem(401, "E_AUTH_EMAIL_CODE_INVALID") }
        vm.codeChanged(to: "4829")
        await vm.resendCode()
        XCTAssertEqual(vm.code, "")
    }

    func testCodeDigits() {
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "482 915"), "482915")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "4829157"), "482915")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "abc"), "")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "４８２"), "482", "a digit of any script is its number")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "٤٨٢٩١٥"), "482915")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "۴۸۲۹۱۵"), "482915")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "½ ⑦ 12"), "12", "fractions and circled numbers are not digits")
        XCTAssertEqual(AuthScreenViewModel.codeDigits(in: "۴\u{200C}۸"), "48", "a joiner after a digit does not hide it")
    }

    func testTermsThatArriveMidSignInDoNotChangeWhatWasAgreed() async {
        // Ticked for the first terms; the sign-in stops for the
        // authenticator code; auth then names newer terms. The retry
        // still says what the person ticked, and the server asks again.
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sign_in_options" {
                return .init(statusCode: 200, data: Data(
                    #"{"methods":["apple"],"google_client_ids":[],"terms_version":"2027-01-15"}"#.utf8))
            }
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            return sent?["mfa_code"] == nil
                ? self.problem(401, "E_AUTH_MFA_REQUIRED")
                : self.termsRequired(version: "2027-01-15", newAccount: true)
        }
        let vm = makeViewModel(methods: [.apple], mode: .signUp, terms: terms())
        vm.agreesToTerms = true
        await vm.signInWithApple()
        await vm.loadOptions()
        XCTAssertEqual(vm.terms?.version, "2027-01-15")
        await vm.submitMFA(code: "123456")
        let sent = URLProtocolStub.recordedRequests()
            .filter { $0.url?.path == "/v1/sessions/apple" }
            .map { $0.value(forHTTPHeaderField: "Gk-Terms-Agreed") }
        XCTAssertEqual(sent, ["2026-12-23", "2026-12-23"])
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(prompt.terms.version, "2027-01-15")
        XCTAssertFalse(prompt.ticked)
    }

    func testDoneAfterTheRecoveryCodesFinishesTheWindow() async throws {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.appleOK()) }
        let client = makeClient()
        try await client.signInWithApple()
        var completed: Session?
        let vm = makeViewModel(methods: [.apple], client: client, onComplete: { completed = $0 })
        vm.finishEnrolment()
        XCTAssertNil(completed, "not before the codes are shown")
        vm.setStateForTesting(.mfaEnrolDone(recoveryCodes: ["A"]))
        vm.finishEnrolment()
        XCTAssertEqual(completed?.principalID, principalID)
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testDoneWithNoSessionLeftGoesBackToTheStart() {
        // Signed out meanwhile and the app gave no onCancel: Done
        // still does something.
        let vm = makeViewModel(methods: [.apple])
        vm.setStateForTesting(.mfaEnrolDone(recoveryCodes: ["A"]))
        vm.finishEnrolment()
        XCTAssertEqual(vm.state, .entry)
    }

    func testFewerThanSixDigitsAreNotSent() async {
        let vm = await codeStep { _ in .init(statusCode: 500, data: Data()) }
        await vm.submitCode("4829")
        XCTAssertNil(body(of: "/v1/sessions/email_code"))
    }

    func testACodePastItsFifteenMinutesIsExpiredWithoutAsking() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock) { _ in .init(statusCode: 500, data: Data()) }
        clock.advance(by: AuthScreenViewModel.codeLifetime - 1)
        XCTAssertFalse(vm.expireCodeIfDue())
        clock.advance(by: 2)
        await vm.submitCode("482915")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .expired)
        XCTAssertNil(body(of: "/v1/sessions/email_code"), "an expired code was sent")
    }

    // MARK: - Where else to look for the email

    func testTheStepSaysWhereToLookAfterTwentySecondsWithNothingTyped() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock, sent: #"{"mail_service":"icloud"}"#) { _ in
            .init(statusCode: 500, data: Data())
        }
        clock.advance(by: AuthScreenViewModel.mailHintDelay - 1)
        vm.showMailHintIfDue()
        guard case .emailCode(let early) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(early.showsMailHint)
        clock.advance(by: 1)
        vm.showMailHintIfDue()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(entry.showsMailHint)
        XCTAssertEqual(entry.mailService, "icloud")
        // A new email starts the wait again.
        await vm.resendCode()
        guard case .emailCode(let again) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(again.showsMailHint)
    }

    func testAnErrorTakesTheHintAwayForGood() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock, sent: #"{"mail_service":"icloud"}"#) { _ in
            .init(statusCode: 500, data: Data())
        }
        clock.advance(by: AuthScreenViewModel.mailHintDelay)
        vm.showMailHintIfDue()
        await vm.submitCode("482915")
        XCTAssertNotNil(vm.error)
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(entry.showsMailHint)
        XCTAssertEqual(entry.mailService, "icloud")
    }

    func testNoHintForSomeoneTypingTheCodeOrAnOlderServersEmptyAnswer() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock) { _ in .init(statusCode: 500, data: Data()) }
        vm.codeChanged(to: "48")
        clock.advance(by: AuthScreenViewModel.mailHintDelay)
        vm.showMailHintIfDue()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(entry.showsMailHint)
        XCTAssertNil(entry.mailService)
    }

    func testACodeRefusedAsItsTimeRunsOutReadsAsExpired() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock) { _ in
            // The server's answer arrives after the fifteen minutes.
            clock.advance(by: 2)
            return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_EMAIL_CODE_INVALID"),
                         headers: ["Content-Type": "application/problem+json"])
        }
        clock.advance(by: AuthScreenViewModel.codeLifetime - 1)
        await vm.submitCode("482915")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .expired)
    }

    func testSendingANewCodeStartsTheStepAgain() async {
        let clock = TestClock()
        let vm = await codeStep(clock: clock) { _ in .init(statusCode: 500, data: Data()) }
        guard case .emailCode(let first) = vm.state else { return XCTFail("state is \(vm.state)") }
        clock.advance(by: AuthScreenViewModel.codeLifetime + 60)
        XCTAssertTrue(vm.expireCodeIfDue())

        await vm.resendCode()
        guard case .emailCode(let second) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(second.phase, .entering)
        XCTAssertTrue(second.resent)
        XCTAssertEqual(second.email, first.email)
        XCTAssertGreaterThanOrEqual(second.sentAt, first.sentAt)
        XCTAssertFalse(vm.expireCodeIfDue(), "the new code has its own fifteen minutes")
        let requests = URLProtocolStub.recordedRequests().filter { $0.url?.path == "/v1/sessions/magic_link/request" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(body(of: "/v1/sessions/magic_link/request", last: true)?["kind"] as? String, "signin")
        XCTAssertEqual(body(of: "/v1/sessions/magic_link/request", last: true)?["code_only"] as? Bool, true)
    }

    // An app that opens emailed links itself keeps them, in the first
    // email and in the next.
    func testAnAppThatOpensEmailLinksKeepsThem() async {
        URLProtocolStub.reset { _ in .init(statusCode: 202, data: Data()) }
        var config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        config.opensEmailLinks = true
        let vm = makeViewModel(methods: [.magicLink], client: makeClient(config: config))
        vm.email = "alex@example.com"
        await vm.continueWithEmail()
        await vm.resendCode()
        let requests = URLProtocolStub.recordedRequests().filter { $0.url?.path == "/v1/sessions/magic_link/request" }
        XCTAssertEqual(requests.count, 2)
        for last in [false, true] {
            XCTAssertNil(body(of: "/v1/sessions/magic_link/request", last: last)?["code_only"])
        }
    }

    func testAskingForCodesTooOftenSaysHowLongToWait() async {
        let requests = Counter()
        URLProtocolStub.reset { _ in
            if requests.next() == 1 { return .init(statusCode: 202, data: Data()) }
            return .init(statusCode: 429, data: problemJSON(code: "E_RATE_LIMITED"),
                         headers: ["Content-Type": "application/problem+json", "Retry-After": "120"])
        }
        let vm = makeViewModel(methods: [.magicLink])
        vm.email = "alex@example.com"
        await vm.continueWithEmail()
        guard case .emailCode(let first) = vm.state else { return XCTFail("state is \(vm.state)") }

        await vm.resendCode()
        XCTAssertEqual(vm.state, .emailCode(first), "the step is as it was")
        XCTAssertEqual(vm.error, .rateLimited(retryAfter: 120))
        XCTAssertEqual(vm.error?.errorDescription, AuthError.waitMessage(120))
        XCTAssertTrue(AuthError.waitMessage(120).contains("2"))
    }

    func testUseAnotherWayReturnsToTheFirstView() async {
        let vm = await codeStep { _ in .init(statusCode: 500, data: Data()) }
        vm.useAnotherWay()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.email, "alex@example.com")
    }

    func testTheLinkOfTheSameEmailFinishesTheCodeStep() async {
        let vm = await codeStep { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/magic_link/redeem")
            return .init(statusCode: 200, data: encodeJSON(PostMagicLinkRedeemResponse(
                accessToken: "a", expiresIn: 900, kind: "signin",
                principalId: self.principalID, refreshToken: "r")))
        }
        await vm.didReceiveMagicLinkToken("link-token")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(body(of: "/v1/sessions/magic_link/redeem")?["token"] as? String, "link-token")
    }

    func testAPasswordResetLinkOpensNoSession() async {
        let vm = await codeStep { _ in
            .init(statusCode: 200, data: Data(#"{"kind":"password_reset","password_reset_token":"x"}"#.utf8))
        }
        await vm.didReceiveMagicLinkToken("reset-token")
        XCTAssertEqual(vm.state, .entry)
    }

    // MARK: - The authenticator code

    func testAppleAsksForTheAuthenticatorCodeThenSignsIn() async {
        let driver = CountingAppleDriver()
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            switch sent?["mfa_code"] as? String {
            case "123456": return .init(statusCode: 200, data: self.appleOK())
            case nil: return self.problem(401, "E_AUTH_MFA_REQUIRED")
            default: return self.problem(401, "E_AUTH_MFA_INVALID")
            }
        }
        let vm = makeViewModel(methods: [.apple], client: makeClient(driver: driver))
        await vm.signInWithApple()
        guard case .mfaPrompt(let pending) = vm.state, pending.factorKind == .apple else {
            return XCTFail("state is \(vm.state)")
        }
        // A wrong code keeps the prompt, with the error on it.
        await vm.submitMFA(code: "000000")
        XCTAssertEqual(vm.state, .mfaPrompt(pending: pending))
        XCTAssertEqual(vm.error, .mfaInvalid)

        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(driver.calls, 1, "Apple's sheet showed once")
    }

    func testAppleSurvivesARateLimitAtTheAuthenticatorCode() async {
        let driver = CountingAppleDriver()
        let posts = Counter()
        URLProtocolStub.reset { _ in
            switch posts.next() {
            case 1: return self.problem(401, "E_AUTH_MFA_REQUIRED")
            case 2: return .init(statusCode: 429, data: problemJSON(code: "E_RATE_LIMITED"),
                                 headers: ["Content-Type": "application/problem+json", "Retry-After": "30"])
            default: return .init(statusCode: 200, data: self.appleOK())
            }
        }
        let vm = makeViewModel(methods: [.apple], client: makeClient(driver: driver))
        await vm.signInWithApple()
        await vm.submitMFA(code: "123456")
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.error, .rateLimited(retryAfter: 30))
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state), \(String(describing: vm.error))") }
        XCTAssertEqual(driver.calls, 1)
    }

    func testAnAppleSignInThatCannotGoAgainStartsOver() async {
        let posts = Counter()
        URLProtocolStub.reset { _ in
            posts.next() == 1
                ? self.problem(401, "E_AUTH_MFA_REQUIRED")
                : self.problem(401, "E_AUTH_APPLE_TOKEN_INVALID")
        }
        let vm = makeViewModel(methods: [.apple])
        await vm.signInWithApple()
        // Apple's token is refused: the client drops the credential.
        await vm.submitMFA(code: "123456")
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.error, .appleTokenInvalid)
        // Nothing is left to send, so the window starts over.
        await vm.submitMFA(code: "123456")
        XCTAssertEqual(vm.state, .entry)
        XCTAssertNotNil(vm.error)
        XCTAssertEqual(posts.next(), 3, "a request went out with nothing to send")
    }

    func testTheEmailedCodeGoesAgainWithTheAuthenticatorCode() async {
        let vm = await codeStep { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["mfa_code"] as? String == "123456", sent?["code"] as? String == "482915" {
                return .init(statusCode: 200, data: self.emailCodeOK())
            }
            return self.problem(401, "E_AUTH_MFA_REQUIRED")
        }
        await vm.submitCode("482915")
        guard case .mfaPrompt(let pending) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(pending.emailCode, "482915")
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testPasswordSignInAndItsAuthenticatorCode() async {
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["mfa_code"] as? String == "123456" {
                return .init(statusCode: 200, data: encodeJSON(PostSessionPasswordResponse(
                    accessToken: "a", expiresIn: 900, factorId: UUID(),
                    principalId: self.principalID, refreshToken: "r")))
            }
            return self.problem(401, "E_AUTH_MFA_REQUIRED")
        }
        let vm = makeViewModel(methods: [.password])
        vm.email = "alex@example.com"
        await vm.submitPassword("")
        XCTAssertEqual(vm.entryProblem, .missingPassword)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)

        await vm.submitPassword("hunter2hunter2")
        guard case .mfaPrompt(let pending) = vm.state, pending.factorKind == .password else {
            return XCTFail("state is \(vm.state)")
        }
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testTheTermsStepFollowsTheAuthenticatorCode() async {
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["mfa_code"] != nil {
                return self.termsRequired(version: "2026-12-23", newAccount: false)
            }
            return self.problem(401, "E_AUTH_MFA_REQUIRED")
        }
        let vm = makeViewModel(methods: [.apple])
        await vm.signInWithApple()
        await vm.submitMFA(code: "123456")
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(prompt.newAccount)
    }

    // MARK: - Restoring a deleted account

    func testADeletedAccountIsOfferedBackWithoutASecondAppleSheet() async {
        let driver = CountingAppleDriver()
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if sent?["restore"] as? Bool == true {
                return .init(statusCode: 200, data: self.appleOK())
            }
            return self.problem(403, "E_AUTH_PRINCIPAL_DELETION_PENDING")
        }
        let vm = makeViewModel(methods: [.apple], client: makeClient(driver: driver))
        await vm.signInWithApple()
        guard case .restorePrompt(let pending) = vm.state, pending.factorKind == .apple else {
            return XCTFail("state is \(vm.state)")
        }
        XCTAssertNil(vm.error)
        await vm.restoreAccount()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(driver.calls, 1)
    }

    func testAWayThatCannotRestoreShowsTheError() async {
        let vm = await codeStep { _ in self.problem(403, "E_AUTH_PRINCIPAL_DELETION_PENDING") }
        await vm.submitCode("482915")
        guard case .emailCode = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.error, .principalDeletionPending)
    }

    // MARK: - Google

    func testGoogleUsesTheAppsProviderWithANonceOfThisAttempt() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.emailCodeOK()) }
        var asked: GoogleSignInRequest?
        let vm = AuthScreenViewModel(
            auth: makeClient(),
            methods: [.google],
            google: { request in
                asked = request
                return GoogleCredential(idToken: "google.id.token")
            },
            onComplete: { _ in })
        XCTAssertEqual(vm.rows, [.google])
        await vm.signInWithGoogle()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        let request = try? XCTUnwrap(asked)
        let hash = SHA256.hash(data: Data((request?.nonce ?? "").utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(request?.hashedNonce, hash)
        let sent = body(of: "/v1/sessions/google")
        XCTAssertEqual(sent?["id_token"] as? String, "google.id.token")
        XCTAssertEqual(sent?["nonce"] as? String, request?.nonce)
    }

    func testGoogleGoesAgainWithTheSameNonceAfterTheAuthenticatorCode() async {
        URLProtocolStub.reset { request in
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            return sent?["mfa_code"] == nil
                ? self.problem(401, "E_AUTH_MFA_REQUIRED")
                : .init(statusCode: 200, data: self.emailCodeOK())
        }
        let vm = makeViewModel(methods: [.google], google: true)
        await vm.signInWithGoogle()
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        let first = body(of: "/v1/sessions/google")?["nonce"] as? String
        let second = body(of: "/v1/sessions/google", last: true)?["nonce"] as? String
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
    }

    func testClosingGooglesSheetShowsNoErrorAndAFailureDoes() async {
        struct Broken: Error {}
        let attempts = Counter()
        let vm = AuthScreenViewModel(
            auth: makeClient(),
            methods: [.google],
            google: { _ in
                if attempts.next() > 1 { throw Broken() }
                throw CancellationError()
            },
            onComplete: { _ in })
        await vm.signInWithGoogle()
        XCTAssertNil(vm.error)
        XCTAssertNil(vm.activity)
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)

        await vm.signInWithGoogle()
        guard case .googleSignInFailed = vm.error else { return XCTFail("error is \(String(describing: vm.error))") }
        XCTAssertEqual(vm.state, .entry)
    }

    // MARK: - Passkeys

    func testPasskeySignsUpOnTheSignUpViewNamedByTheEmail() async throws {
        let beginData = try JSONSerialization.data(withJSONObject: [
            "options": ["publicKey": [
                "challenge": "Y2hhbGxlbmdlLWJ5dGVz",
                "user": ["id": "dXNlci1pZA", "name": "Example", "displayName": "Example"],
            ]],
        ])
        let finish = PasskeySignUpResponse(
            accessToken: "a", expiresIn: 900, factorId: UUID(), principalId: principalID, refreshToken: "r")
        URLProtocolStub.reset { request in
            request.url?.path == "/v1/sessions/webauthn/signup/begin"
                ? .init(statusCode: 200, data: beginData)
                : .init(statusCode: 200, data: encodeJSON(finish))
        }
        let driver = FakePasskeyDriver()
        let config = AuthConfig(
            baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(), passkeyDriver: driver,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        let vm = makeViewModel(methods: [.passkey], mode: .signUp, client: client)
        vm.email = "pat@example.com"
        await vm.signInWithPasskey()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state), \(String(describing: vm.error))") }
        XCTAssertEqual(driver.registerObservedUserName, "pat@example.com")
        XCTAssertEqual(driver.registerCalls, 1)
    }

    func testPasskeyAccountWithAnAuthenticatorSignsInWithTheCode() async throws {
        let begins = Counter()
        let ok = PostSessionWebAuthnResponse(
            accessToken: "a", expiresIn: 900, factorId: UUID(), principalId: principalID, refreshToken: "r")
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/factors/webauthn/assertion/begin" {
                let challenge = Data("challenge-\(begins.next())".utf8).base64URLEncodedString()
                return .init(statusCode: 200, data: Data(
                    #"{"options":{"publicKey":{"challenge":"\#(challenge)"}}}"#.utf8))
            }
            switch passkeyBody(request)["mfa_code"] as? String {
            case nil: return self.problem(401, "E_AUTH_MFA_REQUIRED")
            case "123456": return .init(statusCode: 200, data: encodeJSON(ok))
            default: return self.problem(401, "E_AUTH_MFA_INVALID")
            }
        }
        let driver = FakePasskeyDriver()
        let config = AuthConfig(baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(), passkeyDriver: driver,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        let vm = makeViewModel(methods: [.passkey], client: client)
        await vm.signInWithPasskey()
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertNil(vm.error)
        XCTAssertEqual(driver.assertObservedChallenge, Data("challenge-1".utf8))

        // A wrong code keeps the step up, and so does closing the sheet.
        await vm.submitMFA(code: "000000")
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.error, .mfaInvalid)
        driver.assertError = AuthError.passkeyCancelled
        await vm.submitMFA(code: "123456")
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertNil(vm.error)

        driver.assertError = nil
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state), \(String(describing: vm.error))") }
        // Each try answered a challenge of its own, and kept the assertion.
        XCTAssertEqual(driver.assertObservedChallenge, Data("challenge-4".utf8))
        let sent = URLProtocolStub.recordedRequests()
            .filter { $0.url?.path == "/v1/sessions/webauthn" }.map(passkeyBody)
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(sent.map { $0["id"] as? String }, Array(repeating: "fake-cred-id", count: 3))
    }

    func testClosingThePasskeySheetShowsNoError() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(#"{"options":{"publicKey":{"challenge":"Y2hhbGxlbmdlLWJ5dGVz"}}}"#.utf8))
        }
        let driver = FakePasskeyDriver()
        driver.assertError = AuthError.passkeyCancelled
        let config = AuthConfig(baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(), passkeyDriver: driver,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        let vm = makeViewModel(methods: [.passkey], client: client)
        await vm.signInWithPasskey()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertNil(vm.error)
        XCTAssertFalse(vm.noPasskeyHere)
    }

    // On a phone the window asks for the phone's own passkeys, says so
    // when there is none, and shows the QR code only when asked to.
    func testAPhoneWithNoPasskeyIsToldSoAndNotShownACode() async {
        let before = AuthScreenViewModel.asksThisDeviceOnly
        AuthScreenViewModel.asksThisDeviceOnly = true
        defer { AuthScreenViewModel.asksThisDeviceOnly = before }
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(#"{"options":{"publicKey":{"challenge":"Y2hhbGxlbmdlLWJ5dGVz"}}}"#.utf8))
        }
        let driver = FakePasskeyDriver()
        driver.assertError = AuthError.passkeyCancelled
        let config = AuthConfig(baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(), passkeyDriver: driver,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        let vm = makeViewModel(methods: [.passkey], client: client)
        await vm.signInWithPasskey()
        XCTAssertEqual(driver.askedHere, [true])
        XCTAssertTrue(vm.noPasskeyHere)
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.state, .entry)

        await vm.signInWithPasskey(fromAnotherDevice: true)
        XCTAssertEqual(driver.askedHere, [true, false])
        XCTAssertFalse(vm.noPasskeyHere)
        XCTAssertNil(vm.error)

        // The words belong to Sign in: they do not follow to Sign up,
        // and a passkey from another device never makes an account.
        await vm.signInWithPasskey()
        XCTAssertTrue(vm.noPasskeyHere)
        vm.show(.signUp)
        XCTAssertFalse(vm.noPasskeyHere)
        await vm.signInWithPasskey(fromAnotherDevice: true)
        XCTAssertEqual(driver.askedHere, [true, false, true, false])
    }

    // The authenticator's step asks for the passkey the way it was
    // asked for first: here, or from another device.
    func testTheSecondAskingForAPasskeyIsLikeTheFirst() async {
        let before = AuthScreenViewModel.asksThisDeviceOnly
        AuthScreenViewModel.asksThisDeviceOnly = true
        defer { AuthScreenViewModel.asksThisDeviceOnly = before }
        for fromAnother in [false, true] {
            URLProtocolStub.reset { request in
                if request.url?.path == "/v1/sessions/webauthn" { return self.problem(401, "E_AUTH_MFA_REQUIRED") }
                return .init(statusCode: 200, data: Data(#"{"options":{"publicKey":{"challenge":"Y2hhbGxlbmdlLWJ5dGVz"}}}"#.utf8))
            }
            let driver = FakePasskeyDriver()
            let config = AuthConfig(baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
            let client = AuthClient(
                config: config, urlSession: URLProtocolStub.makeSession(),
                appleDriver: FakeAppleDriver(), passkeyDriver: driver,
                keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
            let vm = makeViewModel(methods: [.passkey], client: client)
            await vm.signInWithPasskey(fromAnotherDevice: fromAnother)
            guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
            await vm.submitMFA(code: "123456")
            XCTAssertEqual(driver.askedHere, [!fromAnother, !fromAnother])
        }
    }

    // MARK: - Setting up an authenticator

    func testAuthenticatorSetupShowsTheCodesOnce() async throws {
        let enrol = EnrolTOTPResponse(
            enrolmentToken: "tok", provisioningUri: "otpauth://totp/x",
            qrCodePngBase64: "", secretBase32: "JBSWY3DPEHPK3PXP")
        let finishCalls = Counter()
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/apple":
                return .init(statusCode: 200, data: self.appleOK())
            case "/v1/factors/totp/enrol":
                return .init(statusCode: 200, data: encodeJSON(enrol))
            default:
                if finishCalls.next() == 1 { return self.problem(401, "E_AUTH_MFA_INVALID") }
                return .init(statusCode: 200, data: encodeJSON(
                    FinishEnrolTOTPResponse(factorId: UUID(), recoveryCodes: ["A", "B"])))
            }
        }
        let client = makeClient()
        try await client.signInWithApple()
        let vm = makeViewModel(methods: [], client: client)
        await vm.beginTOTPEnrolment()
        guard case .mfaEnrolPending(let artefacts) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(artefacts.secretBase32, "JBSWY3DPEHPK3PXP")

        // A wrong first code leaves the QR code up.
        await vm.finishTOTPEnrolment(code: "000000")
        XCTAssertEqual(vm.state, .mfaEnrolPending(enrolment: artefacts))
        XCTAssertEqual(vm.error, .mfaInvalid)

        await vm.finishTOTPEnrolment(code: "123456")
        XCTAssertEqual(vm.state, .mfaEnrolDone(recoveryCodes: ["A", "B"]))
    }

    func testCancelCallsTheApp() {
        var cancelled = false
        let vm = AuthScreenViewModel(
            auth: makeClient(), methods: [.apple], onComplete: { _ in }, onCancel: { cancelled = true })
        vm.cancel()
        XCTAssertTrue(cancelled)
    }

    // MARK: - Helpers

    private func terms() -> ProjectTerms {
        ProjectTerms(
            version: "2026-12-23", termsURL: "https://example.com/terms",
            privacyURL: "https://example.com/privacy")
    }

    private func makeClient(driver: AppleSignInDriver = FakeAppleDriver(), config: AuthConfig? = nil) -> AuthClient {
        let cfg = config ?? AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        return AuthClient(
            config: cfg, urlSession: URLProtocolStub.makeSession(), appleDriver: driver,
            keychain: KeychainStorage(service: cfg.keychainService, accessGroup: nil), clock: { Date() })
    }

    private func makeViewModel(
        methods: Set<FactorKind>,
        mode: AuthScreenMode = .signIn,
        google: Bool = false,
        terms: ProjectTerms? = nil,
        client: AuthClient? = nil,
        clock: TestClock? = nil,
        onComplete: @escaping (Session) -> Void = { _ in }
    ) -> AuthScreenViewModel {
        var provider: GoogleSignInProvider?
        if google {
            provider = { request in GoogleCredential(idToken: "t") }
        }
        let vm = AuthScreenViewModel(
            auth: client ?? makeClient(),
            mode: mode,
            methods: methods,
            google: provider,
            // A code's age is measured on a clock the test moves.
            uptime: { (clock?.now() ?? Date()).timeIntervalSinceReferenceDate },
            onComplete: onComplete,
            onCancel: nil
        )
        vm.setOptionsForTesting(methods: methods, terms: terms)
        return vm
    }

    // codeStep is a view model on the code step for alex@example.com;
    // `then` answers every request after the one for the email.
    private func codeStep(
        clock: TestClock? = nil,
        sent: String = "",
        then: @escaping @Sendable (URLRequest) -> URLProtocolStub.StubbedResponse
    ) async -> AuthScreenViewModel {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/magic_link/request" {
                return .init(statusCode: 202, data: Data(sent.utf8))
            }
            return then(request)
        }
        let vm = makeViewModel(methods: [.magicLink], clock: clock)
        vm.email = "alex@example.com"
        await vm.continueWithEmail()
        guard case .emailCode = vm.state else {
            XCTFail("not on the code step: \(vm.state)")
            return vm
        }
        return vm
    }

    private nonisolated func appleOK() -> Data {
        Data(#"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)"}"#.utf8)
    }

    private nonisolated func emailCodeOK() -> Data {
        appleOK()
    }

    private nonisolated func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: status, data: problemJSON(code: code),
              headers: ["Content-Type": "application/problem+json"])
    }

    private nonisolated func termsRequired(version: String, newAccount: Bool) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: 401, data: Data("""
            {"code":"E_AUTH_TERMS_REQUIRED","title":"t","detail":"d",
             "data":{"terms_ticket":"ticket-1","terms_version":"\(version)","terms_url":"https://example.com/terms",
                     "privacy_url":"https://example.com/privacy","new_account":\(newAccount),"expires_in":900}}
            """.utf8), headers: ["Content-Type": "application/problem+json", "X-Auth-Terms-Required": "1"])
    }

    private func request(to path: String, last: Bool = false) -> URLRequest? {
        let all = URLProtocolStub.recordedRequests().filter { $0.url?.path == path }
        return last ? all.last : all.first
    }

    private func termsHeader(of path: String) -> String? {
        request(to: path)?.value(forHTTPHeaderField: "Gk-Terms-Agreed")
    }

    private func body(of path: String, last: Bool = false) -> [String: Any]? {
        guard let data = request(to: path, last: last)?.httpBody else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// Counter counts calls from a stub, which runs off the main actor.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

// CountingAppleDriver counts how often Apple's sheet would have shown.
final class CountingAppleDriver: AppleSignInDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
        lock.withLock { count += 1 }
        return AppleIdentityResult(
            identityToken: "fake.identity.token", hashedNonce: hashedNonce,
            user: "001234.abcdef", email: nil, authorizationCode: "code")
    }
}

// passkeyBody is what a passkey sign-in sent.
private func passkeyBody(_ request: URLRequest) -> [String: Any] {
    let object = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    return (object as? [String: Any]) ?? [:]
}
