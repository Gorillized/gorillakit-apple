import XCTest
@testable import GorillaKitAuth

// Sign-in on every platform: Google with an ID token from Google's SDK,
// a passkey as the way to sign up, and the six-digit email code.
final class SignInEverywhereTests: XCTestCase {
    private var keychainService: String!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    func testSignInWithGooglePostsTheTokenAndTheRawNonce() async throws {
        let principalID = UUID()
        let resp = PostSessionGoogleResponse(
            accessToken: "a", expiresIn: 900, principalId: principalID, refreshToken: "r")
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/google")
            return .init(statusCode: 200, data: encodeJSON(resp))
        }
        let client = makeClient()
        let nonce = AuthClient.makeNonce()
        XCTAssertEqual(NonceGenerator.hashSHA256Hex(nonce.raw), nonce.hashed)

        try await client.signInWithGoogle(idToken: "google.id.token", nonce: nonce.raw)

        let req: PostSessionGoogleRequest = try decodeJSON(
            URLProtocolStub.recordedRequests().first?.httpBody ?? Data())
        XCTAssertEqual(req.idToken, "google.id.token")
        XCTAssertEqual(req.nonce, nonce.raw)
        XCTAssertNil(req.restore)
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, principalID)
    }

    func testSignInWithGoogleSurfacesTypedErrors() async throws {
        for (code, expected) in [
            ("E_AUTH_GOOGLE_TOKEN_INVALID", AuthError.googleTokenInvalid),
            ("E_GOOGLE_JWKS_STALE", .googleJWKSStale),
            ("E_AUTH_MFA_REQUIRED", .mfaRequired),
        ] {
            URLProtocolStub.reset { _ in
                .init(statusCode: 401, data: Data("{\"code\":\"\(code)\"}".utf8),
                      headers: ["Content-Type": "application/problem+json"])
            }
            do {
                try await makeClient().signInWithGoogle(idToken: "t", nonce: "n")
                XCTFail("\(code): no error")
            } catch let err as AuthError {
                XCTAssertEqual(err, expected)
            }
        }
        XCTAssertTrue(AuthError.googleJWKSStale.isRetryable)
    }

    func testSignInWithEmailCodeSendsTheCodeAndSaysWhenItMadeTheAccount() async throws {
        let resp = PostSessionEmailCodeResponse(
            accessToken: "a", created: true, expiresIn: 900, principalId: UUID(), redirectTo: nil, refreshToken: "r")
        URLProtocolStub.reset { request in
            XCTAssertEqual(request.url?.path, "/v1/sessions/email_code")
            return .init(statusCode: 200, data: encodeJSON(resp))
        }
        let created = try await makeClient().signInWithEmailCode(email: "pat@example.com", code: "123 456", mfaCode: "000111")
        XCTAssertTrue(created)
        let req: PostSessionEmailCodeRequest = try decodeJSON(
            URLProtocolStub.recordedRequests().first?.httpBody ?? Data())
        XCTAssertEqual(req.email, "pat@example.com")
        XCTAssertEqual(req.code, "123456")
        XCTAssertEqual(req.mfaCode, "000111")
    }

    func testNewErrorCodesMap() {
        XCTAssertEqual(AuthErrorMapper.map(status: 401, code: "E_AUTH_EMAIL_CODE_INVALID"), .emailCodeInvalid)
        XCTAssertEqual(AuthErrorMapper.map(status: 409, code: "E_AUTH_IDENTITY_TAKEN"), .identityTaken)
        XCTAssertEqual(AuthErrorMapper.map(status: 409, code: "E_AUTH_LAST_SIGN_IN_METHOD"), .lastSignInMethod)
        XCTAssertEqual(AuthErrorMapper.map(status: 409, code: "E_AUTH_EMAIL_ALREADY_SET"), .emailAlreadySet)
    }

    func testSignUpWithPasskeyRunsTheSignUpCeremony() async throws {
        let principalID = UUID()
        let challengeRaw = "Y2hhbGxlbmdlLWJ5dGVz"
        let userIDRaw = "dXNlci1pZA"
        let beginData = try JSONSerialization.data(withJSONObject: [
            "options": ["publicKey": [
                "challenge": challengeRaw,
                "user": ["id": userIDRaw, "name": "Example", "displayName": "Example"],
                "authenticatorSelection": ["residentKey": "required", "userVerification": "required"],
            ]],
        ])
        let finish = PasskeySignUpResponse(
            accessToken: "a", expiresIn: 900, factorId: UUID(), principalId: principalID, refreshToken: "r")
        URLProtocolStub.reset { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            switch request.url?.path {
            case "/v1/sessions/webauthn/signup/begin":
                return .init(statusCode: 200, data: beginData)
            case "/v1/sessions/webauthn/signup/finish":
                return .init(statusCode: 200, data: encodeJSON(finish))
            default:
                XCTFail("unexpected path \(request.url?.path ?? "")")
                return .init(statusCode: 500, data: Data())
            }
        }
        let driver = FakePasskeyDriver()
        let config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!,
            appleServiceID: "com.gorillakit.test",
            webAuthnRPID: "example.com",
            keychainService: keychainService,
            keychainAccessGroup: nil
        )
        let client = AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            passkeyDriver: driver,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil),
            clock: { Date() }
        )

        try await client.signUpWithPasskey(name: "pat@example.com")

        XCTAssertEqual(driver.registerObservedRPID, "example.com")
        XCTAssertEqual(driver.registerObservedUserName, "pat@example.com")
        XCTAssertEqual(driver.registerObservedUserID, Data(base64URLEncoded: userIDRaw))
        let begin: PasskeySignUpBeginRequest = try decodeJSON(
            URLProtocolStub.recordedRequests().first?.httpBody ?? Data())
        XCTAssertEqual(begin.name, "pat@example.com")
        let s = await MainActor.run { client.session }
        XCTAssertEqual(s?.principalID, principalID)
    }

    private func makeClient() -> AuthClient {
        let config = AuthConfig.test(baseURL: URL(string: "https://auth.test")!, keychainService: keychainService)
        return AuthClient(
            config: config,
            urlSession: URLProtocolStub.makeSession(),
            appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: config.keychainService, accessGroup: nil),
            clock: { Date() }
        )
    }
}
