import Foundation
#if canImport(Combine)
import Combine
#endif

// SignInMethodsViewModel is the state behind SignInMethodsView: the
// signed-in person's ways into their account, and adding or removing
// one. Every change reloads the list from the server, which decides
// what counts (it refuses removing the last way in with
// AuthError.lastSignInMethod).
//
// Nothing here signs in or out: linking and confirming an address
// leave the session as it is. It follows the client's session: when the
// person signs out, or an answer says the session is over, the list is
// dropped and the state is .signedOut; when someone else signs in on
// the same client, the list is dropped and loaded again.
@MainActor
public final class SignInMethodsViewModel: ObservableObject {
    public enum State: Equatable, Sendable {
        // loading is a fetch of the list with nothing to show yet.
        case loading
        case ready
        // working is a change (or a reload) under way.
        case working
        // awaitingEmailCode: a code was emailed to the address; the
        // person types it in (confirmEmailCode) or cancels.
        case awaitingEmailCode(email: String)
        // checkingEmailCode: the typed code is being checked.
        case checkingEmailCode(email: String)
        // signedOut: there is no session; nothing is shown.
        case signedOut

        // codeEmail is the address of a code step under way.
        public var codeEmail: String? {
            switch self {
            case .awaitingEmailCode(let email), .checkingEmailCode(let email): return email
            default: return nil
            }
        }

        public var isBusy: Bool {
            switch self {
            case .loading, .working, .checkingEmailCode: return true
            default: return false
            }
        }
    }

    // GoogleIDTokenProvider signs the person in with Google's own SDK
    // (GoogleSignIn) and returns the ID token, giving Google the hashed
    // nonce it is passed (GIDSignIn's `nonce:`). Return nil when the
    // person cancels (map GIDSignInError.canceled to nil); a thrown
    // CancellationError counts as cancelling too. Any other error is
    // shown: a URLError as a network error, anything else as a failure.
    public typealias GoogleIDTokenProvider = @MainActor (_ hashedNonce: String) async throws -> String?

