import Foundation

// PasskeyClient drives the WebAuthn registration + assertion ceremonies
// end-to-end against gkit-auth. Construct a PasskeyClient via the
// AuthClient `signInWithPasskey` / `enrollPasskey` entry points; direct
// instantiation is reserved for tests.
//
// Concurrency: the client is stateless — each ceremony is a discrete
// async call that walks /v1/factors/webauthn/{registration,assertion}/
// {begin,finish} or /v1/sessions/webauthn. Concurrent enrollments are
// safe (server-side challenge handling serialises them).
internal final class PasskeyClient: @unchecked Sendable {
    private let baseURL: URL
    private let urlSession: URLSession
    private let driver: PasskeyDriver
    private let rpID: String
    // projectKey is the project's publishable key, sent with every
    // request (see AuthConfig.publishableKey).
    private let projectKey: String?
    // sessionHeaders go with the two requests that open a session
    // (sign-up finish, sign-in): the terms the person agreed to.
    private let sessionHeaders: [String: String]
    // afterSheet runs once a sign-in's sheet has closed, before auth is
    // asked for the session, and can stop it by throwing.
    private let afterSheet: @Sendable () throws -> Void

    init(
        baseURL: URL, urlSession: URLSession, driver: PasskeyDriver, rpID: String,
        projectKey: String? = nil, sessionHeaders: [String: String] = [:],
        afterSheet: @escaping @Sendable () throws -> Void = {}
    ) {
        self.afterSheet = afterSheet
        self.sessionHeaders = sessionHeaders
        self.baseURL = baseURL
        self.urlSession = urlSession
        self.driver = driver
        self.rpID = rpID
        self.projectKey = projectKey
    }

    // register drives the full registration ceremony for the supplied
    // bearer-authenticated principal: GET options, run the
    // ASAuthorization registration request, POST the response, return
    // the new factor id.
    //
    // `renew`, when given, is asked for a new token once when the
    // server refuses the one sent (it gets the refused token); the
    // step is then sent again with it. The server checks the token
    // before the challenge, so the passkey the person just made still
    // registers without a second ceremony.
    func register(
        authToken: String,
        displayName: String,
        renew: (@Sendable (String) async throws -> String)? = nil
    ) async throws -> UUID {
        var token = authToken
        var renewed = false
        func withToken<T>(_ step: (String) async throws -> T) async throws -> T {
            do {
                return try await step(token)
            } catch let err as AuthError where err.refusesTheToken && renew != nil && !renewed {
                renewed = true
                token = try await renew!(token)
                return try await step(token)
            }
        }
        let beginResp = try await withToken { token in
            try await postBegin(
                path: "/v1/factors/webauthn/registration/begin",
                authToken: token,
                body: EmptyBody()
            )
        }
        let begin = try parseRegistrationBegin(beginResp)
        let attestation = try await driver.register(
            rpID: rpID,
            userID: begin.userID,
            userName: displayName,
            challenge: begin.challenge
        )
        let resp: FactorRegistrationFinishResponse = try await withToken { token in
            try await postRaw(
                path: "/v1/factors/webauthn/registration/finish",
                authToken: token,
                body: attestation.rawJSON
            )
        }
        return resp.factorId
    }

    // signUp makes a new account whose way in is a new passkey: the
    // sign-up ceremony's begin (no account, no token), the platform
    // passkey (always discoverable, user verification required), then
    // finish, which answers with the new account's session.
    func signUp(name: String) async throws -> PasskeySignUpResponse {
        let beginResp = try await postBegin(
            path: "/v1/sessions/webauthn/signup/begin",
            authToken: nil,
            body: PasskeySignUpBeginRequest(name: name.isEmpty ? nil : name)
        )
        let begin = try parseRegistrationBegin(beginResp)
        let attestation = try await driver.register(
            rpID: rpID,
            userID: begin.userID,
            userName: name.isEmpty ? begin.userName : name,
            challenge: begin.challenge
        )
        try afterSheet()
        return try await postRaw(
            path: "/v1/sessions/webauthn/signup/finish",
            authToken: nil,
            body: attestation.rawJSON,
            headers: sessionHeaders
        )
    }

