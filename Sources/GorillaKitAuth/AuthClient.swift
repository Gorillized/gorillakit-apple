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

    // config is what the client was built with: where auth is, the
    // project and its sign-in methods.
    public let config: AuthConfig
    private let urlSession: URLSession
    private let appleDriver: AppleSignInDriver
    private let passkeyDriver: PasskeyDriver
    private let tokenStore: TokenStore
    private let refreshActor: RefreshActor
    private let clock: @Sendable () -> Date
    private let log = Logger(subsystem: AuthClient.logSubsystem, category: "auth")

    // The Apple credential of a sign-in the server answered with
    // E_AUTH_MFA_REQUIRED, kept so completeSignInWithApple can send it
    // again with the code instead of showing the Apple sheet twice.
    private let pendingAppleLock = NSLock()
    private var pendingApple: (identityToken: String, nonce: String, restore: Bool, code: String?)?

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
            sharedKeychain: config.sharedKeychainService.map {
                KeychainStorage(service: $0, accessGroup: config.keychainAccessGroup)
            },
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
        sharedKeychain: KeychainStorage? = nil,
        clock: @escaping @Sendable () -> Date
    ) {
        self.config = config
        self.urlSession = urlSession
        self.appleDriver = appleDriver
        self.passkeyDriver = passkeyDriver
        self.tokenStore = TokenStore(
            keychain: keychain,
            sharedKeychain: sharedKeychain,
            project: config.projectID
        )
        self.refreshActor = RefreshActor()
        self.clock = clock
    }

    public static func makeDefaultConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpAdditionalHeaders = [
            "Accept": "application/json",
            "User-Agent": AuthClient.userAgent,
        ]
        return cfg
    }

    // userAgent names the app and the device, for the person's list of
    // signed-in devices. The server stores it as sent, for example
    // "DiveLab/2.1 (iPhone15,2; iOS 18.1.0) GorillaKitAuth". It carries
    // no personal data: the device's own name needs an entitlement since
    // iOS 16, so the hardware model is used.
    internal static let userAgent: String = {
        let info = Bundle.main.infoDictionary
        let app = token((info?["CFBundleName"] as? String) ?? "App")
        let version = token((info?["CFBundleShortVersionString"] as? String) ?? "0")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let platform = "iOS"
        #elseif os(macOS)
        let platform = "macOS"
        #elseif os(watchOS)
        let platform = "watchOS"
        #elseif os(tvOS)
        let platform = "tvOS"
        #else
        let platform = "visionOS"
        #endif
        return "\(app)/\(version) (\(deviceModel()); \(platform) \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)) GorillaKitAuth"
    }()

    // token keeps a User-Agent product token to letters, digits and
    // ._-, so an app name with spaces or brackets cannot break the
    // header's shape.
    internal static func token(_ s: String, also extra: String = "") -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-" + extra)
        let kept = String(s.map { allowed.contains($0) ? $0 : "-" }.prefix(40))
        return kept.isEmpty ? "App" : kept
    }

    // model keeps a hardware model id as Apple writes it ("iPhone15,2"):
    // the comma is fine inside the header's parenthesised comment.
    private static func model(_ s: String) -> String { token(s, also: ",") }

    // deviceModel is the hardware model: "iPhone15,2" on a phone,
    // "Mac14,2" on a Mac, the simulated model in the simulator.
    private static func deviceModel() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty {
            return model(sim)
        }
        #if os(macOS)
        var size = 0
        if sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 {
                return model(String(cString: buf))
            }
        }
        #endif
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return model.isEmpty ? "unknown" : Self.model(model)
    }

    // MARK: - Public API

    // signInWithApple shows the Apple sheet and signs in with the
    // result. For an account with an authenticator it throws
    // AuthError.mfaRequired; ask the person for the code and call
    // completeSignInWithApple.
    //
    // restore: true takes back the person's own deletion of the account
    // while its grace runs (see deleteAccount). Without it, signing in to
    // such an account throws AuthError.principalDeletionPending.
    public func signInWithApple(restore: Bool = false) async throws {
        // Apple gets the hash; the server gets the raw nonce and
        // checks it against the hash inside the identity token.
        // A new sign-in replaces one still waiting for its code.
        setPendingApple(nil)
        let nonce = NonceGenerator.make()
        let appleResult = try await appleDriver.signIn(hashedNonce: nonce.hashed)
        try await postAppleSignIn(
            identityToken: appleResult.identityToken,
            nonce: nonce.raw,
            restore: restore,
            authorizationCode: appleResult.authorizationCode,
            mfaCode: nil,
            mfaRecoveryCode: nil
        )
    }

    // completeSignInWithApple finishes an Apple sign-in that threw
    // AuthError.mfaRequired, sending the same Apple credential again
    // with the authenticator code (or a recovery code). A wrong code
    // throws AuthError.mfaInvalid and keeps the credential for another
    // try. Throws AuthError.malformedRequest when no Apple sign-in is
    // waiting for a code.
    public func completeSignInWithApple(
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil
    ) async throws {
        guard let pending = takePendingApple() else {
            throw AuthError.malformedRequest
        }
        do {
            try await postAppleSignIn(
                identityToken: pending.identityToken,
                nonce: pending.nonce,
                restore: pending.restore,
                authorizationCode: pending.code,
                mfaCode: mfaCode,
                mfaRecoveryCode: mfaRecoveryCode
            )
        } catch let err as AuthError {
            // A lost connection leaves the sign-in waiting, so the
            // person can try again without the Apple sheet.
            if case .network = err {
                setPendingApple(pending)
            }
            throw err
        }
    }

    private func takePendingApple() -> (identityToken: String, nonce: String, restore: Bool, code: String?)? {
        pendingAppleLock.lock()
        defer { pendingAppleLock.unlock() }
        let p = pendingApple
        pendingApple = nil
        return p
    }

    private func setPendingApple(_ p: (identityToken: String, nonce: String, restore: Bool, code: String?)?) {
        pendingAppleLock.lock()
        defer { pendingAppleLock.unlock() }
        pendingApple = p
    }

    private func postAppleSignIn(
        identityToken: String,
        nonce: String,
        restore: Bool,
        authorizationCode: String?,
        mfaCode: String?,
        mfaRecoveryCode: String?
    ) async throws {
        let req = PostSessionAppleRequest(
            authorizationCode: authorizationCode,
            identityToken: identityToken,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            nonce: nonce,
            restore: restore ? true : nil
        )
        let resp: PostSessionAppleResponse
        do {
            resp = try await postJSON(
                path: "/v1/sessions/apple",
                body: req,
                authToken: nil
            )
        } catch let err as AuthError where err == .mfaRequired || err == .mfaInvalid {
            // The code is spent only once the server signs in, so the
            // retry with the authenticator code sends it again.
            setPendingApple((identityToken, nonce, restore, authorizationCode))
            throw err
        }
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

    // makeNonce returns a fresh nonce for a sign-in with an ID token
    // from another SDK (Google's): give `hashed` to that SDK (for
    // GoogleSignIn, `GIDSignIn.sharedInstance.signIn(withPresenting:
    // hint:additionalScopes:nonce:)`) and pass `raw` to
    // signInWithGoogle. The token then works for this attempt only.
    public static func makeNonce() -> (raw: String, hashed: String) {
        let n = NonceGenerator.make()
        return (n.raw, n.hashed)
    }

    // signInWithGoogle signs in with an ID token from Google's own SDK
    // (GoogleSignIn), making the account on the first sign-in. `nonce`
    // is the raw nonce from makeNonce whose hash Google was given. The
    // token's audience must be one of the project's Google client ids
    // (google_client_ids), the iOS client's included.
    //
    // For an account with an authenticator it throws
    // AuthError.mfaRequired: call again with the same token and nonce
    // and `mfaCode` (or `mfaRecoveryCode`). An account is never joined
    // to another on a matching email address.
    public func signInWithGoogle(
        idToken: String,
        nonce: String,
        restore: Bool = false,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil
    ) async throws {
        let req = PostSessionGoogleRequest(
            idToken: idToken,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            nonce: nonce,
            restore: restore ? true : nil
        )
        let resp: PostSessionGoogleResponse = try await postJSON(
            path: "/v1/sessions/google",
            body: req,
            authToken: nil
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId
        )
    }

    // signUpWithPasskey creates an account whose only way in is a new
    // passkey and signs in to it. `name` is what the passkey is listed
    // under in the person's passwords (an email address or a name); it
    // is not stored as the account's address.
    public func signUpWithPasskey(name: String = "") async throws {
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey()
        )
        let resp = try await client.signUp(name: name)
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId
        )
    }

    // signInWithEmailCode redeems the six-digit code from a sign-in or
    // sign-up email (requestMagicLink sends it with the link), for a
    // person reading the email on another device. A code works once,
    // for five tries, until its link expires; only the newest email's
    // works. Every failure throws AuthError.emailCodeInvalid. Returns
    // true when the code made the account (a sign-up email's).
    //
    // For an account with an authenticator it throws
    // AuthError.mfaRequired (the try is spent): call again with the
    // same code and `mfaCode`.
    @discardableResult
    public func signInWithEmailCode(
        email: String,
        code: String,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil
    ) async throws -> Bool {
        let req = PostSessionEmailCodeRequest(
            code: code.filter { !$0.isWhitespace },
            email: email,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode
        )
        let resp: PostSessionEmailCodeResponse = try await postJSON(
            path: "/v1/sessions/email_code",
            body: req,
            authToken: nil
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId
        )
        return resp.created ?? false
    }

    private func saveSession(accessToken: String, refreshToken: String, expiresIn: Int, principalID: UUID) async throws {
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
            refreshToken: refreshToken,
            principalID: principalID,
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
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey()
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

    // enrollPasskey adds a new passkey to the signed-in account, as a way
    // to sign in, and returns its factor id. `displayName` is what the
    // person's passwords list it under (their email address or name). A
    // passkey already registered throws .passkeyAlreadyRegistered. An
    // access token the server refuses is refreshed and sent once more.
    @discardableResult
    public func enrollPasskey(displayName: String) async throws -> UUID {
        let token = try await getToken()
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey()
        )
        return try await client.register(authToken: token, displayName: displayName) { [self] rejected in
            try await self.refresh(rejected: rejected).accessToken
        }
    }

    // MARK: - Sign-in methods
    //
    // The signed-in person's ways into their account: list them, add
    // Apple, Google, an email address or a passkey (enrollPasskey), and
    // remove one. None of these signs in or changes the session. An
    // access token the server refuses (E_UNAUTHORIZED) is refreshed and
    // the request sent once more; other refusals are thrown as they are.

    // listSignInMethods returns the account's ways in, as GET
    // /v1/factors lists them: kind apple, google, passkey, password or
    // email (the account's address, with no factorId), and also totp
    // and recovery_email, which are not ways in on their own.
    public func listSignInMethods() async throws -> [SignInMethod] {
        let data = try await authorizedAuthRequest(method: "GET", path: "v1/factors", body: nil)
        let resp: SignInMethodsResponse = try decodeServer(data)
        return resp.methods.map {
            SignInMethod(
                createdAt: $0.createdAt, email: $0.email, factorId: $0.factorId,
                kind: $0.kind, lastUsedAt: $0.lastUsedAt, verified: $0.verified
            )
        }
    }

    // linkApple shows the Apple sheet and adds that Apple ID to the
    // signed-in account, returning the factor id. An Apple ID that
    // already signs in to another account throws .identityTaken: two
    // accounts are never merged. Cancelling the sheet throws
    // .appleSignInCancelled. Adding one the account already has changes
    // nothing.
    @discardableResult
    public func linkApple() async throws -> UUID {
        // Signed in first, so a signed-out person sees no Apple sheet.
        _ = try await getToken()
        let nonce = NonceGenerator.make()
        let apple = try await appleDriver.signIn(hashedNonce: nonce.hashed)
        let body = LinkAppleRequest(identityToken: apple.identityToken, nonce: nonce.raw)
        let data = try await authorizedAuthRequest(method: "POST", path: "v1/factors/apple", body: try encodeBody(body))
        let resp: LinkedFactorResponse = try decodeServer(data)
        return resp.factorId
    }

    // linkGoogle adds a Google account to the signed-in account, with an
    // ID token from Google's own SDK, as signInWithGoogle takes it: give
    // Google the `hashed` value of AuthClient.makeNonce() and pass its
    // `raw` value here. Returns the factor id. A Google account that
    // already signs in to another account throws .identityTaken.
    @discardableResult
    public func linkGoogle(idToken: String, nonce: String) async throws -> UUID {
        let body = LinkGoogleRequest(idToken: idToken, nonce: nonce)
        let data = try await authorizedAuthRequest(method: "POST", path: "v1/factors/google", body: try encodeBody(body))
        let resp: LinkedFactorResponse = try decodeServer(data)
        return resp.factorId
    }

    // addEmail asks to give an account without an address this one:
    // auth emails it a six-digit code (no link), which the person types
    // into confirmEmail(code:) on this account. An account with an
    // address throws .emailAlreadySet; asking too often throws
    // .rateLimited. Asking again for the same address sends a new code
    // and keeps the tries already spent.
    public func addEmail(_ email: String) async throws {
        let body = AddEmailRequest(email: email.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try await authorizedAuthRequest(method: "POST", path: "v1/factors/email", body: try encodeBody(body))
    }

    // confirmEmail finishes addEmail with the code from the email and
    // returns the address, now the account's and verified. Every failure
    // of the code throws .emailCodeInvalid (five tries, once, until it
    // expires); an address another account holds throws .identityTaken.
    // It never signs in: the session stays as it is.
    @discardableResult
    public func confirmEmail(code: String) async throws -> String {
        let body = ConfirmEmailRequest(code: code.filter { !$0.isWhitespace })
        let data = try await authorizedAuthRequest(method: "POST", path: "v1/factors/email/confirm", body: try encodeBody(body))
        let resp: ConfirmEmailResponse = try decodeServer(data)
        return resp.email
    }

    // removeSignInMethod removes one way in (Apple, Google, a passkey or
    // the password) by its factor id. Removing the last one throws
    // .lastSignInMethod and changes nothing; a verified address counts
    // as a way in only where the project offers email sign-in. Sessions
    // opened with the method stay until they end.
    public func removeSignInMethod(factorID: UUID) async throws {
        let path = "v1/factors/" + factorID.uuidString.lowercased()
        _ = try await authorizedAuthRequest(method: "DELETE", path: path, body: nil)
    }

    // storedPrincipalID is the account of the stored session, which
    // `session` may not have published yet (before restoreSession).
    internal func storedPrincipalID() async -> UUID? {
        await tokenStore.load()?.principalID
    }

    // authorizedAuthRequest sends a request to one of auth's routes for
    // the signed-in person and returns the 2xx body. A refused access
    // token (E_UNAUTHORIZED, E_AUTH_SESSION_UNCONFIRMED, a 401 with no
    // code) is refreshed and the request sent once more; only then,
    // since the server checks the token before it reads the body, so a
    // code's tries or an identity token in it have not been spent. A
    // rate limit the route takes before the token check (adding an
    // address) may have been: the first try counts against it.
    private func authorizedAuthRequest(method: String, path: String, body: Data?) async throws -> Data {
        var url = config.baseURL
        url.appendPathComponent(path)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AuthClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try config.applyProjectKey(to: &req)
        let token = try await getToken()
        do {
            return try await sendToAuth(req, token: token)
        } catch let err as AuthError where err.refusesTheToken {
            let renewed = try await refresh(rejected: token)
            return try await sendToAuth(req, token: renewed.accessToken)
        }
    }

    private func sendToAuth(_ request: URLRequest, token: String) async throws -> Data {
        let (data, http) = try await send(request, token: token)
        guard (200..<300).contains(http.statusCode) else {
            let problem = decodeProblemCode(data, contentType: http.value(forHTTPHeaderField: "Content-Type"))
            throw AuthErrorMapper.map(status: http.statusCode, code: problem)
        }
        return data
    }

    private func encodeBody<T: Encodable>(_ body: T) throws -> Data {
        do {
            return try JSONEncoder().encode(body)
        } catch {
            throw AuthError.decode(message: "encode body: \(error)")
        }
    }

    private func decodeServer<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try AuthClient.serverDecoder.decode(T.self, from: data)
        } catch {
            throw AuthError.decode(message: "\(error)")
        }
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
        mfaRecoveryCode: String? = nil,
        restore: Bool = false
    ) async throws {
        let req = PostSessionPasswordRequest(
            email: email,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            password: password,
            restore: restore ? true : nil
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
    //
    // For an account with an authenticator the first call throws
    // AuthError.mfaRequired and the link stays usable: ask for the code
    // and call again with the same token and `mfaCode` (or
    // `mfaRecoveryCode`).
    @discardableResult
    public func redeemMagicLink(
        token: String,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil
    ) async throws -> PostMagicLinkRedeemResponse {
        let req = PostMagicLinkRedeemRequest(
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            token: token
        )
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
        let req = EnrolTOTPRequest(accountName: accountName)
        return try await postJSON(
            path: "/v1/factors/totp/enrol",
            body: req,
            authToken: try await getToken()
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
        let req = FinishEnrolTOTPRequest(code: code, enrolmentToken: enrolmentToken)
        return try await postJSON(
            path: "/v1/factors/totp/enrol/finish",
            body: req,
            authToken: try await getToken()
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

    // getToken returns an access token for your own API, refreshing it
    // first when it expires within `refreshLeeway`. Throws
    // AuthError.noSession when signed out. A network error leaves the
    // person signed in; only an answer that the session is over (revoked,
    // expired, replayed, deleted) signs them out.
    public func getToken() async throws -> String {
        guard let snapshot = await tokenStore.load() else {
            throw AuthError.noSession
        }
        if isFresh(snapshot) {
            return snapshot.accessToken
        }
        return try await refresh(rejected: nil).accessToken
    }

    // authorizedData sends request with the current access token. If the
    // server answers 401, it refreshes once and sends the request again,
    // so a token revoked or expired early costs one retry, not an error.
    // That includes a resource server that could not confirm the session
    // (E_AUTH_SESSION_UNCONFIRMED). Any other status is returned as is: a
    // 503 E_AUTH_SESSION_CHECK_UNAVAILABLE is worth trying again later
    // and leaves the person signed in.
    public func authorizedData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let token = try await getToken()
        let first = try await send(request, token: token)
        guard first.1.statusCode == 401 else {
            return first
        }
        let renewed = try await refresh(rejected: token)
        return try await send(request, token: renewed.accessToken)
    }

    private func send(_ request: URLRequest, token: String) async throws -> (Data, HTTPURLResponse) {
        var req = request
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: req)
        } catch let urlError as URLError {
            throw AuthError.network(code: urlError.code.rawValue)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AuthError.unexpectedStatus(status: 0, code: nil)
        }
        return (data, http)
    }

    // deleteAccount deletes the signed-in person's account (DELETE
    // /v1/principal) and signs out on this device. Every session of the
    // account ends on the server in the same step. With a grace period
    // the result says until when signing in again can restore it.
    @discardableResult
    public func deleteAccount() async throws -> DeleteOwnPrincipalResponse {
        // A refused token refreshes and retries: the server checks the
        // token before it changes anything.
        let data = try await authorizedAuthRequest(method: "DELETE", path: "v1/principal", body: nil)
        // The account is deleted and every session of it has ended on
        // the server: from here nothing may report failure.
        setPendingApple(nil)
        do {
            try await tokenStore.clear()
        } catch {
            log.error("deleteAccount: clearing the keychain failed: \(String(describing: error), privacy: .public)")
        }
        await MainActor.run { self.session = nil }
        do {
            return try AuthClient.serverDecoder.decode(DeleteOwnPrincipalResponse.self, from: data)
        } catch {
            // The account is deleted; whether it can still be restored is
            // unknown, so the result does not claim it is gone for good.
            log.error("deleteAccount: could not read the answer: \(String(describing: error), privacy: .public)")
            return DeleteOwnPrincipalResponse(deletedAt: clock(), removed: false)
        }
    }

    // serverDecoder reads the server's RFC 3339 times, with or without
    // fractional seconds (Go writes them when they are not zero).
    internal static let serverDecoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = withFraction.date(from: raw) ?? ISO8601DateFormatter().date(from: raw) {
                return d
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an RFC 3339 time: \(raw)"))
        }
        return dec
    }()

    private func isFresh(_ snapshot: TokenSnapshot) -> Bool {
        snapshot.accessExpiresAt.timeIntervalSince(clock()) > config.leeway(for: snapshot.accessToken)
    }

    // refresh runs one refresh at a time. Inside, it reads the stored
    // session again: if another caller refreshed meanwhile, that session
    // is used and nothing is sent. Sending the old refresh token instead
    // would look like theft to the server and end the session.
    // `rejected` is an access token the server refused; a stored session
    // still holding it is refreshed even if it looks fresh.
    private func refresh(rejected: String?) async throws -> TokenSnapshot {
        try await refreshActor.perform { [self] in
            guard let current = await self.tokenStore.load() else {
                throw AuthError.noSession
            }
            if self.isFresh(current) && current.accessToken != rejected {
                return current
            }
            return try await self.performRefresh(using: current.refreshToken)
        }
    }

    // signOut ends the session on the server and forgets it here. An
    // access token that has expired is refreshed first, since the
    // server takes the revocation only from a signed-in caller; a
    // revocation the server refuses as unauthorised is tried once more
    // after a refresh. Whatever the server answers, or if it cannot be
    // reached, the session is forgotten on this device.
    public func signOut() async throws {
        setPendingApple(nil)
        if await tokenStore.load() != nil {
            do {
                try await revokeOnServer()
            } catch {
                log.notice("signOut: revoke call failed; proceeding with local clear: \(String(describing: error), privacy: .public)")
            }
        }
        try await tokenStore.clear()
        await MainActor.run {
            self.session = nil
        }
    }

    // revokeOnServer revokes the stored session by its refresh token.
    private func revokeOnServer() async throws {
        // A fresh access token; the refresh, when one is needed, also
        // turns the refresh token over, so the stored one is read after.
        let access = try await getToken()
        guard let snapshot = await tokenStore.load(), !snapshot.refreshToken.isEmpty else {
            return
        }
        do {
            try await postRevoke(refreshToken: snapshot.refreshToken, access: access)
        } catch AuthError.unauthorized, AuthError.sessionUnconfirmed {
            let renewed = try await refresh(rejected: access)
            try await postRevoke(refreshToken: renewed.refreshToken, access: renewed.accessToken)
        }
    }

    private func postRevoke(refreshToken: String, access: String) async throws {
        let _: PostSessionRevokeResponse = try await postJSON(
            path: "/v1/sessions/revoke",
            body: PostSessionRevokeRequest(refreshToken: refreshToken),
            authToken: access
        )
    }

    public func restoreSession() async throws {
        guard let snapshot = await tokenStore.load() else {
            await MainActor.run { self.session = nil }
            return
        }
        let resolved: TokenSnapshot
        if isFresh(snapshot) {
            resolved = snapshot
        } else {
            do {
                resolved = try await refresh(rejected: nil)
            } catch AuthError.noSession {
                // Signed out meanwhile.
                await MainActor.run { self.session = nil }
                return
            } catch let err as AuthError where !err.endsSession {
                // Offline, or the server is struggling: the person stays
                // signed in, and the next getToken() refreshes.
                log.notice("restoreSession: refresh failed, keeping the session: \(String(describing: err), privacy: .public)")
                await publishSession(from: snapshot)
                throw err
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
        } catch let err as AuthError where err.endsSession {
            // The server says this session is over. Clear it, unless
            // another client on the same keychain (an app extension)
            // saved a different session meanwhile. Network errors and
            // 5xx do not land here.
            if await tokenStore.load()?.refreshToken == refreshToken {
                try? await tokenStore.clear()
                await MainActor.run { self.session = nil }
            }
            throw err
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
        request.setValue(AuthClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try config.applyProjectKey(to: &request)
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
        request.setValue(AuthClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try config.applyProjectKey(to: &request)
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
