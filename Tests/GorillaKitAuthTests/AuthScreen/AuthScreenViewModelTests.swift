import XCTest
@testable import GorillaKitAuth

@MainActor
final class AuthScreenViewModelTests: XCTestCase {
    private var keychainService: String!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        let storage = KeychainStorage(service: keychainService, accessGroup: nil)
        try? storage.deleteAll()
        URLProtocolStub.clear()
    }

    // MARK: - Apple factor

    func testSelectAppleFactorSignsInAndCallsOnComplete() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let resp = PostSessionAppleResponse(
            accessToken: "a", expiresIn: 900,
            principalId: principalID, refreshToken: "r"
        )
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: encodeJSON(resp)) }

        var completed: Session?
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client,
            mode: .signIn,
            enabledFactors: [.apple],
            onComplete: { completed = $0 },
            onCancel: nil
        )

        await vm.selectAppleFactor()
        if case .signedIn(let session) = vm.state {
            XCTAssertEqual(session.principalID, principalID)
        } else {
            XCTFail("state is not .signedIn: \(vm.state)")
        }
        XCTAssertEqual(completed?.principalID, principalID)
    }

    func testAppleSignInAsksForTheCodeThenSucceeds() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let okResp = PostSessionAppleResponse(
            accessToken: "a", expiresIn: 900,
            principalId: principalID, refreshToken: "r"
        )
        URLProtocolStub.reset { request in
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            if let code = body?["mfa_code"] as? String, !code.isEmpty {
                return .init(statusCode: 200, data: encodeJSON(okResp))
            }
            return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                         headers: ["Content-Type": "application/problem+json"])
        }
        var completed: Session?
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client, mode: .signIn,
            enabledFactors: [.apple],
            onComplete: { completed = $0 }, onCancel: nil
        )

        await vm.selectAppleFactor()
        guard case .mfaPrompt(let pending) = vm.state, pending.factorKind == .apple else {
            return XCTFail("expected an Apple .mfaPrompt, got \(vm.state)")
        }
        await vm.submitMFA(code: "123456")
        if case .signedIn(let s) = vm.state {
            XCTAssertEqual(s.principalID, principalID)
        } else {
            XCTFail("expected .signedIn, got \(vm.state)")
        }
        XCTAssertEqual(completed?.principalID, principalID)
    }

    func testMagicLinkAsksForTheCodeThenSucceeds() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let okResp = PostMagicLinkRedeemResponse(
            accessToken: "a", expiresIn: 900, kind: "signin",
            principalId: principalID, refreshToken: "r"
        )
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/magic_link/request" {
                return .init(statusCode: 202, data: Data())
            }
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            if let code = body?["mfa_code"] as? String, !code.isEmpty,
               body?["token"] as? String == "link-token" {
                return .init(statusCode: 200, data: encodeJSON(okResp))
            }
            return .init(statusCode: 401, data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                         headers: ["Content-Type": "application/problem+json"])
        }
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client, mode: .signIn,
            enabledFactors: [.magicLink],
            onComplete: { _ in }, onCancel: nil
        )

        await vm.submitMagicLink(email: "x@y.com")
        await vm.didReceiveMagicLinkToken("link-token")
        guard case .mfaPrompt(let pending) = vm.state, pending.factorKind == .magicLink else {
            return XCTFail("expected a magic-link .mfaPrompt, got \(vm.state)")
        }
        XCTAssertEqual(pending.magicLinkToken, "link-token")
        await vm.submitMFA(code: "123456")
        if case .signedIn(let s) = vm.state {
            XCTAssertEqual(s.principalID, principalID)
        } else {
            XCTFail("expected .signedIn, got \(vm.state)")
        }
    }

    // MARK: - Password + MFA

    func testPasswordSignInWrongPasswordTransitionsToError() async throws {
        let baseURL = URL(string: "https://auth.test")!
        URLProtocolStub.reset { _ in
            .init(
                statusCode: 401,
                data: problemJSON(code: "E_UNAUTHORIZED"),
                headers: ["Content-Type": "application/problem+json"]
            )
        }
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client,
            mode: .signIn,
            enabledFactors: [.password],
            onComplete: { _ in XCTFail("should not have signed in") },
            onCancel: nil
        )

        await vm.submitPassword(email: "x@y.com", password: "nope")
        if case .error(let err) = vm.state {
            XCTAssertEqual(err, .unauthorized)
        } else {
            XCTFail("expected .error state, got \(vm.state)")
        }
    }

    func testPasswordSignInMFAGateThenSucceeds() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let okResp = PostSessionPasswordResponse(
            accessToken: "a", expiresIn: 900, factorId: UUID(),
            principalId: principalID, refreshToken: "r"
        )

        URLProtocolStub.reset { request in
            // Inspect the body to decide: first call (no mfa_code) →
            // E_AUTH_MFA_REQUIRED; second call (with mfa_code) → 200.
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            if let mfaCode = body?["mfa_code"] as? String, !mfaCode.isEmpty {
                return .init(statusCode: 200, data: encodeJSON(okResp))
            }
            return .init(
                statusCode: 401,
                data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                headers: ["Content-Type": "application/problem+json"]
            )
        }
        var completed: Session?
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client,
            mode: .signIn,
            enabledFactors: [.password],
            onComplete: { completed = $0 },
            onCancel: nil
        )

        await vm.submitPassword(email: "x@y.com", password: "good")
        if case .mfaPrompt(let pending) = vm.state {
            XCTAssertEqual(pending.email, "x@y.com")
            XCTAssertEqual(pending.password, "good")
        } else {
            XCTFail("expected .mfaPrompt, got \(vm.state)")
        }

        await vm.submitMFA(code: "123456")
        if case .signedIn(let s) = vm.state {
            XCTAssertEqual(s.principalID, principalID)
        } else {
            XCTFail("expected .signedIn, got \(vm.state)")
        }
        XCTAssertEqual(completed?.principalID, principalID)
    }

    func testMFAInvalidStaysOnPromptWithError() async throws {
        let baseURL = URL(string: "https://auth.test")!
        URLProtocolStub.reset { request in
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            if let mfaCode = body?["mfa_code"] as? String, !mfaCode.isEmpty {
                return .init(
                    statusCode: 401,
                    data: problemJSON(code: "E_AUTH_MFA_INVALID"),
                    headers: ["Content-Type": "application/problem+json"]
                )
            }
            return .init(
                statusCode: 401,
                data: problemJSON(code: "E_AUTH_MFA_REQUIRED"),
                headers: ["Content-Type": "application/problem+json"]
            )
        }
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client, mode: .signIn,
            enabledFactors: [.password],
            onComplete: { _ in }, onCancel: nil
        )

        await vm.submitPassword(email: "x@y.com", password: "good")
        await vm.submitMFA(code: "999999")
        if case .mfaPrompt = vm.state {
            // expected
        } else {
            XCTFail("expected stayed on .mfaPrompt, got \(vm.state)")
        }
        XCTAssertEqual(vm.error, .mfaInvalid)
    }

    // MARK: - Magic link

    func testMagicLinkSubmitTransitionsToSentState() async throws {
        let baseURL = URL(string: "https://auth.test")!
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/magic_link/request")
            return .init(statusCode: 202, data: Data())
        }
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client, mode: .signIn,
            enabledFactors: [.magicLink],
            onComplete: { _ in }, onCancel: nil
        )

        await vm.submitMagicLink(email: "user@example.com")
        if case .magicLinkSent(let email) = vm.state {
            XCTAssertEqual(email, "user@example.com")
        } else {
            XCTFail("expected .magicLinkSent, got \(vm.state)")
        }
    }

    func testMagicLinkRedeemSignsIn() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/magic_link/request":
                return .init(statusCode: 202, data: Data())
            case "/v1/sessions/magic_link/redeem":
                let resp = PostMagicLinkRedeemResponse(
                    accessToken: "a", expiresIn: 900, kind: "signin",
                    passwordResetToken: nil, principalId: principalID,
                    redirectTo: nil, refreshToken: "r"
                )
                return .init(statusCode: 200, data: encodeJSON(resp))
            default:
                return .init(statusCode: 500, data: Data())
            }
        }
        var completed: Session?
        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        let vm = AuthScreenViewModel(
            client: client, mode: .signIn,
            enabledFactors: [.magicLink],
            onComplete: { completed = $0 },
            onCancel: nil
        )

        await vm.submitMagicLink(email: "user@example.com")
        await vm.didReceiveMagicLinkToken("opaque-token-bytes")
        if case .signedIn = vm.state {
            // ok
        } else {
            XCTFail("expected .signedIn, got \(vm.state)")
        }
        XCTAssertEqual(completed?.principalID, principalID)
    }

    // MARK: - Universal link extraction

    func testUniversalLinkExtractionMatchesCallbackPath() {
        let base = URL(string: "https://auth.test")!
        let url = URL(string: "https://auth.test/v1/sessions/magic_link/callback?token=abc")!
        XCTAssertEqual(AuthClient.extractMagicLinkToken(from: url, baseURL: base), "abc")
    }

    func testUniversalLinkExtractionRejectsOtherPaths() {
        let base = URL(string: "https://auth.test")!
        let url = URL(string: "https://auth.test/something/else?token=abc")!
        XCTAssertNil(AuthClient.extractMagicLinkToken(from: url, baseURL: base))
    }

    func testUniversalLinkExtractionRejectsOtherHosts() {
        let base = URL(string: "https://auth.test")!
        let url = URL(string: "https://attacker.example/v1/sessions/magic_link/callback?token=abc")!
        XCTAssertNil(AuthClient.extractMagicLinkToken(from: url, baseURL: base))
    }

    // MARK: - TOTP enrolment

    func testTOTPEnrolmentBeginThenFinishShowsRecoveryCodes() async throws {
        let baseURL = URL(string: "https://auth.test")!
        // Pre-seed a session so beginTOTPEnrolment can authenticate.
        let appleResp = PostSessionAppleResponse(
            accessToken: "a", expiresIn: 3600, principalId: UUID(), refreshToken: "r"
        )
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/sessions/apple":
                return .init(statusCode: 200, data: encodeJSON(appleResp))
            case "/v1/factors/totp/enrol":
                let r = EnrolTOTPResponse(
                    enrolmentToken: "tok",
                    provisioningUri: "otpauth://totp/x",
                    qrCodePngBase64: "AA==",
                    secretBase32: "JBSWY3DPEHPK3PXP"
                )
                return .init(statusCode: 200, data: encodeJSON(r))
            case "/v1/factors/totp/enrol/finish":
                let r = FinishEnrolTOTPResponse(
                    factorId: UUID(),
                    recoveryCodes: ["A", "B", "C"]
                )
                return .init(statusCode: 200, data: encodeJSON(r))
            default:
                return .init(statusCode: 500, data: Data())
            }
        }

        let client = makeClient(baseURL: baseURL, driver: FakeAppleDriver())
        try await client.signInWithApple()

        let vm = AuthScreenViewModel(
            client: client, mode: .mfaEnrol,
            enabledFactors: [.password],
            onComplete: { _ in }, onCancel: nil
        )

        await vm.beginTOTPEnrolment()
        guard case .mfaEnrolPending(let artefacts) = vm.state else {
            XCTFail("expected .mfaEnrolPending, got \(vm.state)")
            return
        }
        XCTAssertEqual(artefacts.enrolmentToken, "tok")
        XCTAssertEqual(artefacts.secretBase32, "JBSWY3DPEHPK3PXP")

        await vm.finishTOTPEnrolment(code: "123456")
        guard case .mfaEnrolDone(let codes) = vm.state else {
            XCTFail("expected .mfaEnrolDone, got \(vm.state)")
            return
        }
        XCTAssertEqual(codes, ["A", "B", "C"])
    }

    // MARK: - Helpers

    private func makeClient(baseURL: URL, driver: AppleSignInDriver) -> AuthClient {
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
