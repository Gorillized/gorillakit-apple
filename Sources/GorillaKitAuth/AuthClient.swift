import Foundation
import os
#if canImport(Combine)
import Combine
#endif

// AuthClient is the SDK's public surface. Pattern matches Clerk-iOS:
// observable singleton-style with a typed `session` published property.
// Concurrency contract:
//   * Public mutating methods (signInWithApple / signOut / restoreSession)
//     are serialized inside the class via async-await; concurrent
//     callers do not produce two parallel network round-trips.
//   * getToken is internally serialised through `refreshActor` so N
//     concurrent callers within `refreshLeeway` of expiry produce
//     exactly one /v1/sessions/refresh call.
//   * `session` writes always happen on the MainActor so SwiftUI
//     observers see a consistent value.
//
// Instances are intended to be long-lived (per app lifetime). Construct
// once, hold a reference, and consume `$session` via `@StateObject` /
// `@EnvironmentObject` or via Combine's `objectWillChange`.
public final class AuthClient: ObservableObject, @unchecked Sendable {
    internal static let logSubsystem = "com.gorillakit.auth.sdk"

    @Published public private(set) var session: Session?

    private let config: AuthConfig
    private let urlSession: URLSession
    private let appleDriver: AppleSignInDriver
    private let passkeyDriver: PasskeyDriver
    private let tokenStore: TokenStore
    private let refreshActor: RefreshActor
    private let clock: @Sendable () -> Date
    private let log = Logger(subsystem: AuthClient.logSubsystem, category: "auth")

    // Public init — wires the production Apple driver and a default
    // URLSession with caching disabled (the SDK does not cache HTTP
    // responses; the keychain is the only durable store).
    public convenience init(config: AuthConfig) {
        let session = URLSession(configuration: AuthClient.makeDefaultConfiguration())
        let appleDriver: AppleSignInDriver
        let passkeyDriver: PasskeyDriver
        #if canImport(AuthenticationServices) && (os(iOS) || os(macOS))
        appleDriver = ProductionAppleSignInDriver(serviceID: config.appleServiceID)
        passkeyDriver = ProductionPasskeyDriver()
        #else
        appleDriver = UnsupportedAppleSignInDriver()
        passkeyDriver = UnsupportedPasskeyDriver()
        #endif
        self.init(
            config: config,
            urlSession: session,
            appleDriver: appleDriver,
            passkeyDriver: passkeyDriver,
            keychain: KeychainStorage(service: config.keychainService, accessGroup: config.keychainAccessGroup),
            clock: { Date() }
        )
    }

    // Designated init — internal so tests can swap a fake Apple driver,
    // a stubbed URLProtocol session, an in-memory keychain, and a
    // controllable clock.
    internal init(
        config: AuthConfig,
        urlSession: URLSession,
        appleDriver: AppleSignInDriver,
        passkeyDriver: PasskeyDriver = UnsupportedPasskeyDriver(),
        keychain: KeychainStorage,
        clock: @escaping @Sendable () -> Date
    ) {
        self.config = config
        self.urlSession = urlSession
        self.appleDriver = appleDriver
        self.passkeyDriver = passkeyDriver
        self.tokenStore = TokenStore(keychain: keychain)
        self.refreshActor = RefreshActor()
        self.clock = clock
    }

