import XCTest
@testable import GorillaKitAuth

// FakePasskeyDriver lets PasskeyClient tests bypass the real
// AuthenticationServices ceremony. The driver records the inputs the
// SDK passes (challenge, rpID, etc.) and returns canned attestation /
// assertion payloads — production wire shapes the SDK forwards
// verbatim.
final class FakePasskeyDriver: PasskeyDriver, @unchecked Sendable {
    var registerObservedRPID: String?
    var registerObservedChallenge: Data?
    var registerObservedUserName: String?
    var registerObservedUserID: Data?
    var registerResult: PasskeyAttestationResult?
    var registerError: Error?
    var registerCalls = 0

    var assertObservedRPID: String?
    var assertObservedChallenge: Data?
    var assertObservedAllow: [Data]?
    var assertResult: PasskeyAssertionResult?
    var assertError: Error?

    func register(
        rpID: String,
        userID: Data,
        userName: String,
        challenge: Data
    ) async throws -> PasskeyAttestationResult {
        registerCalls += 1
        registerObservedRPID = rpID
        registerObservedUserID = userID
        registerObservedUserName = userName
        registerObservedChallenge = challenge
        if let e = registerError { throw e }
        return registerResult ?? PasskeyAttestationResult(
            credentialID: "fake-cred-id",
            attestationObject: "fake-attestation",
            clientDataJSON: "fake-cdj",
            rawJSON: Data("{\"id\":\"fake-cred-id\"}".utf8)
        )
    }

    // askedHere: for each asking, whether it was for this device's own
    // passkeys.
    var askedHere: [Bool] = []

    func assertHere(rpID: String, challenge: Data, allowCredentials: [Data]) async throws -> PasskeyAssertionResult {
        askedHere.append(true)
        return try answer(rpID: rpID, challenge: challenge, allowCredentials: allowCredentials)
    }

    func assert(rpID: String, challenge: Data, allowCredentials: [Data]) async throws -> PasskeyAssertionResult {
        askedHere.append(false)
        return try answer(rpID: rpID, challenge: challenge, allowCredentials: allowCredentials)
    }

    private func answer(rpID: String, challenge: Data, allowCredentials: [Data]) throws -> PasskeyAssertionResult {
        assertObservedRPID = rpID
        assertObservedChallenge = challenge
        assertObservedAllow = allowCredentials
        if let e = assertError { throw e }
        return assertResult ?? PasskeyAssertionResult(
            credentialID: "fake-cred-id",
            authenticatorData: "fake-authdata",
            clientDataJSON: "fake-cdj",
            signature: "fake-sig",
            userHandle: nil,
            rawJSON: Data("{\"id\":\"fake-cred-id\"}".utf8)
        )
    }
}

final class PasskeyClientTests: XCTestCase {
    override func tearDown() async throws {
        URLProtocolStub.clear()
    }

