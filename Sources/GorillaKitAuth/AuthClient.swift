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
    private let webDriver: WebSignInDriver
    private let tokenStore: TokenStore
    private let refreshActor: RefreshActor
    private let moments = SignInMoments()
    // shownRevision is the revision of the store `session` shows.
    @MainActor private var shownRevision = 0
    // kept is a sign-in whose window closed by itself; see keep(_:).
    @MainActor private var kept: AuthScreenViewModel?
    @MainActor private var keptExpiry: Task<Void, Never>?
    // openedBy is the window's sign-in that opened `session`; nil for one
    // opened by the app's own call, or found in the keychain.
    @MainActor private var openedBy: SignInAttempt?
    // keptLifetime is how long it waits for the person: as long as the
    // longest-lived ticket such a step can hold, the terms step's.
    @MainActor internal var keptLifetime: Duration = .seconds(15 * 60)
    private let clock: @Sendable () -> Date
    private let log = Logger(subsystem: AuthClient.logSubsystem, category: "auth")

    // The Apple credential of a sign-in the server answered with
    // E_AUTH_MFA_REQUIRED, kept so completeSignInWithApple can send it
    // again with the code instead of showing the Apple sheet twice.
    private let pendingAppleLock = NSLock()
    private var pendingApple: PendingApple?

    struct PendingApple: Equatable {
        let identityToken: String
        let nonce: String
        var restore: Bool
        let code: String?
        var termsAgreed: String?
        var createAccount: Bool?
    }

    // The newest answer of signInOptions, so a sign-in window opened
    // again draws at once.
    private let optionsLock = NSLock()
    private var lastSignInOptions: SignInOptionsResponse?
    private var lastSignInLook: SignInLook?

    // termsAgreedHeader names the request header that says the person
    // agreed to the project's terms before signing up; its value is
    // the version agreed to.
    public static let termsAgreedHeader = "Gk-Terms-Agreed"

    // Public init — wires the production Apple driver and a default
    // URLSession with caching disabled (the SDK does not cache HTTP
    // responses; the keychain is the only durable store).
    public convenience init(config: AuthConfig) {
        let session = URLSession(configuration: AuthClient.makeDefaultConfiguration())
        let appleDriver: AppleSignInDriver
        let passkeyDriver: PasskeyDriver
        let webDriver: WebSignInDriver
        #if canImport(AuthenticationServices) && (os(iOS) || os(macOS))
        appleDriver = ProductionAppleSignInDriver(serviceID: config.appleServiceID)
        passkeyDriver = ProductionPasskeyDriver()
        webDriver = ProductionWebSignInDriver()
        #else
        appleDriver = UnsupportedAppleSignInDriver()
        passkeyDriver = UnsupportedPasskeyDriver()
        webDriver = UnsupportedWebSignInDriver()
        #endif
        self.init(
            config: config,
            urlSession: session,
            appleDriver: appleDriver,
            passkeyDriver: passkeyDriver,
            webDriver: webDriver,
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
        webDriver: WebSignInDriver = UnsupportedWebSignInDriver(),
        keychain: KeychainStorage,
        sharedKeychain: KeychainStorage? = nil,
        clock: @escaping @Sendable () -> Date
    ) {
        self.config = config
        self.urlSession = urlSession
        self.appleDriver = appleDriver
        self.passkeyDriver = passkeyDriver
        self.webDriver = webDriver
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
    // such an account throws AuthError.principalDeletionPending; the
    // Apple credential is kept, so completeSignInWithApple(restore:
    // true) restores without a second Apple sheet.
    //
    // termsAgreed is the version of the project's terms the person
    // ticked before signing up (see signInOptions); with the current
    // version the sign-in records it and no terms step follows. In a
    // project with terms a sign-in without it, by a person who has not
    // agreed, throws AuthError.termsRequired: show the terms and call
    // agreeToTerms(ticket:version:). Every sign-in method takes it.
    //
    // createAccount: false asks first: an Apple account nobody signed up
    // with throws .identityHasNoAccount and makes nothing; finish with
    // completeSignInWithApple(createAccount: true). Left out, the account
    // is made at once.
    public func signInWithApple(
        restore: Bool = false, termsAgreed: String? = nil, createAccount: Bool? = nil
    ) async throws {
        // Apple gets the hash; the server gets the raw nonce and
        // checks it against the hash inside the identity token.
        // A new sign-in replaces one still waiting for its code.
        let began = moments.next()
        setPendingApple(nil)
        let nonce = NonceGenerator.make()
        let appleResult = try await appleDriver.signIn(hashedNonce: nonce.hashed)
        // Signed out while the sheet was up.
        if moments.hasEnded(began) { throw CancellationError() }
        try await postAppleSignIn(
            began: began,
            identityToken: appleResult.identityToken,
            nonce: nonce.raw,
            restore: restore,
            authorizationCode: appleResult.authorizationCode,
            mfaCode: nil,
            mfaRecoveryCode: nil,
            termsAgreed: termsAgreed,
            createAccount: createAccount
        )
    }

    // completeSignInWithApple finishes an Apple sign-in that threw
    // AuthError.mfaRequired, sending the same Apple credential again
    // with the authenticator code (or a recovery code). A wrong code
    // throws AuthError.mfaInvalid and keeps the credential for another
    // try. Throws AuthError.malformedRequest when no Apple sign-in is
    // waiting for a code.
    //
    // It also finishes one that threw AuthError.principalDeletionPending:
    // pass restore: true to take the deletion back. And one that threw
    // .identityHasNoAccount: pass createAccount: true to make the account,
    // with the version of the terms the person was shown, if any.
    public func completeSignInWithApple(
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil,
        restore: Bool? = nil,
        createAccount: Bool? = nil,
        termsAgreed: String? = nil
    ) async throws {
        let began = moments.next()
        guard var pending = takePendingApple() else {
            throw AuthError.malformedRequest
        }
        if let restore {
            pending.restore = restore
        }
        if let createAccount { pending.createAccount = createAccount }
        if let termsAgreed { pending.termsAgreed = termsAgreed }
        do {
            try await postAppleSignIn(
                began: began,
                identityToken: pending.identityToken,
                nonce: pending.nonce,
                restore: pending.restore,
                authorizationCode: pending.code,
                mfaCode: mfaCode,
                mfaRecoveryCode: mfaRecoveryCode,
                termsAgreed: pending.termsAgreed,
                createAccount: pending.createAccount
            )
        } catch let err as AuthError {
            // A lost connection, a rate limit or a server error leaves
            // the sign-in waiting, so the person can try again without
            // the Apple sheet. A refusal of the credential itself, or
            // the terms step (which has its ticket), does not.
            switch err {
            case .network, .rateLimited, .unexpectedStatus:
                if !moments.hasEnded(began) { setPendingApple(pending) }
            default:
                break
            }
            throw err
        }
    }

    // takePendingApple and setPendingApple: the window holds an Apple
    // sign-in that has no account while the person signs in another way.
    func takePendingApple() -> PendingApple? {
        pendingAppleLock.lock()
        defer { pendingAppleLock.unlock() }
        let p = pendingApple
        pendingApple = nil
        return p
    }

    func setPendingApple(_ p: PendingApple?) {
        pendingAppleLock.lock()
        defer { pendingAppleLock.unlock() }
        pendingApple = p
    }

    private func postAppleSignIn(
        began: Int,
        identityToken: String,
        nonce: String,
        restore: Bool,
        authorizationCode: String?,
        mfaCode: String?,
        mfaRecoveryCode: String?,
        termsAgreed: String?,
        createAccount: Bool?
    ) async throws {
        let req = PostSessionAppleRequest(
            authorizationCode: authorizationCode,
            createAccount: createAccount,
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
                authToken: nil,
                headers: AuthClient.termsHeaders(termsAgreed)
            )
        } catch let err as AuthError
            where err == .mfaRequired || err == .mfaInvalid || err == .principalDeletionPending
            || err.isIdentityWithoutAccount {
            // The code is spent only once the server signs in, so the
            // retry with the authenticator code, or with restore, sends
            // it again.
            if moments.hasEnded(began) { throw CancellationError() }
            setPendingApple(PendingApple(
                identityToken: identityToken, nonce: nonce, restore: restore,
                code: authorizationCode, termsAgreed: termsAgreed, createAccount: createAccount))
            throw err
        }
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began)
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
        mfaRecoveryCode: String? = nil,
        termsAgreed: String? = nil,
        createAccount: Bool? = nil
    ) async throws {
        let req = PostSessionGoogleRequest(
            createAccount: createAccount,
            idToken: idToken,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            nonce: nonce,
            restore: restore ? true : nil
        )
        let began = moments.next()
        let resp: PostSessionGoogleResponse = try await postJSON(
            path: "/v1/sessions/google",
            body: req,
            authToken: nil,
            headers: AuthClient.termsHeaders(termsAgreed)
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began
        )
    }

    // MARK: - GitHub, X, Claude and ChatGPT

    // authorizeWithProvider takes the person to the provider's page, in
    // the system's web sign-in sheet, and returns what they came back
    // with. Give it to signInWithProvider(_:). It needs
    // AuthConfig.signInReturnURL.
    //
    // Closing the sheet, or saying no on the page, throws
    // .providerSignInCancelled; anything else that goes wrong there
    // .providerSignInFailed. Cancelling the task takes the sheet away.
    // So does the window (or the view controller) under it going away.
    // To add a provider to the signed-in account use linkProvider(_:);
    // purpose .link needs a session, and throws .noSession without one.
    //
    // window is the window the person asked in, for an app that may
    // have several on screen (an iPad's side by side): the sheet comes
    // up in it. Without it the SDK takes the app's active window.
    public func authorizeWithProvider(
        _ provider: SignInProvider, purpose: ProviderPurpose = .signIn, window: ProviderSignInWindow? = nil
    ) async throws -> ProviderCredential {
        try await authorizeWithProvider(provider, purpose: purpose, place: WindowPlace(window))
    }

    internal func authorizeWithProvider(
        _ provider: SignInProvider, purpose: ProviderPurpose, place: WindowPlace
    ) async throws -> ProviderCredential {
        guard let callback = config.providerCallback else {
            throw AuthError.providerSignInFailed(
                provider, message: "AuthConfig.signInReturnURL is not an address in the app's own scheme")
        }
        let began = moments.next()
        await place.stand()
        let (verifier, challenge) = ProviderVerifier.make()
        let started: ProviderStartResponse
        do {
            let path = "/v1/sign_in_providers/\(provider.rawValue)/start"
            let body = ProviderStartRequest(
                codeChallenge: challenge, purpose: purpose.rawValue, returnTo: callback.url.absoluteString)
            switch purpose {
            case .signIn:
                started = try await postJSON(path: path, body: body, authToken: nil)
            case .link:
                // The attempt belongs to the signed-in account.
                started = try decodeServer(try await authorizedAuthRequest(
                    method: "POST", path: String(path.dropFirst()), body: try encodeBody(body)))
            }
        } catch {
            // A cancelled request reads as a network failure.
            if Task.isCancelled { throw AuthError.providerSignInCancelled(provider) }
            throw error
        }
        // The system's sheet stops the app on any other kind of address.
        guard let page = URL(string: started.authorizeUrl), let host = page.host, !host.isEmpty,
              page.scheme?.lowercased() == "https"
                || (page.scheme?.lowercased() == "http" && AuthConfig.isLoopback(host)) else {
            throw AuthError.providerSignInFailed(provider, message: "the provider's address is not https")
        }
        let back: URL
        do {
            back = try await webDriver.authorize(url: page, callbackScheme: callback.scheme, place: place)
        } catch is CancellationError {
            throw AuthError.providerSignInCancelled(provider)
        } catch {
            throw AuthError.providerSignInFailed(provider, message: "\(error)")
        }
        // Signed out while the page was up: that ends the sign-in.
        if purpose == .signIn, moments.hasEnded(began) {
            throw AuthError.providerSignInCancelled(provider)
        }
        switch ProviderReturn.read(back, expecting: callback.url, provider: provider) {
        case .ticket(let ticket):
            return ProviderCredential(provider: provider, ticket: ticket, verifier: verifier)
        case .cancelled:
            throw AuthError.providerSignInCancelled(provider)
        case .failed(let why):
            throw AuthError.providerSignInFailed(provider, message: why)
        }
    }

    // signInWithProvider signs in with what authorizeWithProvider
    // returned, making the account on the first sign-in. For an account
    // with an authenticator it throws AuthError.mfaRequired, and for a
    // deleted one that can come back .principalDeletionPending: call
    // again with the same credential and `mfaCode` or `restore: true`.
    // A credential that is used or older than ten minutes throws
    // .providerTicketInvalid. An account is never joined to another on
    // a matching email address.
    public func signInWithProvider(
        _ credential: ProviderCredential,
        restore: Bool = false,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil,
        termsAgreed: String? = nil,
        createAccount: Bool? = nil
    ) async throws {
        let began = moments.next()
        let resp: PostSessionProviderResponse = try await postJSON(
            path: "/v1/sessions/provider",
            body: PostSessionProviderRequest(
                createAccount: createAccount,
                mfaCode: mfaCode, mfaRecoveryCode: mfaRecoveryCode, restore: restore ? true : nil,
                ticket: credential.ticket, verifier: credential.verifier),
            authToken: nil,
            headers: AuthClient.termsHeaders(termsAgreed)
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began
        )
    }

    // signUpWithPasskey creates an account whose only way in is a new
    // passkey and signs in to it. `name` is what the passkey is listed
    // under in the person's passwords (an email address or a name); it
    // is not stored as the account's address.
    public func signUpWithPasskey(name: String = "", termsAgreed: String? = nil) async throws {
        let began = moments.next()
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey(),
            sessionHeaders: AuthClient.termsHeaders(termsAgreed),
            afterSheet: { [moments] in
                if moments.hasEnded(began) { throw CancellationError() }
            }
        )
        let resp = try await client.signUp(name: name)
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began
        )
    }

    // signInWithEmailCode redeems the six-digit code from a sign-in or
    // sign-up email (see requestMagicLink). A code works once,
    // for five tries, until its link expires; only the newest email's
    // works. A code that is wrong, used, expired or out of tries throws
    // AuthError.emailCodeInvalid. Returns true when the code made the
    // account (a sign-up email's).
    //
    // For an account with an authenticator it throws
    // AuthError.mfaRequired (the try is given back): call again with the
    // same code and `mfaCode`.
    //
    // The code of a sign-in email whose address has no account throws
    // AuthError.noAccount: ask the person, then call again with the
    // same code and `createAccount: true`, which makes the account as a
    // sign-up email's code does.
    @discardableResult
    public func signInWithEmailCode(
        email: String,
        code: String,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil,
        termsAgreed: String? = nil,
        createAccount: Bool = false
    ) async throws -> Bool {
        let req = PostSessionEmailCodeRequest(
            code: code.filter { !$0.isWhitespace },
            createAccount: createAccount ? true : nil,
            email: email,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode
        )
        let began = moments.next()
        let resp: PostSessionEmailCodeResponse = try await postJSON(
            path: "/v1/sessions/email_code",
            body: req,
            authToken: nil,
            headers: AuthClient.termsHeaders(termsAgreed)
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began
        )
        return resp.created ?? false
    }

    // saveSession keeps the session a sign-in opened and publishes it.
    // began is when the sign-in was called: when someone signed out
    // after that, or the window it was made in has been let go (see
    // SignInAttempt), the late answer must not sign them in again. It is
    // then not kept, the session is ended on the server (if it can be
    // reached), and the sign-in throws CancellationError.
    private func saveSession(
        accessToken: String, refreshToken: String, expiresIn: Int, principalID: UUID, began: Int
    ) async throws {
        let now = clock()
        let snapshot = TokenSnapshot(
            accessToken: accessToken,
            accessExpiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
            refreshToken: refreshToken,
            principalID: principalID,
            scopes: ["user"]
        )
        let attempt = SignInAttempt.current
        func refuse() -> CancellationError {
            Task { try? await self.postRevoke(refreshToken: refreshToken, access: accessToken) }
            return CancellationError()
        }
        if await attempt?.isDropped == true { throw refuse() }
        guard let saved = try await tokenStore.save(snapshot, began: began, in: moments) else { throw refuse() }
        guard await opened(snapshot, revision: saved.revision, by: attempt) else {
            // Let go while it was being saved.
            if let revision = await tokenStore.undo(snapshot, to: saved.earlier) {
                await publish(saved.earlier.snapshot, revision: revision)
            }
            throw refuse()
        }
        // Signed out as it was saved: the sign-out has ended it.
        if moments.hasEnded(began) { throw CancellationError() }
    }

    // signInWithPasskey runs the discoverable WebAuthn assertion + a
    // /v1/sessions/webauthn round-trip, then publishes a Session via
    // the same path as signInWithApple. Throws AuthError variants on
    // ceremony failure / server rejection.
    //
    // For an account with an authenticator it throws
    // AuthError.mfaRequired: ask for the code and call again with
    // `mfaCode` (or `mfaRecoveryCode`). A passkey's answer works once,
    // so the system asks for the passkey again.
    //
    // `thisDeviceOnly` asks for the passkeys this device holds: where it
    // has none, .passkeyCancelled is thrown and nothing shows. Without
    // it the system then shows a QR code for another device to scan.
    public func signInWithPasskey(
        mfaCode: String? = nil, mfaRecoveryCode: String? = nil, termsAgreed: String? = nil,
        thisDeviceOnly: Bool = false
    ) async throws {
        try await signInWithPasskey(
            mfaCode: mfaCode, mfaRecoveryCode: mfaRecoveryCode, termsAgreed: termsAgreed,
            thisDeviceOnly: thisDeviceOnly, answered: { _ in })
    }

    // `answered` is told, before auth is, whether the passkey came from
    // another device.
    internal func signInWithPasskey(
        mfaCode: String? = nil, mfaRecoveryCode: String? = nil, termsAgreed: String? = nil,
        thisDeviceOnly: Bool, answered: @escaping @MainActor @Sendable (_ fromAnotherDevice: Bool) -> Void
    ) async throws {
        let began = moments.next()
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey(),
            sessionHeaders: AuthClient.termsHeaders(termsAgreed),
            afterSheet: { [moments] in
                if moments.hasEnded(began) { throw CancellationError() }
            }
        )
        let resp = try await client.signIn(
            mfaCode: mfaCode, mfaRecoveryCode: mfaRecoveryCode, thisDeviceOnly: thisDeviceOnly,
            answered: answered)
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began)
    }

    // enrollPasskey adds a new passkey to the signed-in account, as a way
    // to sign in, and returns its factor id. `displayName` is what the
    // person's passwords list it under (their email address or name). A
    // passkey already registered throws .passkeyAlreadyRegistered. An
    // access token the server refuses is refreshed and sent once more.
    @discardableResult
    public func enrollPasskey(displayName: String) async throws -> UUID {
        let held = try await currentSession()
        let client = PasskeyClient(
            baseURL: config.baseURL,
            urlSession: urlSession,
            driver: passkeyDriver,
            rpID: config.webAuthnRPID,
            projectKey: try config.projectKey()
        )
        return try await client.register(authToken: held.accessToken, displayName: displayName) { [self] _ in
            try await self.renewed(after: held).accessToken
        }
    }

    // MARK: - Sign-in methods
    //
    // The signed-in person's ways into their account: list them, add
    // Apple, Google, GitHub, X, Claude, ChatGPT, an email address or a
    // passkey (enrollPasskey), and
    // remove one. None of these signs in or changes the session. An
    // access token the server refuses (E_UNAUTHORIZED) is refreshed and
    // the request sent once more; other refusals are thrown as they are.

    // listSignInMethods returns the account's ways in, as GET
    // /v1/factors lists them: kind apple, google, github, x, claude, chatgpt, passkey, password or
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
        return try await linkApple(identityToken: apple.identityToken, nonce: nonce.raw)
    }

    // linkApple with a token Apple already gave.
    func linkApple(identityToken: String, nonce: String) async throws -> UUID {
        let body = LinkAppleRequest(identityToken: identityToken, nonce: nonce)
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

    // linkProvider takes the person to the provider's page and adds that
    // GitHub, X, Claude or ChatGPT account to the signed-in account,
    // returning the factor id. One that already signs in to another
    // account throws .identityTaken. Closing the page throws
    // .providerSignInCancelled. window: see authorizeWithProvider.
    @discardableResult
    public func linkProvider(_ provider: SignInProvider, window: ProviderSignInWindow? = nil) async throws -> UUID {
        try await linkProvider(provider, place: WindowPlace(window))
    }

    @discardableResult
    internal func linkProvider(_ provider: SignInProvider, place: WindowPlace) async throws -> UUID {
        let credential = try await authorizeWithProvider(provider, purpose: .link, place: place)
        let body = LinkProviderRequest(ticket: credential.ticket, verifier: credential.verifier)
        let data = try await authorizedAuthRequest(method: "POST", path: "v1/factors/provider", body: try encodeBody(body))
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

    // MARK: - Connecting an agent
    //
    // A person lets an AI agent into their account with the code the
    // agent shows them. These are the person's side of it, with their
    // own session; the sign-in window uses them (the Agent row), and
    // an app may draw its own screens with them. A project that does
    // not connect agents throws .agentsUnavailable from each.

    // lookUpAgentRequest reads what the agent that shows userCode asks
    // for (POST /v1/agent/device/request), to show the person before
    // they answer. The code is read whatever its case, spaces and
    // dash. A code that is wrong, used, expired or another project's
    // throws .agentUserCodeInvalid; too many tries throw .rateLimited.
    // What it returns is the agent's own claim about itself.
    public func lookUpAgentRequest(userCode: String) async throws -> DeviceRequestView {
        let code = try AuthClient.wholeAgentCode(userCode)
        let data = try await agentRequest(
            method: "POST", path: "v1/agent/device/request",
            body: try encodeBody(DeviceLookupRequest(userCode: code)))
        return try decodeServer(data)
    }

    // answerAgentRequest records the person's answer (POST
    // /v1/agent/device/approve): status is "approved" or "denied".
    // Call it with allow: true only when the person pressed Allow on a
    // screen that showed them lookUpAgentRequest's answer. Allowing
    // throws .agentSecondFactorNeeded for a session opened without the
    // account's authenticator code and .agentTermsNotAgreed until the
    // person agrees to the current terms (acceptTerms); denying needs
    // neither.
    //
    // tools, when given with allow: true, are the patterns the person
    // left ticked: the agent gets those and no others. It must hold
    // every pattern the request marks required. Nil allows everything
    // the agent asked for.
    @discardableResult
    public func answerAgentRequest(
        userCode: String, allow: Bool, tools: [String]? = nil
    ) async throws -> DeviceApproveResponse {
        let code = try AuthClient.wholeAgentCode(userCode)
        // `tools` goes only with an Allow, and is left out when nil.
        let body = try encodeBody(DeviceApproveRequest(allow: allow, tools: allow ? tools : nil, userCode: code))
        let data = try await agentRequest(method: "POST", path: "v1/agent/device/approve", body: body)
        return try decodeServer(data)
    }

    // lookUpAgentRequestWithRequired is lookUpAgentRequest with which
    // of the tools the agent cannot work without, read from the
    // answer's own bytes (`"required": true` on a tool; absent is
    // false). The set is nil when that cannot be read (a `required`
    // that is not true or false): the window then lets nothing be
    // turned off, since an answer that leaves a required tool out is
    // refused.
    internal func lookUpAgentRequestWithRequired(userCode: String) async throws -> (DeviceRequestView, Set<String>?) {
        let code = try AuthClient.wholeAgentCode(userCode)
        let data = try await agentRequest(
            method: "POST", path: "v1/agent/device/request",
            body: try encodeBody(DeviceLookupRequest(userCode: code)))
        do {
            let view: DeviceRequestView = try decodeServer(data)
            return (view, Set(view.tools.filter { $0.required == true }.map(\.pattern)))
        } catch {
            // A `required` that is not true or false must not cost the
            // person the approval: the request is read without the
            // marks, and nothing can be turned off.
            guard let without = AuthClient.droppingUnreadableRequired(from: data),
                  let view: DeviceRequestView = try? decodeServer(without) else { throw error }
            return (view, nil)
        }
    }

    // droppingUnreadableRequired is the lookup's answer without the
    // `required` of any tool where it is not true or false; nil when
    // there is none to drop (the answer is unreadable for another
    // reason).
    internal static func droppingUnreadableRequired(from data: Data) -> Data? {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var tools = object["tools"] as? [Any] else { return nil }
        var dropped = false
        for (index, item) in tools.enumerated() {
            guard var tool = item as? [String: Any], let value = tool["required"] else { continue }
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { continue }
            tool["required"] = nil
            tools[index] = tool
            dropped = true
        }
        guard dropped else { return nil }
        object["tools"] = tools
        return try? JSONSerialization.data(withJSONObject: object)
    }

    // droppingLook is the sign-in options without their `look`.
    internal static func droppingLook(from data: Data) -> Data? {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["look"] != nil else { return nil }
        object["look"] = nil
        return try? JSONSerialization.data(withJSONObject: object)
    }

    // connectedAgents lists the agents the signed-in person has
    // connected (GET /v1/agent/grants).
    public func connectedAgents() async throws -> [ConnectedAgent] {
        let data = try await agentRequest(method: "GET", path: "v1/agent/grants", body: nil)
        let resp: ConnectedAgentsResponse = try decodeServer(data)
        return resp.grants.map { grant in
            ConnectedAgent(
                agentId: grant.agentId, agentVersion: grant.agentVersion, grantedAt: grant.grantedAt,
                id: grant.id, name: grant.name,
                tools: grant.tools.map { ConnectedAgentToolsItem(label: $0.label, pattern: $0.pattern) })
        }
    }

    // removeConnectedAgent removes one of them by its id (DELETE
    // /v1/agent/grants/{id}): its token stops working at once. An id
    // that is not this person's throws .agentGrantNotFound.
    @discardableResult
    public func removeConnectedAgent(id: String) async throws -> GrantRemovedResponse {
        guard let uuid = UUID(uuidString: id) else { throw AuthError.agentGrantNotFound }
        let data = try await agentRequest(
            method: "DELETE", path: "v1/agent/grants/" + uuid.uuidString.lowercased(), body: nil)
        return try decodeServer(data)
    }

    // MARK: - Signing a computer in with its QR code
    //
    // A computer shows a QR code, and the person scans it with the app
    // on the phone they are signed in on. These are the phone's side of
    // it; gkComputerSignIn is the ready-made screen (iPhone and iPad).
    // A project with qr_sign_in off throws .qrSignInUnavailable.

    // qrSignInCode is the code in what a scanner read, or nil where that
    // is not an address to sign a computer in with. Take only what the
    // app's own camera read: a link someone sent could sign them in.
    public static func qrSignInCode(scanned text: String) -> String? {
        guard let link = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              link.scheme?.lowercased() == "https" || link.scheme?.lowercased() == "http",
              link.path.hasSuffix("/ui/qr"),
              let code = link.fragment, (16...128).contains(code.utf8.count),
              code.utf8.allSatisfy({ byte in
                  switch byte {
                  case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                       UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                      return true
                  default:
                      return false
                  }
              }) else { return nil }
        return code
    }

    // lookUpQRSignIn says which computer asks (POST
    // /v1/qr_sign_in/request), to show the person before they answer.
    // The first to ask holds the code; for anyone else, and for one that
    // is used or expired, it throws .qrCodeInvalid. What it says of the
    // computer is what its browser sent: it proves nothing.
    public func lookUpQRSignIn(code: String) async throws -> QRSignInView {
        let data = try await qrRequest(
            path: "v1/qr_sign_in/request", body: try encodeBody(PostQRSignInRequestRequest(code: code)))
        return try decodeServer(data)
    }

    // answerQRSignIn records the person's answer (POST
    // /v1/qr_sign_in/approve): allow true signs the computer in to their
    // account. Call it only for a person who saw lookUpQRSignIn's answer
    // and pressed a button; ask for Face ID or the passcode first.
    // Allowing throws .qrSecondFactorNeeded for a session opened without
    // the account's authenticator code and .qrTermsNotAgreed until the
    // person agrees to the current terms; denying needs neither.
    public func answerQRSignIn(code: String, allow: Bool) async throws {
        _ = try await qrRequest(
            path: "v1/qr_sign_in/approve", body: try encodeBody(PostQRSignInApproveRequest(allow: allow, code: code)))
    }

    private func qrRequest(path: String, body: Data) async throws -> Data {
        do {
            return try await authorizedAuthRequest(method: "POST", path: path, body: body)
        } catch AuthError.unexpectedStatus(status: 404, code: nil) {
            throw AuthError.qrSignInUnavailable
        }
    }

    // wholeAgentCode is the eight letters of a typed code. A code that
    // is not eight letters is refused here: the server would say the
    // same, and count the try.
    private static func wholeAgentCode(_ typed: String) throws -> String {
        let code = AgentUserCode(typed)
        guard code.isComplete else { throw AuthError.agentUserCodeInvalid }
        return code.letters
    }

    // agentRequest is authorizedAuthRequest for the agent routes. A
    // project with agents off answers them 404 with no problem code.
    private func agentRequest(method: String, path: String, body: Data?) async throws -> Data {
        do {
            return try await authorizedAuthRequest(method: method, path: path, body: body)
        } catch AuthError.unexpectedStatus(status: 404, code: nil) {
            throw AuthError.agentsUnavailable
        }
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
        try await authorizedAuthRequest(as: currentSession(), method: method, path: path, body: body)
    }

    private func authorizedAuthRequest(
        as held: TokenSnapshot, method: String, path: String, body: Data?
    ) async throws -> Data {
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
        do {
            return try await sendToAuth(req, token: held.accessToken)
        } catch let err as AuthError where err.refusesTheToken {
            let renewed = try await renewed(after: held)
            return try await sendToAuth(req, token: renewed.accessToken)
        }
    }

    private func sendToAuth(_ request: URLRequest, token: String) async throws -> Data {
        let (data, http) = try await send(request, token: token)
        guard (200..<300).contains(http.statusCode) else {
            throw AuthClient.refusal(http, data)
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
        restore: Bool = false,
        termsAgreed: String? = nil
    ) async throws {
        let req = PostSessionPasswordRequest(
            email: email,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            password: password,
            restore: restore ? true : nil
        )
        let began = moments.next()
        let resp: PostSessionPasswordResponse = try await postJSON(
            path: "/v1/sessions/password",
            body: req,
            authToken: nil,
            headers: AuthClient.termsHeaders(termsAgreed)
        )
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began)
    }

    // requestMagicLink hits POST /v1/sessions/magic_link/request. Always
    // succeeds (server returns 202 even for unknown emails per the
    // no-enumeration rule). `kind` is one of "signin", "signup",
    // "email_verify", "password_reset"; `redirectTo` is forwarded into
    // the issued link's `redirect_to` claim. `codeOnly` asks for a sign-in
    // or sign-up email with its code and no link: the link opens a browser
    // and signs in there, not in the app. AuthScreen asks so, unless
    // AuthConfig.opensEmailLinks is set.
    //
    // Returns the mail service of the address's domain, to say where it
    // puts an email that is not in the inbox: "icloud", "gmail", or nil
    // for any other and when the server did not say.
    @discardableResult
    public func requestMagicLink(
        email: String,
        kind: String = "signin",
        redirectTo: String? = nil,
        codeOnly: Bool = false
    ) async throws -> String? {
        let req = PostMagicLinkRequest(
            codeOnly: codeOnly ? true : nil, email: email, kind: kind, redirectTo: redirectTo)
        let data = try await postJSONIgnoringResponse(
            path: "/v1/sessions/magic_link/request",
            body: req,
            authToken: nil
        )
        // An older server sends no body.
        return (try? JSONDecoder().decode(PostMagicLinkResponse.self, from: data))?.mailService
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
    //
    // A sign-in link whose address has no account throws
    // AuthError.noAccount and stays usable: ask the person, then call
    // again with the same token and `createAccount: true`.
    @discardableResult
    public func redeemMagicLink(
        token: String,
        mfaCode: String? = nil,
        mfaRecoveryCode: String? = nil,
        termsAgreed: String? = nil,
        createAccount: Bool = false
    ) async throws -> PostMagicLinkRedeemResponse {
        let req = PostMagicLinkRedeemRequest(
            createAccount: createAccount ? true : nil,
            mfaCode: mfaCode,
            mfaRecoveryCode: mfaRecoveryCode,
            token: token
        )
        let began = moments.next()
        let resp: PostMagicLinkRedeemResponse = try await postJSON(
            path: "/v1/sessions/magic_link/redeem",
            body: req,
            authToken: nil,
            headers: AuthClient.termsHeaders(termsAgreed)
        )
        if let accessToken = resp.accessToken,
           let refreshToken = resp.refreshToken,
           let expiresIn = resp.expiresIn,
           let principalId = resp.principalId {
            try await saveSession(
                accessToken: accessToken, refreshToken: refreshToken,
                expiresIn: expiresIn, principalID: principalId, began: began)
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

    // MARK: - Sign-in options and terms

    // signInOptions asks auth what a sign-in window should show for
    // the project (GET /v1/sign_in_options, no session needed): the
    // ways to sign in that work right now, the Google client ids, and
    // the project's terms of use, if it has any.
    @discardableResult
    public func signInOptions() async throws -> SignInOptionsResponse {
        var url = config.baseURL
        url.appendPathComponent("v1/sign_in_options")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // The sign-in window waits for this before it draws its rows.
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AuthClient.userAgent, forHTTPHeaderField: "User-Agent")
        try config.applyProjectKey(to: &request)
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
        guard (200..<300).contains(http.statusCode) else {
            throw AuthClient.refusal(http, data)
        }
        // `look` rides in the same answer. It is read apart from the
        // generated model, and leniently: a look this version cannot
        // read (a field of the wrong type) must not cost the person
        // the ways to sign in, so the ways are then read without it.
        let options: SignInOptionsResponse
        do {
            options = try decodeServer(data)
        } catch {
            guard let without = AuthClient.droppingLook(from: data),
                  let read: SignInOptionsResponse = try? decodeServer(without) else { throw error }
            options = read
        }
        let look = (try? JSONDecoder().decode(SignInLookEnvelope.self, from: data))?.look
        rememberSignInOptions(options, look: look)
        return options
    }

    private func rememberSignInOptions(_ options: SignInOptionsResponse, look: SignInLook?) {
        optionsLock.lock()
        defer { optionsLock.unlock() }
        lastSignInOptions = options
        lastSignInLook = look
    }

    // cachedSignInLook is the `look` of the newest answer signInOptions
    // got: how the project asks its sign-in window to be drawn. Nil
    // when the project sets none, or nothing was asked yet.
    public var cachedSignInLook: SignInLook? {
        optionsLock.lock()
        defer { optionsLock.unlock() }
        return lastSignInLook
    }

    // cachedSignInOptions is the newest answer signInOptions got in
    // this client's lifetime, or nil.
    public var cachedSignInOptions: SignInOptionsResponse? {
        optionsLock.lock()
        defer { optionsLock.unlock() }
        return lastSignInOptions
    }

    // agreeToTerms finishes a sign-in that threw AuthError.termsRequired,
    // once the person has agreed: it sends the refusal's ticket with
    // the version they were shown (POST /v1/sessions/terms) and opens
    // the session. Returns true when agreeing made the account.
    //
    // AuthError.termsVersionMismatch means the terms changed meanwhile:
    // show the ones it carries and call again with the same ticket and
    // the new version. AuthError.termsTicketInvalid means the ticket is
    // used or older than 15 minutes: the person signs in again.
    @discardableResult
    public func agreeToTerms(ticket: String, version: String) async throws -> Bool {
        let began = moments.next()
        let resp: PostSessionTermsResponse = try await postJSON(
            path: "/v1/sessions/terms",
            body: PostSessionTermsRequest(ticket: ticket, version: version),
            authToken: nil
        )
        setPendingApple(nil)
        try await saveSession(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresIn: resp.expiresIn, principalID: resp.principalId, began: began
        )
        return resp.created ?? false
    }

    // termsStatus says where the signed-in person stands with the
    // project's terms (GET /v1/terms): whether a newer version waits
    // for them, and what they last agreed to.
    public func termsStatus() async throws -> TermsStatusResponse {
        let data = try await authorizedAuthRequest(method: "GET", path: "v1/terms", body: nil)
        return try decodeServer(data)
    }

    // acceptTerms records that the signed-in person agrees to version,
    // which must be the project's current one (POST /v1/terms);
    // otherwise it throws AuthError.termsVersionMismatch with the
    // current terms.
    @discardableResult
    public func acceptTerms(version: String) async throws -> TermsStatusResponse {
        let data = try await authorizedAuthRequest(
            method: "POST", path: "v1/terms", body: try encodeBody(PostTermsRequest(version: version)))
        return try decodeServer(data)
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
        try await currentSession().accessToken
    }

    // currentSession is the stored session, refreshed if it is time.
    private func currentSession() async throws -> TokenSnapshot {
        try await refresh(rejected: nil)
    }

    // renewed is the session to send a request again with after the
    // server refused `held`. A request made for one person is never sent
    // as another, who may have signed in meanwhile.
    private func renewed(after held: TokenSnapshot) async throws -> TokenSnapshot {
        let renewed = try await refresh(rejected: held.accessToken)
        guard renewed.principalID == held.principalID else { throw AuthError.noSession }
        return renewed
    }

    // authorizedData sends request with the current access token. If the
    // server answers 401, it refreshes once and sends the request again,
    // so a token revoked or expired early costs one retry, not an error.
    // That includes a resource server that could not confirm the session
    // (E_AUTH_SESSION_UNCONFIRMED). Any other status is returned as is: a
    // 503 E_AUTH_SESSION_CHECK_UNAVAILABLE is worth trying again later
    // and leaves the person signed in.
    public func authorizedData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await authorizedData(for: request, held: currentSession())
    }

    // authorizedData(for:as:) sends request only while principalID is the
    // person signed in, and otherwise throws AuthError.signedInAsAnother
    // with nothing sent. A sign-in can finish after its window is closed
    // and replace the session, so an app that keeps an account's data
    // names the account it means.
    public func authorizedData(for request: URLRequest, as principalID: UUID) async throws -> (Data, HTTPURLResponse) {
        let held = try await currentSession()
        guard held.principalID == principalID else { throw AuthError.signedInAsAnother }
        do {
            return try await authorizedData(for: request, held: held)
        } catch AuthError.noSession {
            // Replaced between the refused try and the second.
            if let now = await tokenStore.load(), now.principalID != principalID { throw AuthError.signedInAsAnother }
            throw AuthError.noSession
        }
    }

    private func authorizedData(for request: URLRequest, held: TokenSnapshot) async throws -> (Data, HTTPURLResponse) {
        let first = try await send(request, token: held.accessToken)
        guard first.1.statusCode == 401 else {
            return first
        }
        let renewed = try await renewed(after: held)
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

    // forgetSession forgets principalID's session on this device, for an
    // app whose own server has deleted the account. Someone else signed in
    // meanwhile stays signed in; a sign-in left at a later step (a code,
    // the terms) starts over, whoever's it is.
    public func forgetSession(of principalID: UUID) async {
        guard let cleared = await tokenStore.clear(where: { $0.principalID == principalID }) else { return }
        if let failure = cleared.failure {
            log.error("forgetSession: clearing the keychain failed: \(String(describing: failure), privacy: .public)")
        }
        setPendingApple(nil)
        await publish(nil, revision: cleared.revision)
        await dropKept()
    }

    // deleteAccount deletes the signed-in person's account (DELETE
    // /v1/principal) and signs out on this device. Every session of the
    // account ends on the server in the same step. With a grace period
    // the result says until when signing in again can restore it.
    @discardableResult
    public func deleteAccount() async throws -> DeleteOwnPrincipalResponse {
        // A refused token refreshes and retries: the server checks the
        // token before it changes anything.
        let called = moments.next()
        let held = try await currentSession()
        let data = try await authorizedAuthRequest(as: held, method: "DELETE", path: "v1/principal", body: nil)
        // The account is deleted and every session of it has ended on
        // the server: from here nothing may report failure.
        // Someone else who signed in meanwhile stays signed in.
        moments.end(before: called)
        setPendingApple(nil)
        if let cleared = await tokenStore.clear(where: { $0.principalID == held.principalID }) {
            if let failure = cleared.failure {
                log.error("deleteAccount: clearing the keychain failed: \(String(describing: failure), privacy: .public)")
            }
            await publish(nil, revision: cleared.revision)
        }
        await dropKept()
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

    // refresh is the stored session with a good access token. It runs
    // one refresh at a time. Inside, it reads the stored session again:
    // if another caller refreshed meanwhile, that session is used and
    // nothing is sent. Sending the old refresh token instead would look
    // like theft to the server and end the session. `rejected` is an
    // access token the server refused; a stored session still holding it
    // is refreshed even if it looks fresh.
    private func refresh(rejected: String?) async throws -> TokenSnapshot {
        while true {
            guard let current = await tokenStore.load() else {
                throw AuthError.noSession
            }
            if isFresh(current) && current.accessToken != rejected {
                return current
            }
            let renewed = try await refreshActor.perform(current.refreshToken) { [self] in
                guard await self.tokenStore.load()?.refreshToken == current.refreshToken else { return nil }
                return try await self.performRefresh(current)
            }
            if let kept = renewed?.kept {
                return kept
            }
            // The stored session changed meanwhile: look again.
        }
    }

    // signOut forgets the session here at once and then ends it on the
    // server. The revocation works with its own copy: it refreshes an
    // expired access token first, since the server takes a revocation
    // only from a signed-in caller, and tries once more after a refresh
    // where the server refuses it as unauthorised. Whatever the server
    // answers, or if it cannot be reached, the person is signed out on
    // this device.
    //
    // A sign-in called before signOut and still under way throws
    // CancellationError and signs nobody in. One called after it is
    // kept, also while signOut is still waiting for the server.
    //
    // It starts on the caller's own actor where the compiler can say so,
    // so that its place among the sign-ins is the one it was called in.
    #if compiler(>=6.2)
    nonisolated(nonsending) public func signOut() async throws {
        try await signOut(called: moments.signOut())
    }
    #else
    public func signOut() async throws {
        try await signOut(called: moments.signOut())
    }
    #endif

    private func signOut(called: Int) async throws {
        setPendingApple(nil)
        let taken = await tokenStore.take(at: called)
        if let taken {
            await publish(nil, revision: taken.revision)
            await dropKept()
        }
        if let session = taken?.snapshot {
            do {
                try await revokeOnServer(session)
            } catch {
                log.notice("signOut: revoke call failed; signed out here all the same: \(String(describing: error), privacy: .public)")
            }
        }
        if let failure = taken?.failure { throw failure }
    }

    // revokeOnServer revokes `taken`, a session no longer stored. It
    // never reads or writes the stored one.
    private func revokeOnServer(_ taken: TokenSnapshot) async throws {
        guard !taken.refreshToken.isEmpty else { return }
        let session = isFresh(taken) ? taken : try await renewed(taken: taken)
        do {
            try await postRevoke(refreshToken: session.refreshToken, access: session.accessToken)
        } catch AuthError.unauthorized, AuthError.sessionUnconfirmed {
            let again = try await renewed(taken: session)
            try await postRevoke(refreshToken: again.refreshToken, access: again.accessToken)
        }
    }

    // renewed(taken:) refreshes a session no longer stored. A refresh of
    // it already under way is waited for, not sent twice.
    private func renewed(taken: TokenSnapshot) async throws -> TokenSnapshot {
        while true {
            let renewed = try await refreshActor.perform(taken.refreshToken) { [self] in
                Renewed(ours: try await self.requestRefresh(of: taken), kept: nil)
            }
            if let renewed { return renewed.ours }
            // The one under way had not been sent.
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
        let stored = await tokenStore.current()
        guard let snapshot = stored.snapshot else {
            await publish(nil, revision: stored.revision)
            return
        }
        if !isFresh(snapshot) {
            do {
                _ = try await refresh(rejected: nil)
            } catch AuthError.noSession {
                // Signed out meanwhile: read again below.
            } catch let err as AuthError where !err.endsSession {
                // Offline, or the server is struggling: the person stays
                // signed in, and the next getToken() refreshes.
                log.notice("restoreSession: refresh failed, keeping the session: \(String(describing: err), privacy: .public)")
                await publish(snapshot, revision: stored.revision)
                throw err
            }
        }
        let now = await tokenStore.current()
        await publish(now.snapshot, revision: now.revision)
    }

    // MARK: - Internal helpers

    // performRefresh refreshes the stored session and saves the answer,
    // if it is still the stored one by then. It runs serialised inside
    // RefreshActor so concurrent callers all observe the same persisted
    // snapshot. On E_AUTH_REFRESH_REPLAY the local credential is cleared
    // (the lineage is dead server-side; nothing we hold is usable).
    private func performRefresh(_ stored: TokenSnapshot) async throws -> Renewed {
        let ours: TokenSnapshot
        do {
            ours = try await requestRefresh(of: stored)
        } catch let err as AuthError where err.endsSession {
            // The server says this session is over. Clear it, unless
            // another session was saved meanwhile (by a sign-in, or by
            // an app extension on the same keychain). Network errors
            // and 5xx do not land here.
            if let cleared = await tokenStore.clear(where: { $0.refreshToken == stored.refreshToken }) {
                await publish(nil, revision: cleared.revision)
            }
            throw err
        }
        guard let revision = try await tokenStore.replace(stored.refreshToken, with: ours) else {
            return Renewed(ours: ours, kept: nil)
        }
        await publish(ours, revision: revision)
        return Renewed(ours: ours, kept: ours)
    }

    // requestRefresh asks the server for a new pair and touches nothing.
    private func requestRefresh(of held: TokenSnapshot) async throws -> TokenSnapshot {
        let resp: PostSessionRefreshResponse = try await postJSON(
            path: "/v1/sessions/refresh", body: PostSessionRefreshRequest(refreshToken: held.refreshToken),
            authToken: nil)
        return TokenSnapshot(
            accessToken: resp.accessToken,
            accessExpiresAt: clock().addingTimeInterval(TimeInterval(resp.expiresIn)),
            refreshToken: resp.refreshToken,
            principalID: held.principalID,
            scopes: held.scopes
        )
    }

    // publish shows the store's state at `revision`. Two changes can
    // reach the main actor in the other order than they were made: the
    // older one is then dropped.
    @MainActor
    private func publish(_ snapshot: TokenSnapshot?, revision: Int) {
        guard revision >= shownRevision else { return }
        shownRevision = revision
        session = snapshot.map {
            Session(
                principalID: $0.principalID, scopes: $0.scopes, accessTokenExpiresAt: $0.accessExpiresAt)
        }
    }

    // MARK: - A sign-in whose window closed by itself

    // keep holds a sign-in for the next opening of the window: a menu
    // bar app's window closes as the browser comes forward, and what
    // the sign-in then needs from the person, or what went wrong, would
    // be lost with it. It is let go after keptLifetime, by a sign-out,
    // and by another sign-in.
    @MainActor
    internal func keep(_ window: AuthScreenViewModel) {
        if kept !== window { dropKept() }
        kept = window
        keptExpiry?.cancel()
        let lifetime = keptLifetime
        keptExpiry = Task { [weak self, weak window] in
            try? await Task.sleep(for: lifetime, clock: .continuous)
            if window?.isRedeeming == true {
                // Its answer is on its way: once more, and no longer.
                try? await Task.sleep(for: lifetime, clock: .continuous)
            }
            guard !Task.isCancelled else { return }
            self?.dropKept()
        }
    }

    // keptWindow is the one kept, if there is one.
    @MainActor
    internal var keptWindow: AuthScreenViewModel? { kept }

    // release lets `window` go without ending it: it is on screen again,
    // or finished.
    @MainActor
    internal func release(_ window: AuthScreenViewModel) {
        guard kept === window else { return }
        keptExpiry?.cancel()
        keptExpiry = nil
        kept = nil
    }

    @MainActor
    internal func dropKept(for other: AuthScreenViewModel? = nil) {
        guard let window = kept, window !== other else { return }
        release(window)
        window.dropped()
    }

    // opened publishes the session `attempt` opened (nil: a call of the
    // app's own). False, and nothing published, when that sign-in has
    // been let go. A kept sign-in that did not open it is overtaken.
    @MainActor
    private func opened(_ snapshot: TokenSnapshot, revision: Int, by attempt: SignInAttempt?) -> Bool {
        if attempt?.isDropped == true { return false }
        if revision >= shownRevision { openedBy = attempt }
        publish(snapshot, revision: revision)
        if let kept, kept.attempt !== attempt { dropKept() }
        return true
    }

    // session(openedBy:) is the session a window's sign-in opened, while
    // it is still the one signed in.
    @MainActor
    internal func session(openedBy attempt: SignInAttempt) -> Session? {
        openedBy === attempt ? session : nil
    }

    // signInMoment and wasSignedOut tell the window whether someone
    // signed out while a sheet that is not gkit's (Google's) was up.
    internal func signInMoment() -> Int { moments.next() }
    internal func wasSignedOut(since moment: Int) -> Bool { moments.hasEnded(moment) }

    // MARK: - HTTP

    // postJSON encodes `body` as JSON, performs the POST, and decodes
    // the 200 response. Non-2xx responses with `application/problem+json`
    // bodies are mapped to AuthError via AuthErrorMapper. Decode and
    // transport errors are surfaced as their own AuthError variants.
    private func postJSON<Req: Encodable, Resp: Decodable>(
        path: String,
        body: Req,
        authToken: String?,
        headers: [String: String] = [:]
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
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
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
        throw AuthClient.refusal(http, data)
    }

    // postJSONIgnoringResponse posts the JSON-encoded body and reads
    // nothing into a 2xx answer's payload, which may be empty; it is
    // returned as it came.
    @discardableResult
    private func postJSONIgnoringResponse<Req: Encodable>(
        path: String,
        body: Req,
        authToken: String?
    ) async throws -> Data {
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
            return data
        }
        throw AuthClient.refusal(http, data)
    }

    // refusal is the AuthError of a non-2xx answer: its problem code,
    // the data of a terms refusal, and Retry-After on a 429.
    internal static func refusal(_ http: HTTPURLResponse, _ data: Data) -> AuthError {
        AuthErrorMapper.map(
            status: http.statusCode,
            body: data,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            retryAfter: http.value(forHTTPHeaderField: "Retry-After")
        )
    }

    // termsHeaders is the Gk-Terms-Agreed header for a sign-in by a
    // person who ticked the terms, or nothing.
    internal static func termsHeaders(_ version: String?) -> [String: String] {
        guard let version, !version.isEmpty else { return [:] }
        return [termsAgreedHeader: version]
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

extension AuthError {
    var isIdentityWithoutAccount: Bool {
        if case .identityHasNoAccount = self { return true }
        return false
    }
}