    public static func makeDefaultConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpAdditionalHeaders = ["Accept": "application/json"]
        return cfg
    }

    // MARK: - Public API

    public func signInWithApple() async throws {
        let hashedNonce = NonceGenerator.make()
        let appleResult = try await appleDriver.signIn(hashedNonce: hashedNonce)
        let req = PostSessionAppleRequest(
            identityToken: appleResult.identityToken,
            nonce: appleResult.hashedNonce
        )
        let resp: PostSessionAppleResponse = try await postJSON(
            path: "/v1/sessions/apple",
            body: req,
            authToken: nil
        )
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: resp.accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(resp.expiresIn)),
            refreshToken: resp.refreshToken,
            principalID: resp.principalId,
            scopes: ["user"]
        )
        try await tokenStore.save(snapshot)
        await publishSession(from: snapshot)
    }

    // signInWithPasskey runs the discoverable WebAuthn assertion + a
    // /v1/sessions/webauthn round-trip, then publishes a Session via
    // the same path as signInWithApple. Throws AuthError variants on
    // ceremony failure / server rejection.
    public func signInWithPasskey() async throws {
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID
        )
        let resp = try await client.signIn()
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: resp.accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(resp.expiresIn)),
            refreshToken: resp.refreshToken,
            principalID: resp.principalId,
            scopes: ["user"]
        )
        _ = resp.factorId
        try await tokenStore.save(snapshot)
        await publishSession(from: snapshot)
    }

    // enrollPasskey runs the WebAuthn registration ceremony for the
    // currently signed-in principal. Returns the new factor id.
    @discardableResult
    public func enrollPasskey(displayName: String) async throws -> UUID {
        guard let snapshot = await tokenStore.load() else {
            throw AuthError.noSession
        }
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID
        )
        return try await client.register(authToken: snapshot.accessToken, displayName: displayName)
    }

    // signInWithPassword runs the password sign-in flow against
    // /v1/sessions/password. Pass `mfaCode` (or `mfaRecoveryCode`) when
    // resubmitting after the server signalled an MFA challenge via
    // E_AUTH_MFA_REQUIRED. On a successful first call (or successful
    // MFA satisfaction) the SDK persists the resulting tokens and
    // publishes the `Session`.
    public func signInWithPassword(
        email: String,
        password: String,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil
    ) async throws {
        let req = PostSessionPasswordRequest(
            email: email,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            password: password
        )
        let resp: PostSessionPasswordResponse = try await postJSON(
            path: "/v1/sessions/password",
            body: req,
            authToken: nil
        )
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: resp.accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(resp.expiresIn)),
            refreshToken: resp.refreshToken,
            principalID: resp.principalId,
            scopes: ["user"]
        )
        try await tokenStore.save(snapshot)
        await publishSession(from: snapshot)
    }

    // requestMagicLink hits POST /v1/sessions/magic_link/request. Always
    // succeeds (server returns 202 even for unknown emails per the
    // no-enumeration rule). `kind` is one of "signin", "signup",
    // "email_verify", "password_reset"; `redirectTo` is forwarded into
    // the issued link's `redirect_to` claim.
    public func requestMagicLink(
        email: String,
        kind: String = "signin",
        redirectTo: String? = nil
    ) async throws {
        let req = PostMagicLinkRequest(email: email, kind: kind, redirectTo: redirectTo)
        try await postJSONIgnoringResponse(
            path: "/v1/sessions/magic_link/request",
            body: req,
            authToken: nil
        )
    }

    // redeemMagicLink hits POST /v1/sessions/magic_link/redeem with the
    // token extracted from a magic-link callback URL. On `kind=signin`
    // / `signup` / `email_verify` the response carries access + refresh
    // tokens and the SDK persists + publishes the Session. On
    // `password_reset` the response only carries a `password_reset_token`
    // (no session is minted) — the caller drives the password-reset UI
    // flow and the SDK does NOT publish a Session.
    @discardableResult
    public func redeemMagicLink(token: String) async throws -> PostMagicLinkRedeemResponse {
        let req = PostMagicLinkRedeemRequest(token: token)
        let resp: PostMagicLinkRedeemResponse = try await postJSON(
            path: "/v1/sessions/magic_link/redeem",
            body: req,
            authToken: nil
        )
        if let accessToken = resp.accessToken,
           let refreshToken = resp.refreshToken,
           let expiresIn = resp.expiresIn,
           let principalId = resp.principalId {
            let now = clock()
            let snapshot = TokenSnapshot(
                accessToken: accessToken,
                accessExpiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
                refreshToken: refreshToken,
                principalID: principalId,
                scopes: ["user"]
            )
            try await tokenStore.save(snapshot)
            await publishSession(from: snapshot)
        }
        return resp
    }

    // beginTOTPEnrolment hits POST /v1/factors/totp/enrol for the
    // currently signed-in principal. Returns the enrolment artefacts
    // (provisioning URI, QR PNG base64, secret, opaque enrolment token
    // the caller echoes back on `finishTOTPEnrolment`).
    public func beginTOTPEnrolment(accountName: String? = nil) async throws -> EnrolTOTPResponse {
        guard let snapshot = await tokenStore.load() else {
            throw AuthError.noSession
        }
        let req = EnrolTOTPRequest(accountName: accountName)
        return try await postJSON(
            path: "/v1/factors/totp/enrol",
            body: req,
            authToken: snapshot.accessToken
        )
    }

    // finishTOTPEnrolment hits POST /v1/factors/totp/enrol/finish with
    // the enrolment token + verification code the user entered. On
    // success returns the new factor id + the recovery codes (shown
    // to the user once).
    public func finishTOTPEnrolment(
        enrolmentToken: String,
        code: String
    ) async throws -> FinishEnrolTOTPResponse {
        guard let snapshot = await tokenStore.load() else {
            throw AuthError.noSession
        }
        let req = FinishEnrolTOTPRequest(code: code, enrolmentToken: enrolmentToken)
        return try await postJSON(
            path: "/v1/factors/totp/enrol/finish",
            body: req,
            authToken: snapshot.accessToken
        )
    }

    // handleUniversalLink inspects an incoming Universal-Link URL and,
    // if it matches the configured `baseURL`'s magic-link callback path,
    // extracts the token and posts a notification to any in-flight
    // AuthScreenViewModel waiting on the magic-link round-trip. Returns
    // true if the URL was recognised and consumed; false otherwise so
    // the host app can fall through to other handlers.
    @discardableResult
    public func handleUniversalLink(_ url: URL) -> Bool {
        guard let token = AuthClient.extractMagicLinkToken(from: url, baseURL: config.baseURL) else {
            return false
        }
        NotificationCenter.default.post(
            name: AuthClient.magicLinkReceivedNotification,
            object: self,
            userInfo: [AuthClient.magicLinkTokenKey: token]
        )
        return true
    }

    // Notification posted by `handleUniversalLink` when a magic-link
    // URL has been recognised. The userInfo dict carries the extracted
    // token under `magicLinkTokenKey` so observers (typically an
    // AuthScreenViewModel waiting in `.magicLinkSent`) can resume the
    // flow by calling `redeemMagicLink(token:)`.
    public static let magicLinkReceivedNotification = Notification.Name("com.gorillakit.auth.magicLinkReceived")
    public static let magicLinkTokenKey = "token"

    // extractMagicLinkToken returns the `token` query parameter when
    // `url` matches the magic-link callback path under `baseURL`.
    // Exposed `internal` for unit tests.
    internal static func extractMagicLinkToken(from url: URL, baseURL: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let baseHost = baseURL.host?.lowercased()
        if let host = comps.host?.lowercased(), let baseHost, host != baseHost {
            return nil
        }
        let path = comps.path
        let basePath = baseURL.path
        let expected = (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
            + "/v1/sessions/magic_link/callback"
        guard path == expected || path == "/v1/sessions/magic_link/callback" else {
            return nil
        }
        return comps.queryItems?.first(where: { $0.name == "token" })?.value
    }

    public func getToken() async throws -> String {
        guard let snapshot = await tokenStore.load() else {
            throw AuthError.noSession
        }
        let now = clock()
        if snapshot.accessExpiresAt.timeIntervalSince(now) > config.refreshLeeway {
            return snapshot.accessToken
        }
        let refreshed = try await refreshActor.perform { [self] in
            try await self.performRefresh(using: snapshot.refreshToken)
        }
        return refreshed.accessToken
    }

    public func signOut() async throws {
        let snapshot = await tokenStore.load()
        if let snapshot, !snapshot.refreshToken.isEmpty {
            // Best-effort revoke — server-side state cleanup. Network
            // failure or already-revoked still proceeds with local
            // teardown so a signed-out user is never stuck on a stale
            // session because the network is offline.
            do {
                let body = PostSessionRevokeRequest(
                    refreshToken: snapshot.refreshToken
                )
                let _: PostSessionRevokeResponse = try await postJSON(
                    path: "/v1/sessions/revoke",
                    body: body,
                    authToken: snapshot.accessToken
                )
            } catch {
                log.notice("signOut: revoke call failed; proceeding with local clear: \(String(describing: error), privacy: .public)")
            }
        }
        try await tokenStore.clear()
        await MainActor.run {
            self.session = nil
        }
    }

    public func restoreSession() async throws {
        guard let snapshot = await tokenStore.load() else {
            await MainActor.run { self.session = nil }
            return
        }
        let now = clock()
        let resolved: TokenSnapshot
        if snapshot.accessExpiresAt.timeIntervalSince(now) > config.refreshLeeway {
            resolved = snapshot
        } else {
            do {
                resolved = try await refreshActor.perform { [self] in
                    try await self.performRefresh(using: snapshot.refreshToken)
                }
            } catch {
                // A refresh failure on boot is fatal for the session —
                // the credential is unusable and we surface the error
                // verbatim so callers can decide whether to re-prompt.
                try? await tokenStore.clear()
                await MainActor.run { self.session = nil }
                throw error
            }
        }
        await publishSession(from: resolved)
    }

    // MARK: - Internal helpers

    // performRefresh is the body of the singleton refresh call. It runs
    // serialised inside RefreshActor so concurrent callers all observe
    // the same persisted snapshot. On E_AUTH_REFRESH_REPLAY the local
    // credential is cleared (the lineage is dead server-side; nothing
    // we hold is usable).
    private func performRefresh(using refreshToken: String) async throws -> TokenSnapshot {
        let req = PostSessionRefreshRequest(refreshToken: refreshToken)
        let resp: PostSessionRefreshResponse
        do {
            resp = try await postJSON(path: "/v1/sessions/refresh", body: req, authToken: nil)
        } catch AuthError.refreshReplay {
            try? await tokenStore.clear()
            await MainActor.run { self.session = nil }
            throw AuthError.refreshReplay
        } catch AuthError.sessionRevoked {
            try? await tokenStore.clear()
            await MainActor.run { self.session = nil }
            throw AuthError.sessionRevoked
        } catch AuthError.sessionExpired {
            try? await tokenStore.clear()
            await MainActor.run { self.session = nil }
            throw AuthError.sessionExpired
        }
        guard let existing = await tokenStore.load() else {
            // Token store cleared underneath us (e.g. concurrent
            // signOut). Refresh succeeded server-side but the client
            // has no principal id to bind the snapshot to — surface
            // noSession rather than minting a phantom UUID.
            throw AuthError.noSession
        }
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: resp.accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(resp.expiresIn)),
            refreshToken: resp.refreshToken,
            principalID: existing.principalID,
            scopes: existing.scopes
        )
        try await tokenStore.save(snapshot)
        await publishSession(from: snapshot)
        return snapshot
    }

    private func publishSession(from snapshot: TokenSnapshot) async {
        let s = Session(
            principalID: snapshot.principalID,
            scopes: snapshot.scopes,
            accessTokenExpiresAt: snapshot.accessExpiresAt
        )
        await MainActor.run {
            self.session = s
        }
    }

    // MARK: - HTTP

    // postJSON encodes `body` as JSON, performs the POST, and decodes
    // the 200 response. Non-2xx responses with `application/problem+json`
    // bodies are mapped to AuthError via AuthErrorMapper. Decode and
    // transport errors are surfaced as their own AuthError variants.
    private func postJSON<Req: Encodable, Resp: Decodable>(
        path: String,
        body: Req,
        authToken: String?
    ) async throws -> Resp {
        var url = config.baseURL
        url.appendPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        do {
            let enc = JSONEncoder()
            request.httpBody = try enc.encode(body)
        } catch {
            throw AuthError.decode(message: "encode body: \(error)")
        }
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
            do {
                let dec = JSONDecoder()
                return try dec.decode(Resp.self, from: data)
            } catch {
                throw AuthError.decode(message: "\(error)")
            }
        }
        let problem = decodeProblemCode(data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        throw AuthErrorMapper.map(status: http.statusCode, code: problem)
    }

    // postJSONIgnoringResponse posts the JSON-encoded body and discards
    // any 2xx response payload. Used by endpoints that return 202 with
    // an empty body (e.g. /v1/sessions/magic_link/request, which always
    // returns 202 per the no-enumeration rule).
    private func postJSONIgnoringResponse<Req: Encodable>(
        path: String,
        body: Req,
        authToken: String?
    ) async throws {
        var url = config.baseURL
        url.appendPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        do {
            let enc = JSONEncoder()
            request.httpBody = try enc.encode(body)
        } catch {
            throw AuthError.decode(message: "encode body: \(error)")
        }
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
            return
        }
        let problem = decodeProblemCode(data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
        throw AuthErrorMapper.map(status: http.statusCode, code: problem)
    }

    private func decodeProblemCode(_ data: Data, contentType: String?) -> String? {
        let isProblem = contentType?.lowercased().contains("application/problem+json") ?? false
        guard isProblem, !data.isEmpty else { return nil }
        return (try? JSONDecoder().decode(ProblemDocument.self, from: data))?.code
    }
}

// Fallback driver for platforms that don't have AuthenticationServices —
// only present so the package compiles on Linux test runners. The
// production path on iOS / macOS uses ProductionAppleSignInDriver.
private struct UnsupportedAppleSignInDriver: AppleSignInDriver {
    func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
        throw AuthError.appleSignInFailed(message: "AuthenticationServices is not available on this platform")
    }
}