    // signIn drives the discoverable-credential authentication
    // ceremony AND mints a session via /v1/sessions/webauthn. Returns
    // the access + refresh tokens and the resolved principal id. A
    // challenge works once, so a sign-in sent again with the
    // authenticator code runs the whole ceremony again.
    // `thisDeviceOnly` never offers a passkey from another device.
    func signIn(
        mfaCode: String? = nil, mfaRecoveryCode: String? = nil, thisDeviceOnly: Bool = false,
        answered: @MainActor @Sendable (_ fromAnotherDevice: Bool) -> Void = { _ in }
    ) async throws -> PostSessionWebAuthnResponse {
        let beginResp = try await postBegin(
            path: "/v1/factors/webauthn/assertion/begin",
            authToken: nil,
            body: EmptyBody()
        )
        let begin = try parseAssertionBegin(beginResp)
        let ask = thisDeviceOnly ? driver.assertHere : driver.assert
        let assertion = try await ask(rpID, begin.challenge, begin.allowCredentialIDs)
        try afterSheet()
        await answered(assertion.fromAnotherDevice)
        return try await postRaw(
            path: "/v1/sessions/webauthn",
            authToken: nil,
            body: try PasskeyClient.adding(
                ["mfa_code": mfaCode, "mfa_recovery_code": mfaRecoveryCode].compactMapValues { $0 },
                to: assertion.rawJSON),
            headers: sessionHeaders
        )
    }

    // adding puts the second factor next to the assertion's own fields.
    // Without one the assertion goes as the driver made it.
    private static func adding(_ fields: [String: String], to assertion: Data) throws -> Data {
        guard !fields.isEmpty else { return assertion }
        guard var root = try JSONSerialization.jsonObject(with: assertion) as? [String: Any] else {
            throw AuthError.passkeyFailed(message: "assertion: invalid shape")
        }
        for (name, value) in fields { root[name] = value }
        return try JSONSerialization.data(withJSONObject: root)
    }

    // MARK: - Wire

    private struct EmptyBody: Encodable {}

    private struct RegistrationBegin {
        let challenge: Data
        let userID: Data
        let userName: String
    }

    private struct AssertionBegin {
        let challenge: Data
        let allowCredentialIDs: [Data]
    }

    private func parseRegistrationBegin(_ data: Data) throws -> RegistrationBegin {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let options = root["options"] as? [String: Any],
              let response = options["publicKey"] as? [String: Any] ?? options["response"] as? [String: Any] ?? options as [String: Any]?,
              let challenge = (response["challenge"] as? String).flatMap({ Data(base64URLEncoded: $0) }) else {
            throw AuthError.passkeyFailed(message: "registration/begin: invalid response shape")
        }
        let userID: Data
        let user = response["user"] as? [String: Any]
        if let idStr = user?["id"] as? String, let bytes = Data(base64URLEncoded: idStr) {
            userID = bytes
        } else {
            userID = Data()
        }
        let userName = (user?["name"] as? String) ?? ""
        return RegistrationBegin(challenge: challenge, userID: userID, userName: userName)
    }

    private func parseAssertionBegin(_ data: Data) throws -> AssertionBegin {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let options = root["options"] as? [String: Any],
              let response = options["publicKey"] as? [String: Any] ?? options["response"] as? [String: Any] ?? options as [String: Any]?,
              let challenge = (response["challenge"] as? String).flatMap({ Data(base64URLEncoded: $0) }) else {
            throw AuthError.passkeyFailed(message: "assertion/begin: invalid response shape")
        }
        var allow: [Data] = []
        if let list = response["allowCredentials"] as? [[String: Any]] {
            for item in list {
                if let idStr = item["id"] as? String, let bytes = Data(base64URLEncoded: idStr) {
                    allow.append(bytes)
                }
            }
        }
        return AssertionBegin(challenge: challenge, allowCredentialIDs: allow)
    }

    private func postBegin<Body: Encodable>(path: String, authToken: String?, body: Body) async throws -> Data {
        var url = baseURL
        url.appendPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let projectKey, !projectKey.isEmpty {
            request.setValue(projectKey, forHTTPHeaderField: AuthConfig.projectKeyHeader)
        }
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(body)
        return try await runHTTP(request)
    }

    private func postRaw<Resp: Decodable>(
        path: String, authToken: String?, body: Data, headers: [String: String] = [:]
    ) async throws -> Resp {
        var url = baseURL
        url.appendPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let projectKey, !projectKey.isEmpty {
            request.setValue(projectKey, forHTTPHeaderField: AuthConfig.projectKeyHeader)
        }
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        let data = try await runHTTP(request)
        do {
            return try JSONDecoder().decode(Resp.self, from: data)
        } catch {
            throw AuthError.decode(message: "\(error)")
        }
    }

    private func runHTTP(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch let urlError as URLError {
            throw AuthError.network(code: urlError.code.rawValue)
        } catch {
            throw AuthError.network(code: -1)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AuthError.unexpectedStatus(status: 0, code: nil)
        }
        if (200..<300).contains(http.statusCode) {
            return data
        }
        throw AuthClient.refusal(http, data)
    }
}

// Data <-> base64url helpers. Production passkey responses ship as
// base64url strings on the wire; AuthenticationServices delivers the
// same shape from the iOS side (see Data.base64URLEncodedString in
// AppleSignInDriver.swift).
internal extension Data {
    init?(base64URLEncoded s: String) {
        var b = s
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b.append("=") }
        guard let d = Data(base64Encoded: b) else { return nil }
        self = d
    }
}