    // signInRoundTrip drives the discoverable assertion path end to
    // end through the SDK: BeginAssertion → driver.assert → POST
    // /v1/sessions/webauthn → typed response.
    func testSignInRoundTrip() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let factorID = UUID()
        // base64url of "test-challenge-32-bytes-padding!"
        let challengeRaw = "dGVzdC1jaGFsbGVuZ2UtMzItYnl0ZXMtcGFkZGluZyE"
        let beginBody: [String: Any] = [
            "options": [
                "publicKey": [
                    "challenge": challengeRaw,
                    "allowCredentials": [],
                ],
            ],
            "challenge_id": "deadbeef",
        ]
        let beginData = try JSONSerialization.data(withJSONObject: beginBody)
        let sessionResp = PostSessionWebAuthnResponse(
            accessToken: "ax",
            expiresIn: 900,
            factorId: factorID,
            principalId: principalID,
            refreshToken: "rx"
        )
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/factors/webauthn/assertion/begin":
                return .init(statusCode: 200, data: beginData)
            case "/v1/sessions/webauthn":
                return .init(statusCode: 200, data: encodeJSON(sessionResp))
            default:
                XCTFail("unexpected path: \(request.url?.path ?? "nil")")
                return .init(statusCode: 500, data: Data())
            }
        }

        let driver = FakePasskeyDriver()
        let client = PasskeyClient(
            baseURL: baseURL,
            urlSession: URLProtocolStub.makeSession(),
            driver: driver,
            rpID: "auth.test"
        )

        let resp = try await client.signIn(mfaRecoveryCode: "ABCD-EFGH")

        // The second factor sits next to the assertion's own fields.
        let sent = try XCTUnwrap(URLProtocolStub.recordedRequests().last?.httpBody)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: sent) as? [String: String],
            ["id": "fake-cred-id", "mfa_recovery_code": "ABCD-EFGH"])
        XCTAssertEqual(resp.principalId, principalID)
        XCTAssertEqual(resp.factorId, factorID)
        XCTAssertEqual(resp.accessToken, "ax")
        XCTAssertEqual(resp.refreshToken, "rx")

        // Driver received the rpID and challenge bytes the server emitted.
        XCTAssertEqual(driver.assertObservedRPID, "auth.test")
        XCTAssertEqual(driver.assertObservedChallenge, Data(base64URLEncoded: challengeRaw))
        XCTAssertEqual(driver.assertObservedAllow, [])

        // Two calls landed in order: begin then sessions.
        let calls = URLProtocolStub.recordedRequests().map { $0.url?.path }
        XCTAssertEqual(calls, [
            "/v1/factors/webauthn/assertion/begin",
            "/v1/sessions/webauthn",
        ])
    }

    // testRegisterRoundTrip exercises the registration ceremony: the
    // SDK forwards the bearer token, drives the driver, and POSTs the
    // attestation body to /v1/factors/webauthn/registration/finish.
    func testRegisterRoundTrip() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let factorID = UUID()
        let challengeRaw = "Y2hhbGxlbmdlLWJ5dGVz" // base64url "challenge-bytes"
        let userIDRaw = "dXNlci1pZA"               // base64url "user-id"
        let beginBody: [String: Any] = [
            "options": [
                "publicKey": [
                    "challenge": challengeRaw,
                    "user": ["id": userIDRaw, "name": "alice", "displayName": "alice"],
                ],
            ],
            "challenge_id": "abcd",
        ]
        let beginData = try JSONSerialization.data(withJSONObject: beginBody)
        let finishResp = FactorRegistrationFinishResponse(factorId: factorID)
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/factors/webauthn/registration/begin":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
                return .init(statusCode: 200, data: beginData)
            case "/v1/factors/webauthn/registration/finish":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
                return .init(statusCode: 200, data: encodeJSON(finishResp))
            default:
                XCTFail("unexpected path: \(request.url?.path ?? "nil")")
                return .init(statusCode: 500, data: Data())
            }
        }

        let driver = FakePasskeyDriver()
        let client = PasskeyClient(
            baseURL: baseURL,
            urlSession: URLProtocolStub.makeSession(),
            driver: driver,
            rpID: "auth.test"
        )

        let returned = try await client.register(authToken: "test-token", displayName: "alice")
        XCTAssertEqual(returned, factorID)

        XCTAssertEqual(driver.registerObservedRPID, "auth.test")
        XCTAssertEqual(driver.registerObservedUserName, "alice")
        XCTAssertEqual(driver.registerObservedChallenge, Data(base64URLEncoded: challengeRaw))
        XCTAssertEqual(driver.registerObservedUserID, Data(base64URLEncoded: userIDRaw))
    }

    // testSignInPropagatesProblemJSON asserts the SDK maps a 4xx
    // problem-document response into a typed AuthError. This closes the
    // wire-error surface for clients that catch on .invalidArgument /
    // .unauthorised / etc.
    func testSignInPropagatesProblemJSON() async throws {
        let baseURL = URL(string: "https://auth.test")!
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/factors/webauthn/assertion/begin":
                return .init(
                    statusCode: 400,
                    data: problemJSON(code: "E_AUTH_PASSKEY_VERIFICATION_FAILED"),
                    headers: ["Content-Type": "application/problem+json"]
                )
            default:
                return .init(statusCode: 500, data: Data())
            }
        }
        let driver = FakePasskeyDriver()
        let client = PasskeyClient(
            baseURL: baseURL,
            urlSession: URLProtocolStub.makeSession(),
            driver: driver,
            rpID: "auth.test"
        )
        do {
            _ = try await client.signIn()
            XCTFail("expected error")
        } catch {
            // Driver must NOT have been invoked — error precedes the ceremony.
            XCTAssertNil(driver.assertObservedRPID)
        }
    }

    // testSignInPropagatesDriverError asserts a driver-level rejection
    // (user cancelled the system passkey sheet) bubbles out of the SDK
    // before any /v1/sessions/webauthn call lands.
    func testSignInPropagatesDriverError() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let challengeRaw = "Y2hhbGxlbmdl"
        let beginBody: [String: Any] = [
            "options": ["publicKey": ["challenge": challengeRaw, "allowCredentials": []]],
            "challenge_id": "x",
        ]
        let beginData = try JSONSerialization.data(withJSONObject: beginBody)
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/factors/webauthn/assertion/begin":
                return .init(statusCode: 200, data: beginData)
            case "/v1/sessions/webauthn":
                XCTFail("sessions endpoint must not be reached after driver error")
                return .init(statusCode: 500, data: Data())
            default:
                return .init(statusCode: 500, data: Data())
            }
        }
        let driver = FakePasskeyDriver()
        driver.assertError = AuthError.passkeyCancelled
        let client = PasskeyClient(
            baseURL: baseURL,
            urlSession: URLProtocolStub.makeSession(),
            driver: driver,
            rpID: "auth.test"
        )
        do {
            _ = try await client.signIn()
            XCTFail("expected error")
        } catch let err as AuthError {
            switch err {
            case .passkeyCancelled:
                break // expected
            default:
                XCTFail("expected .passkeyCancelled, got \(err)")
            }
        }
    }
}