    // Row is one way in, as the view shows it.
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let kind: String
        public let title: String
        public let detail: String?
        // factorID is set for a method that can be removed.
        public let factorID: UUID?
        // email is the address, for the email row.
        public let email: String?
        // needsConfirming is set for an address not yet verified: a new
        // code can be sent to it and typed in.
        public let needsConfirming: Bool
    }

    @Published public private(set) var state: State = .loading
    @Published public private(set) var methods: [SignInMethod] = []
    @Published public private(set) var error: AuthError?
    // loadFailed is true when `error` came from loading the list, not
    // from a change.
    @Published public private(set) var loadFailed = false

    private let client: AuthClient
    private let googleIDToken: GoogleIDTokenProvider?
    private let passkeyName: String?
    // principal is the account the list belongs to, once known.
    private var principal: UUID?
    // generation changes with the session; work begun under an older
    // one drops its result.
    private var generation = 0
    private var sessionWatch: AnyCancellable?
    // reload is the reload a new sign-in started (tests wait on it).
    internal private(set) var reload: Task<Void, Never>?

    // passkeyName is what a new passkey is listed under in the person's
    // passwords; nil uses the account's address, else the app's name.
    public init(
        client: AuthClient,
        passkeyName: String? = nil,
        googleIDToken: GoogleIDTokenProvider? = nil
    ) {
        self.client = client
        self.passkeyName = passkeyName
        self.googleIDToken = googleIDToken
        self.principal = client.session?.principalID
        // The client publishes the session on the main actor; the first
        // value is the current one.
        sessionWatch = client.$session.dropFirst().sink { [weak self] session in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.sessionChanged(session) }
            } else {
                Task { @MainActor in self?.sessionChanged(session) }
            }
        }
    }

    // The kinds that are ways in, in the order the server lists them.
    // TOTP and a recovery address are not ways in on their own.
    static let signInKinds: Set<String> = [
        "email", "apple", "google", "github", "x", "claude", "chatgpt", "passkey", "password",
    ]
    static let removableKinds: Set<String> = [
        "apple", "google", "github", "x", "claude", "chatgpt", "passkey", "password",
    ]

    public var rows: [Row] {
        methods.enumerated().compactMap { index, m in
            guard Self.signInKinds.contains(m.kind) else { return nil }
            let removable = Self.removableKinds.contains(m.kind) ? m.factorId : nil
            return Row(
                id: m.factorId?.uuidString ?? "\(m.kind).\(index)",
                kind: m.kind,
                title: Self.title(for: m.kind),
                detail: Self.detail(for: m),
                factorID: removable,
                email: m.kind == "email" ? m.email : nil,
                // Sending a code is closed where the project does not
                // offer email sign-in (E_AUTH_FACTOR_DISABLED).
                needsConfirming: m.kind == "email" && m.email != nil && m.verified != true && offers("magic_link")
            )
        }
    }

    // MARK: - What can be added

    public var canAddApple: Bool { offers("apple") && !has("apple") }
    public var canAddGoogle: Bool { googleIDToken != nil && offers("google") && !has("google") }
    // addableProviders are those of GitHub, X, Claude and ChatGPT that
    // can be added: the app has a return URL (AuthConfig), the project
    // is known to offer them, and the account has none yet.
    public var addableProviders: [SignInProvider] {
        guard client.config.providerCallback != nil else { return [] }
        // What auth answered last is newer than the config document.
        let offered = client.cachedSignInOptions?.methods ?? client.config.enabledMethods ?? []
        return SignInProvider.allCases.filter { offered.contains($0.rawValue) && !has($0.rawValue) }
    }
    public var canAddEmail: Bool { offers("magic_link") && !has("email") }
    public var canAddPasskey: Bool { offers("passkey") && !client.config.webAuthnRPID.isEmpty }
    public var canAddAny: Bool {
        state != .signedOut && (canAddApple || canAddGoogle || canAddEmail || canAddPasskey
            || !addableProviders.isEmpty)
    }

    // offers is whether the project offers the method; every method when
    // its config does not say.
    private func offers(_ method: String) -> Bool {
        client.config.enabledMethods?.contains(method) ?? true
    }

    private func has(_ kind: String) -> Bool {
        methods.contains { $0.kind == kind }
    }

    // MARK: - Actions

    public func load() async {
        if methods.isEmpty {
            state = .loading
        }
        await run { }
    }

    public func addApple() async {
        await run {
            do {
                try await self.client.linkApple()
            } catch AuthError.appleSignInCancelled {
                return
            }
        }
    }

    public func addGoogle() async {
        await addGoogle(using: googleIDToken)
    }

    // addGoogle(using:) asks `provider`, not the one this model was made
    // with. A view passes the one it was last given: a provider made on
    // the view's first draw can hold a web session from before the view
    // was in a window, which can never open its page.
    func addGoogle(using provider: GoogleIDTokenProvider?) async {
        guard let googleIDToken = provider else { return }
        await run {
            let nonce = AuthClient.makeNonce()
            let token: String?
            do {
                token = try await googleIDToken(nonce.hashed)
            } catch let err as AuthError {
                throw err
            } catch is CancellationError {
                return
            } catch let err as URLError {
                throw AuthError.network(code: err.code.rawValue)
            } catch {
                throw AuthError.unexpectedStatus(status: 0, code: nil)
            }
            guard let token else { return }
            try await self.client.linkGoogle(idToken: token, nonce: nonce.raw)
        }
    }

    // place is where the view is, for the page to come up over it.
    let place = WindowPlace()

    public func addProvider(_ provider: SignInProvider) async {
        await run {
            do {
                try await self.client.linkProvider(provider, place: self.place)
            } catch AuthError.providerSignInCancelled {
                return
            }
        }
    }

    public func addPasskey() async {
        let name = passkeyName ?? methods.first(where: { $0.kind == "email" })?.email ?? Self.defaultPasskeyName
        await run {
            do {
                try await self.client.enrollPasskey(displayName: name)
            } catch AuthError.passkeyCancelled {
                return
            }
        }
    }

    // requestEmailCode asks auth to email a code to the address: a new
    // one, or the account's own address not yet verified.
    public func requestEmailCode(email: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else { return }
        let gen = generation
        state = .working
        error = nil
        loadFailed = false
        do {
            try await client.addEmail(email)
            guard gen == generation else { return }
            state = .awaitingEmailCode(email: email)
        } catch {
            guard gen == generation else { return }
            fail(error, then: .ready)
        }
    }

    // confirmEmailCode types the emailed code into the account. A wrong
    // code keeps the code step up with the error shown.
    public func confirmEmailCode(_ code: String) async {
        guard case .awaitingEmailCode(let email) = state else { return }
        let gen = generation
        state = .checkingEmailCode(email: email)
        error = nil
        loadFailed = false
        do {
            try await client.confirmEmail(code: code)
        } catch {
            guard gen == generation else { return }
            fail(error, then: .awaitingEmailCode(email: email))
            return
        }
        guard gen == generation else { return }
        await run { }
    }

    public func cancelEmailCode() {
        guard state.codeEmail != nil else { return }
        state = .ready
    }

    public func remove(factorID: UUID) async {
        await run { try await self.client.removeSignInMethod(factorID: factorID) }
    }

    public func dismissError() {
        error = nil
        loadFailed = false
    }

    // run makes a change, then reloads the list. A failed change still
    // reloads, since the server may have changed something before it
    // failed; the change's error is the one shown. A code step under way
    // stays up. Work overtaken by a change of session drops its result.
    private func run(_ change: @escaping () async throws -> Void) async {
        let gen = generation
        var resting = State.ready
        if case .awaitingEmailCode = state {
            resting = state
        }
        if state != .loading && resting == .ready {
            state = .working
        }
        error = nil
        loadFailed = false
        var failure: Error?
        var fromLoad = false
        do {
            try await change()
        } catch {
            failure = error
        }
        guard gen == generation else { return }
        do {
            // Whose list this is: read before the list, so a sign-in
            // in between does not label the old list with the new person.
            let owner = await client.storedPrincipalID()
            let listed = try await client.listSignInMethods()
            guard gen == generation else { return }
            methods = listed
            principal = owner ?? principal
        } catch {
            guard gen == generation else { return }
            if failure == nil {
                failure = error
                fromLoad = true
            }
        }
        if let failure {
            fail(failure, then: resting)
            loadFailed = fromLoad && error != nil
        } else {
            state = resting
        }
    }

    // fail shows an error. With no session left (none stored, or one the
    // answer ended and the client dropped) the view goes to .signedOut
    // instead. An answer that ends the session while the client keeps it,
    // such as E_AUTH_PRINCIPAL_DELETED from one of these routes, is
    // shown: the app has not signed the person out yet.
    private func fail(_ err: Error, then next: State) {
        let authError = (err as? AuthError) ?? AuthError.network(code: -1)
        if authError == .noSession || (authError.endsSession && client.session == nil) {
            signedOutHere()
            return
        }
        error = authError
        state = next
    }

    // MARK: - Session

    private func sessionChanged(_ session: Session?) {
        guard let session else {
            signedOutHere()
            return
        }
        let someoneElse = principal != nil && principal != session.principalID
        let wasSignedOut = state == .signedOut
        principal = session.principalID
        guard someoneElse || wasSignedOut else { return }
        generation += 1
        methods = []
        error = nil
        loadFailed = false
        state = .loading
        reload = Task { [weak self] in await self?.load() }
    }

    private func signedOutHere() {
        generation += 1
        principal = nil
        methods = []
        error = nil
        loadFailed = false
        state = .signedOut
    }

    // MARK: - Display

    static func title(for kind: String) -> String {
        switch kind {
        case "apple": return AuthScreenStrings.methodApple
        case "google": return AuthScreenStrings.methodGoogle
        case "passkey": return AuthScreenStrings.methodPasskey
        case "password": return AuthScreenStrings.methodPassword
        case "email": return AuthScreenStrings.methodEmail
        default: return SignInProvider(rawValue: kind)?.name ?? kind
        }
    }

    static func detail(for m: SignInMethod) -> String? {
        if m.kind == "email", let email = m.email {
            return m.verified == true ? email : String(format: AuthScreenStrings.methodNotVerified, email)
        }
        guard let created = m.createdAt else { return nil }
        return String(format: AuthScreenStrings.methodAdded, created.formatted(date: .abbreviated, time: .omitted))
    }

    // defaultPasskeyName names a passkey when the account has no address:
    // the app's name, else a localized "Account".
    static var defaultPasskeyName: String {
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        guard let name, !name.isEmpty else { return AuthScreenStrings.methodsPasskeyNameFallback }
        return name
    }
}
