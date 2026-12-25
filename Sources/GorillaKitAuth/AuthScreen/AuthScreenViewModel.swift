import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

// SignInAttempt stands for the sign-in of one window. The requests a
// window makes run with it as `current`, so that the client can tell
// whose session an answer opens. Once dropped it stays so: nothing it
// asked for can open a session or change the window any more.
internal final class SignInAttempt: Sendable {
    @TaskLocal static var current: SignInAttempt?
    @MainActor private(set) var isDropped = false

    @MainActor func drop() { isDropped = true }
}

// AuthScreenViewModel is the state machine behind the sign-in window.
//
// The window opens on one of two views, Sign in and Sign up (`view`),
// which share the typed email. From there a sign-in moves through the
// steps in `state`: the emailed code, the authenticator code, restoring
// a deleted account, and the project's terms, in the order the server
// asks for them. Connecting an AI agent is three more steps: the
// agent's code, the approval and its outcome. Nothing is a separate "loading" or "error" screen:
// `activity` says what is in flight and `error` what went wrong, and
// both are drawn on the step they belong to.
//
// Which ways to sign in show is decided by `methods`: the list the app
// gave, else what auth answers for the project (loadOptions), else the
// project's config document. The project's terms come from the same
// answer.
//
// Every mutation happens on the main actor.
@MainActor
public final class AuthScreenViewModel: ObservableObject {
    public enum State: Equatable, Sendable {
        // entry is the Sign in or the Sign up view; see `view`.
        case entry
        case emailCode(EmailCodeEntry)
        case terms(TermsPrompt)
        case mfaPrompt(pending: PrimaryPending)
        case restorePrompt(pending: PrimaryPending)
        // identityPrompt: "Create your account", or "You already have an
        // account", after Apple, Google or a provider.
        case identityPrompt(IdentityPrompt)
        case connected(ConnectedIdentity)
        case mfaEnrolPending(enrolment: TOTPEnrolmentArtefacts)
        case mfaEnrolDone(recoveryCodes: [String])
        case signedIn(Session)
        // agentCode is the step where a person types the code their
        // AI agent shows; the code itself is `agentCode`.
        case agentCode
        // agentApproval asks "Connect “name”?".
        case agentApproval(AgentApproval)
        case agentDone(AgentConnectOutcome)
    }

    // Activity is the one request in flight.
    public enum Activity: Equatable, Sendable {
        case apple, google, passkey, email, password, code, resend, terms, mfa, restore, enrol, createAccount
        // provider is GitHub, X, Claude or ChatGPT: its page, then the
        // sign-in with what the person came back with.
        case provider(SignInProvider)
        // agent looks the agent's code up; agentAllow and agentDeny
        // send the person's answer.
        case agent, agentAllow, agentDeny
    }

    // AgentLeave is what the link under the agent's code offers.
    public enum AgentLeave: Equatable, Sendable {
        // anotherWay: back to the Sign in view.
        case anotherWay
        // cancel: close the window.
        case cancel
    }

    // EntryProblem is something wrong with what was typed, found
    // before anything is sent.
    public enum EntryProblem: Equatable, Sendable {
        case invalidEmail
        case missingPassword
    }

    // EntryStep is a step inside `.entry`.
    public enum EntryStep: Equatable, Sendable {
        case first
        // otherWays: the ways to sign in behind "Other ways", in the
        // `simple` layout.
        case otherWays
        case password
    }

    public struct TOTPEnrolmentArtefacts: Equatable, Sendable {
        public let enrolmentToken: String
        public let provisioningURI: String
        public let secretBase32: String
        public let qrCodePngBase64: String
    }

    // codeLifetime is how long an emailed code works.
    public static let codeLifetime: TimeInterval = 15 * 60
    // mailHintDelay is how long the code step waits, with nothing typed,
    // before it says where else to look for the email.
    static let mailHintDelay: TimeInterval = 20

    @Published public private(set) var state: State = .entry {
        didSet { noteStep() }
    }
    @Published public private(set) var view: AuthScreenView
    // entryStep is where the person is inside `.entry`: the first
    // screen, the other ways to sign in, or the password step, which is
    // always a step of its own after the email.
    @Published public private(set) var entryStep: EntryStep = .first {
        didSet { noteStep() }
    }
    // code is what the code step's field holds: digits only, six at
    // most. The field writes it through codeChanged(to:).
    @Published public private(set) var code: String = ""
    // email is what the person typed; both views share it.
    @Published public var email: String = ""
    // agreesToTerms is the tick box of the Sign up view.
    @Published public var agreesToTerms: Bool = false
    @Published public private(set) var activity: Activity?
    @Published public private(set) var error: AuthError?
    @Published public private(set) var entryProblem: EntryProblem?
    // noPasskeyHere: a passkey was asked of this device and none came
    // back. The system does not say whether there is none or the person
    // closed its sheet, so the window's words fit both.
    @Published public private(set) var noPasskeyHere = false
    // methods are the ways to sign in the project offers; nil while
    // that is not known yet.
    @Published public private(set) var methods: Set<FactorKind>?
    // terms are the project's terms of use; nil when it has none, or
    // while that is not known yet.
    @Published public private(set) var terms: ProjectTerms?
    // offersAgent: the project lets people connect AI agents (`agent`
    // among the methods auth answered). agentDocURL is the address a
    // person gives their agent.
    @Published public private(set) var offersAgent = false
    @Published public private(set) var agentDocURL: String?
    // agentCode is what the agent step's field holds. The field writes
    // it through agentCodeChanged(to:).
    @Published public private(set) var agentCode = AgentUserCode()
    // signingInForAgent is true while the window signs the person in
    // because they pressed Continue on an agent's code: the code is
    // kept, and the approval follows the sign-in.
    @Published public private(set) var signingInForAgent = false
    // look is how the project asks the window to be drawn (`look` of
    // GET /v1/sign_in_options); nil when it sets none or that is not
    // known yet. What the app's theme sets wins over it.
    @Published public private(set) var look: SignInLook?
    // lastUsed is the way this person last signed in to this project
    // on this device; nil on a device with no record. It marks one
    // button "Last used" (in `circles` it is the wide one on top). Never `.agent`.
    @Published public private(set) var lastUsed: AuthScreenMethod?
    // lastUsedAtStart is lastUsed as the window opened. A sign-in that
    // succeeds records its own, and the buttons must not change places
    // under the person while the window goes on.
    @Published private var lastUsedAtStart: AuthScreenMethod?
    // agentDeclined are the permissions the person turned off for the
    // agent they connected last, for the last step to name.
    @Published public private(set) var agentDeclined: [AgentTool] = []
    // goesBack: the newest change of step went back, so the card
    // turns the other way.
    public private(set) var goesBack = false
    // mergesSignUp: signing in and signing up are one screen (the
    // simple and circles layouts), so an emailed code makes the account when the
    // address has none. The window sets it from its layout. While it
    // is set there is no Sign up view: a window opened in `.signUp`
    // mode shows the same one screen, with every way to sign in, and a
    // passkey signs in rather than making an account.
    public var mergesSignUp = false {
        didSet {
            guard mergesSignUp != oldValue else { return }
            if mergesSignUp {
                viewBeforeMerge = view
                view = .signIn
            } else if let before = viewBeforeMerge {
                view = before
                viewBeforeMerge = nil
            }
        }
    }
    private var viewBeforeMerge: AuthScreenView?
    // agentSwitchAsked: the person pressed "Switch account" on an
    // agent's approval and is being asked whether to sign out.
    @Published public private(set) var agentSwitchAsked = false

    public let mode: AuthScreenMode
    public private(set) var onComplete: (Session) -> Void
    public private(set) var onCancel: (() -> Void)?
    // hostClose is the presenter's own way to close the window (a
    // view controller dismissing itself). It closes the window where
    // the app gave no onCancel, and it is what "Done" on "You're signed
    // in" calls: the app has heard onComplete by then and must not
    // hear onCancel after it.
    internal var hostClose: (() -> Void)? {
        didSet { objectWillChange.send() }
    }
    // closes: the window can close itself, so its steps show an X.
    public var closes: Bool { onCancel != nil || hostClose != nil }
    // onAgentOutcome, when set, hears how connecting an agent ended,
    // as the last step appears.
    public var onAgentOutcome: ((AgentConnectOutcome) -> Void)?
    // hasProviders is true when the app's config has an address for a
    // provider's page to come back to (AuthConfig.signInReturnURL).
    public var hasProviders: Bool { client.config.providerCallback != nil }
    // hasGoogle is true when the app lent the window a Google provider.
    public var hasGoogle: Bool { google != nil }

    private let client: AuthClient
    private let google: GoogleSignInProvider?
    private let explicitMethods: Set<FactorKind>?
    // explicitOrder is the app's own ordered list; serverOrder is the
    // order of `methods` as auth answered it.
    private let explicitOrder: [AuthScreenMethod]?
    private var serverOrder: [AuthScreenMethod] = []
    private let lastUsedStore: LastUsedStore
    private let layoutStore: LayoutStore
    // lastLayout is the layout the project asked for last, on this device,
    // to draw before auth has answered.
    private(set) var lastLayout: AuthScreenLayout?
    // awaitsLayout: this device has never opened the project's window, so
    // its layout is not known. The first screen waits for it, with the
    // spinner, for layoutPatience at most.
    @Published private(set) var awaitsLayout = false
    private let layoutPatience: Duration
    // attemptMethod is the way the sign-in under way began with; it
    // becomes "last used" when the session opens.
    private var attemptMethod: AuthScreenMethod?
    private var lastRank = 0
    // uptime is seconds on a clock that only runs forward and keeps
    // running while the device sleeps; a code's age is measured on it,
    // so changing the device's date neither kills nor revives a code.
    private let uptime: @Sendable () -> TimeInterval
    private var codeSentUptime: TimeInterval = 0
    // lastSubmittedCode is the last code sent for the email on screen;
    // the same digits are not sent again by typing alone.
    private var lastSubmittedCode: String?
    // codeGoesByItself: the code was whole a moment ago and is about to be
    // sent.
    private var codeGoesByItself = false
    private var googleClientIDs: [String] = []
    // attemptTerms is the terms version the person ticked when the
    // sign-in under way began; it goes with every request of that
    // sign-in that can open the session.
    private var attemptTerms: String?
    // codeKind is the kind of email the code step asked for, used
    // again by "Send a new code".
    private var codeKind = "signin"
    private var expiryTask: Task<Void, Never>?
    private var mailHintTask: Task<Void, Never>?
    // providerStep is a provider's page on screen; cancelling it takes
    // the page away.
    private var providerStep: Task<ProviderCredential, Error>?
    // place is where the window is, for a provider's page to come up
    // over it.
    let place = WindowPlace()
    // nobodyWatches: the sign-in goes on without its window, which
    // closed by itself; the client keeps it for the next opening.
    private(set) var nobodyWatches = false
    // attempt is this window's sign-in; a new one once that was dropped.
    private(set) var attempt = SignInAttempt()
    // cancelled: the person closed the window, by its X.
    private var cancelled = false
    // closings counts the closed windows; showing one again does not
    // reset it, as it does `cancelled`. One that closed by itself with
    // the sign-in kept is not counted.
    private var closings = 0
    // noAccountPending is the right code, or the link, of an address
    // with no account, kept to make the account with.
    private var noAccountPending: PrimaryPending?
    // waitingLink is an emailed link opened while a request was under way.
    private var waitingLink: (token: String, email: String)?
    // held is the Apple or Google sign-in of the last identityPrompt. It
    // is linked once the person has signed in another way. In memory only.
    private var held: HeldIdentity? {
        didSet { if held == nil { finding = nil } }
    }
    // finding is the question the person left by "Find it", for
    // Back from the code or the password to return to. Given up with what
    // is held.
    private var finding: IdentityPrompt?
    private var screenIsGone = false
    private var screenShown: UUID?
    // attemptCreates: the sign-in under way was begun as a sign-up, so
    // auth need not ask before it makes the account.
    private var attemptCreates = false
    // The agent's request on screen: when it was looked up and how
    // long it then had left, on the same clock as a code's age.
    private var agentRequestUptime: TimeInterval = 0
    private var agentRequestLifetime: TimeInterval = 0
    // agentTermsReturn is the approval to go back to from the terms
    // step, when Allow was refused until the person agrees.
    private var agentTermsReturn: AgentApproval?
    // unreportedSession: this window opened the session on the way to
    // an agent's approval and has not told the app yet.
    private var unreportedSession = false
    private let linkObserver = NotificationObserver()

    // methods, when given, are the ways to sign in to show whatever
    // the project's settings say (still only those the server accepts
    // will work). google is the app's Google provider; without one no
    // Google row shows.
    //
    // methodOrder is the same choice with an order: the ways to show,
    // drawn in that order (see AuthScreenMethod). When both are given
    // methodOrder wins. Without it the order is the project's.
    public convenience init(
        auth: AuthClient,
        mode: AuthScreenMode = .signIn,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        agentCode: String? = nil,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            auth: auth, mode: mode, methods: methods, methodOrder: methodOrder, google: google,
            uptime: AuthScreenViewModel.systemUptime(),
            agentCode: agentCode,
            onComplete: onComplete, onCancel: onCancel)
    }

    // The same with the clock a code's age is measured on, for tests.
    internal init(
        auth client: AuthClient,
        mode: AuthScreenMode,
        methods givenFactors: Set<FactorKind>?,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider?,
        uptime: @escaping @Sendable () -> TimeInterval,
        defaults: UserDefaults = .standard,
        layoutPatience: Duration = .seconds(2),
        agentCode: String? = nil,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)?
    ) {
        let enabledFactors = methodOrder.map { Set($0.compactMap(\.factor)) } ?? givenFactors
        self.client = client
        self.mode = mode
        self.view = mode == .signUp ? .signUp : .signIn
        self.explicitMethods = enabledFactors
        self.explicitOrder = methodOrder
        self.lastUsedStore = LastUsedStore(config: client.config, defaults: defaults)
        self.lastUsed = lastUsedStore.method
        self.lastUsedAtStart = lastUsedStore.method
        self.layoutStore = LayoutStore(config: client.config, defaults: defaults)
        self.lastLayout = layoutStore.layout
        self.layoutPatience = layoutPatience
        self.google = google
        self.uptime = uptime
        self.onComplete = onComplete
        self.onCancel = onCancel
        if let enabledFactors {
            self.methods = enabledFactors
        } else if client.config.enabledMethods != nil {
            self.methods = client.config.enabledFactors
        }
        if let cached = client.cachedSignInOptions {
            apply(cached)
        }
        if case .mfaEnrol = mode {
            // Straight to the QR code, without a tap first.
            Task { [weak self] in await self?.beginTOTPEnrolment() }
        } else if mode == .connectAgent || agentCode != nil {
            // The agent's code step, with a code the app passed in
            // already in the field. Nothing is sent until the person
            // presses Continue, and nothing allowed until Allow.
            self.agentCode = AgentUserCode(agentCode ?? "")
            self.state = .agentCode
        }
        lastRank = stepRank
        registerMagicLinkObserver()
    }

    // forWindow is the view model of a window opening now: the sign-in
    // that goes on since its window closed by itself, with the callbacks
    // of this opening, else a new one. mode has to be a sign-in like the
    // kept one's, or connecting an agent where the kept one is about an
    // agent too.
    static func forWindow(
        auth: AuthClient, mode: AuthScreenMode, methods: Set<FactorKind>?, methodOrder: [AuthScreenMethod]?,
        google: GoogleSignInProvider?, agentCode: String?, onAgentOutcome: ((AgentConnectOutcome) -> Void)?,
        onComplete: @escaping (Session) -> Void, onCancel: (() -> Void)?
    ) -> AuthScreenViewModel {
        if let kept = auth.keptWindow, kept.answers(mode: mode, agentCode: agentCode) {
            kept.onComplete = onComplete
            kept.onCancel = onCancel
            kept.onAgentOutcome = onAgentOutcome
            return kept
        }
        let made = AuthScreenViewModel(
            auth: auth, mode: mode, methods: methods, methodOrder: methodOrder, google: google,
            agentCode: agentCode, onComplete: onComplete, onCancel: onCancel)
        made.onAgentOutcome = onAgentOutcome
        made.waitForLayout()
        return made
    }

    private func answers(mode: AuthScreenMode, agentCode: String?) -> Bool {
        if let agentCode, AgentUserCode(agentCode) != self.agentCode { return false }
        switch mode {
        case .mfaEnrol: return false
        case .connectAgent: return self.mode == .connectAgent || isAboutAgent
        default: return self.mode != .connectAgent || !isAboutAgent
        }
    }

    // isAboutAgent: the window is on its way to an agent's approval, or
    // at it.
    private var isAboutAgent: Bool {
        if signingInForAgent || agentTermsReturn != nil { return true }
        switch state {
        case .agentApproval, .agentDone: return true
        default: return false
        }
    }

    // systemUptime counts seconds from now on the continuous clock.
    private static func systemUptime() -> @Sendable () -> TimeInterval {
        let start = ContinuousClock.now
        return {
            let d = ContinuousClock.now - start
            return TimeInterval(d.components.seconds) + TimeInterval(d.components.attoseconds) / 1e18
        }
    }

    // MARK: - What the window shows

    // loadOptions asks auth for the project's ways to sign in and its
    // terms. The window calls it when it appears. When auth cannot be
    // reached the window keeps what it knew, or offers every way when
    // it knew nothing; the server still refuses what the project does
    // not offer, and still asks for the terms.
    public func loadOptions() async {
        guard mode != .mfaEnrol else { return }
        let patience = Task {
            try await Task.sleep(for: layoutPatience)
            awaitsLayout = false
        }
        defer {
            patience.cancel()
            awaitsLayout = false
        }
        do {
            apply(try await client.signInOptions())
        } catch {
            if methods == nil {
                // Not the four providers: a project has them only when
                // it is set up with each.
                methods = FactorKind.all.filter { $0.provider == nil }
            }
        }
    }

    // waitForLayout is for a window that asks for the options as it
    // appears.
    func waitForLayout() {
        awaitsLayout = lastLayout == nil && mode != .mfaEnrol
    }

    // resolving is the app's theme with what the project, or else the
    // last answer on this device, says of the layout.
    func resolving(_ theme: AuthScreenTheme) -> AuthScreenTheme {
        var out = theme.resolving(look)
        if out.layout == nil { out.layout = lastLayout }
        return out
    }

    // isLoading: the first screen shows the spinner. theme is resolved.
    func isLoading(_ theme: AuthScreenTheme) -> Bool {
        methods == nil || (awaitsLayout && theme.layout == nil)
    }

    private func apply(_ options: SignInOptionsResponse) {
        if explicitMethods == nil {
            methods = Set(options.methods.compactMap(FactorKind.init(method:)))
        }
        serverOrder = options.methods.compactMap(AuthScreenMethod.init(method:))
        look = client.cachedSignInLook
        let layout = look?.layoutValue ?? .simple
        layoutStore.remember(layout)
        lastLayout = layout
        googleClientIDs = options.googleClientIds
        // `agent` is no way to sign in: it is the row that opens the
        // code step, whatever rows the app chose.
        offersAgent = options.methods.contains("agent")
        agentDocURL = options.agentDocUrl.flatMap { $0.isEmpty ? nil : $0 }
        let before = terms
        if let version = options.termsVersion, !version.isEmpty {
            terms = ProjectTerms(version: version, termsURL: options.termsUrl, privacyURL: options.privacyUrl)
        } else {
            terms = nil
        }
        // A tick was for the terms the person saw, not for these.
        if terms != before {
            agreesToTerms = false
        }
    }

    private func offers(_ kind: FactorKind) -> Bool {
        methods?.contains(kind) ?? false
    }

    // rows are the ways to sign in drawn as rows on `view`, in order.
    // Google needs the app's provider; GitHub, X, Claude and ChatGPT
    // need the app's return URL. Signing up with a passkey is
    // not offered in a project with terms: the passkey would be made
    // before the person agreed.
    public func rows(for view: AuthScreenView) -> [FactorKind] {
        var out: [FactorKind] = []
        if offers(.apple) { out.append(.apple) }
        if offers(.google) && google != nil { out.append(.google) }
        if hasProviders {
            out += SignInProvider.allCases.map(FactorKind.init).filter(offers)
        }
        if offers(.passkey) && (view == .signIn || terms == nil) { out.append(.passkey) }
        return out
    }

    public var rows: [FactorKind] { rows(for: view) }

    // orderedWays are the buttons of the first screen on `view`, in
    // the order to draw them. With the app's own ordered list, exactly
    // the ways it names, in its order: a list without `.agent` shows
    // no Agent button. Otherwise the order auth answered, and after
    // those anything else that is offered, in the usual order. The
    // Email button appears once, where the first of `.magicLink` and
    // `.password` stands (on the Sign up view too, where only the
    // emailed code signs up); `.agent` only where showsAgentRow says
    // so.
    public func orderedWays(for view: AuthScreenView) -> [AuthScreenMethod] {
        let rows = rows(for: view)
        let agent = offersAgent && view == .signIn && !signingInForAgent && mode != .mfaEnrol
        let order = explicitOrder ?? (serverOrder + AuthScreenMethod.allCases)
        var out: [AuthScreenMethod] = []
        var hasEmail = false
        for way in order where !out.contains(way) {
            switch way {
            case .apple, .google, .github, .x, .claude, .chatgpt, .passkey:
                if let factor = way.factor, rows.contains(factor) { out.append(way) }
            case .magicLink, .password:
                guard !hasEmail else { continue }
                if way == .password, view == .signIn, offers(.password) {
                    out.append(.password)
                    hasEmail = true
                } else if offers(.magicLink), way == .magicLink || offers(.password) {
                    // The emailed code, standing where the password
                    // would on a view that takes no password.
                    out.append(.magicLink)
                    hasEmail = true
                }
            case .agent:
                if agent { out.append(way) }
            }
        }
        return out
    }

    public var orderedWays: [AuthScreenMethod] { orderedWays(for: view) }

    // isLastUsed: `way` is the button to mark "Last used". The Email
    // button answers for both of its ways.
    public func isLastUsed(_ way: AuthScreenMethod) -> Bool {
        guard let lastUsed, way != .agent else { return false }
        return way == lastUsed || (way.isEmail && lastUsed.isEmail)
    }

    // showsAgentRow: the "Agent" row under the ways to sign in, on the
    // Sign in view of a project that connects agents. Not while the
    // person is signing in for an agent already.
    public var showsAgentRow: Bool {
        offersAgent && view == .signIn && !signingInForAgent && mode != .mfaEnrol
    }

    // showsEmail: the email field. A password is only for signing in.
    public var showsEmail: Bool {
        offers(.magicLink) || (view == .signIn && offers(.password))
    }

    public var showsPassword: Bool { view == .signIn && offers(.password) }

    // offersEmailCode: the email code is a way in on this view.
    public var offersEmailCode: Bool { offers(.magicLink) }

    // showsTermsTick: the Sign up view's tick box.
    public var showsTermsTick: Bool { view == .signUp && terms != nil }

    public var isBusy: Bool { activity != nil }

    // MARK: - The two first views

    // show changes between Sign in and Sign up. The typed email stays.
    public func show(_ view: AuthScreenView) {
        guard self.view != view, activity == nil else { return }
        // One screen signs in and signs up: there is no Sign up view.
        guard !(mergesSignUp && view == .signUp) else { return }
        self.view = view
        // A sign-up makes an account: nothing is connected to that one.
        if view == .signUp { held = nil }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
    }

    // wayOnTop is the way last used on this device, while the window still
    // offers it: in the `simple` layout it stands above everything on the
    // first screen, and nowhere else there. The email is not one, as its
    // field is on that screen already, and neither is the agent.
    var wayOnTop: AuthScreenMethod? {
        guard let way = lastUsedAtStart, !way.isEmail, way != .agent, orderedWays.contains(way) else { return nil }
        return way
    }

    // continueLeads: "Continue" is the first screen's main button in the
    // `simple` layout. Under a way on top it is a quiet one.
    var continueLeads: Bool { wayOnTop == nil }

    // emailWasLast: the email was last used as the window opened, and its
    // field says so. Never together with a way on top.
    var emailWasLast: Bool { lastUsedAtStart?.isEmail ?? false }

    // PasskeyNotePlace is where the `simple` layout's first screen says that
    // this device has no passkey: under the passkey's button on top, or
    // under the email field.
    enum PasskeyNotePlace { case onTop, underEmail }
    var passkeyNotePlace: PasskeyNotePlace? {
        guard noPasskeyHere else { return nil }
        return wayOnTop == .passkey ? .onTop : .underEmail
    }

    // waysOnCard are the ways the `simple` layout lists on its first screen
    // in a project without email: all but the one on top.
    var waysOnCard: [AuthScreenMethod] {
        showsEmail ? [] : orderedWays.filter { $0 != wayOnTop }
    }

    // otherWays are the ways behind "Other ways" in the `simple` layout:
    // all but those on its first screen, which are the email, Apple and the
    // way last used. Without email every way stands there, and there are
    // none behind.
    public var otherWays: [AuthScreenMethod] {
        guard showsEmail else { return [] }
        return orderedWays.filter { !$0.isEmail && $0 != .apple && $0 != wayOnTop }
    }

    // appleStandsFirst: Continue with Apple is under the email field on the
    // `simple` layout's first screen. Not where it is the way on top.
    public var appleStandsFirst: Bool {
        showsEmail && orderedWays.contains(.apple) && wayOnTop != .apple
    }

    // showOtherWays is "Other ways".
    public func showOtherWays() {
        guard case .entry = state, entryStep == .first, activity == nil, !otherWays.isEmpty else { return }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        entryStep = .otherWays
    }

    // showFirstStep goes back to the first screen from "Other ways" or
    // the password step. The typed email stays.
    public func showFirstStep() {
        guard case .entry = state, activity == nil else { return }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        entryStep = .first
    }

    // submitEmail takes the typed address on: to the password step in
    // a project that signs in with passwords, else to the emailed
    // code. The password is never asked for beside the address.
    //
    // On the one screen of the circles layout an empty field has
    // nothing to send, and its arrow is grey: Return there does
    // nothing. Classic's button is always on, and says what is missing.
    public func submitEmail() async {
        guard case .entry = state, activity == nil else { return }
        if mergesSignUp && trimmedEmail.isEmpty { return }
        guard AuthScreenViewModel.looksLikeEmail(trimmedEmail) else {
            error = nil
            entryProblem = .invalidEmail
            return
        }
        if showsPassword {
            error = nil
            entryProblem = nil
            noPasskeyHere = false
            entryStep = .password
            return
        }
        await continueWithEmail()
    }

    // goBack is the round back button: one step back from where the
    // person is. From the code or the password it goes to the first
    // screen, with the address still in its field to correct.
    public func goBack() {
        // While a provider's page is up, Back leaves the page and stays
        // on the step the person pressed its button on.
        if waitsForProvider {
            cancelProviderStep()
            return
        }
        guard activity == nil else { return }
        if backToTheQuestion() { return }
        // Back gives up what the person was doing, connecting an account
        // included; but not from "Other ways", which is still choosing.
        if case .entry = state, entryStep == .otherWays {
            showFirstStep()
            return
        }
        held = nil
        switch state {
        case .entry:
            switch entryStep {
            case .otherWays, .password:
                showFirstStep()
            case .first:
                backToAgentCode()
            }
        case .emailCode:
            leaveToEntry(step: .first)
        case .identityPrompt:
            leaveToEntry(step: .first)
        case .mfaPrompt, .restorePrompt:
            useAnotherWay()
        case .terms:
            leaveTerms()
        case .agentCode:
            leaveAgent()
        default:
            break
        }
    }

    public func signInWithApple() async {
        guard activity == nil else { return }
        beginAttempt(.apple)
        await run(.apple, pending: PrimaryPending(factorKind: .apple, email: "")) {
            try await self.client.signInWithApple(
                termsAgreed: self.attemptTerms, createAccount: self.attemptCreates)
            return true
        }
    }

    public func signInWithGoogle() async {
        guard let google, activity == nil else { return }
        beginAttempt(.google)
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        activity = .google
        let attempt = self.attempt
        let began = client.signInMoment()
        let nonce = AuthClient.makeNonce()
        let credential: GoogleCredential
        do {
            credential = try await google(GoogleSignInRequest(
                nonce: nonce.raw, hashedNonce: nonce.hashed, clientIDs: googleClientIDs))
            // Signed out while Google's sheet was up.
            if attempt.isDropped || client.wasSignedOut(since: began) { throw CancellationError() }
        } catch {
            guard !attempt.isDropped else { return }
            defer { attemptEnded() }
            activity = nil
            switch error {
            case is CancellationError, AuthError.googleSignInCancelled:
                break
            case let err as AuthError:
                self.error = err
            default:
                self.error = .googleSignInFailed(message: "\(error)")
            }
            return
        }
        // The nonce sent to auth is the one made here, whatever the
        // provider did with it: a token made for another nonce fails.
        let pending = PrimaryPending(factorKind: .google, email: "", google: credential, googleNonce: nonce.raw)
        await run(.google, continuing: true, pending: pending) {
            try await self.client.signInWithGoogle(
                idToken: credential.idToken, nonce: nonce.raw, termsAgreed: self.attemptTerms,
                createAccount: self.attemptCreates)
            return true
        }
    }

    // signInWithGoogleInstead is "Continue with Google" beside the code
    // sent to a Gmail address. Closed or failed, it leaves the code step
    // as it was, and the code is the way in again.
    public func signInWithGoogleInstead() async {
        guard case .emailCode(let entry) = state, entry.offersGoogle, entry.phase != .noAccount,
              activity == nil else { return }
        // "That code isn't right" is not about Google.
        codeEdited()
        let before = (method: attemptMethod, terms: attemptTerms, creates: attemptCreates)
        await signInWithGoogle()
        if case .emailCode = state {
            (attemptMethod, attemptTerms, attemptCreates) = before
        }
    }

    // offersGoogle: Google itself keeps the address's mail, going by its
    // domain alone, and Google is a way in here. Not for someone who just
    // came from a Google account that has no account.
    private func offersGoogle(for address: String) -> Bool {
        guard view == .signIn, held?.kind != .google, orderedWays.contains(.google),
              let domain = address.split(separator: "@").last?.lowercased() else { return false }
        return domain == "gmail.com" || domain == "googlemail.com"
    }

    // signInWithProvider takes the person to the provider's page and
    // signs in with what they come back with. Closing the page leaves
    // them on the first screen, with no error.
    public func signInWithProvider(_ provider: SignInProvider) async {
        guard hasProviders, activity == nil else { return }
        beginAttempt(AuthScreenMethod(FactorKind(provider)))
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        activity = .provider(provider)
        let client = self.client, place = self.place, attempt = self.attempt
        let step = Task { try await client.authorizeWithProvider(provider, purpose: .signIn, place: place) }
        providerStep = step
        let credential: ProviderCredential
        do {
            credential = try await withTaskCancellationHandler {
                try await step.value
            } onCancel: {
                step.cancel()
            }
            // The window was closed as the page came back.
            if attempt.isDropped || step.isCancelled { throw CancellationError() }
            providerStep = nil
        } catch {
            guard !attempt.isDropped else { return }
            defer { attemptEnded() }
            providerStep = nil
            activity = nil
            guard !step.isCancelled else { return }
            settle(AuthScreenViewModel.reading(error, from: provider), pending: nil)
            return
        }
        let pending = PrimaryPending(factorKind: FactorKind(provider), email: "", provider: credential)
        await run(.provider(provider), continuing: true, pending: pending, refused: { [weak self] err in
            self?.providerRefused(err, provider: provider) ?? false
        }) {
            try await self.client.signInWithProvider(
                credential, termsAgreed: self.attemptTerms, createAccount: self.attemptCreates)
            return true
        }
    }

    // errorIsOfAButton: `error` came from one of the buttons of the
    // first screen, not from the email field.
    var errorIsOfAButton: Bool {
        guard error != nil, let attemptMethod else { return false }
        return !attemptMethod.isEmail
    }

    // waitsForProvider: a provider's page is up (or about to be).
    var waitsForProvider: Bool { providerStep != nil }

    // cancelProviderStep takes the provider's page away. The window is
    // then on the step it was opened from.
    func cancelProviderStep() {
        providerStep?.cancel()
    }

    // windowGone is the presenter saying the window is off the screen,
    // whoever took it away. A provider's page still up goes with it and
    // signs nobody in; the app hears nothing of it here. A request
    // under way, the one that redeems what the page came back with
    // included, is not stopped: auth may have opened the session
    // already, and stopping would lose it. If it opens the session,
    // the session is kept and onComplete is called, as after an X.
    func windowGone() {
        place.left = true
        client.release(self)
        cancelProviderStep()
        // A sign-in kept for the next opening keeps its link too.
        if !nobodyWatches {
            waitingLink = nil
            closings += 1
        }
        reportConnected()
        if activity == nil, !nobodyWatches {
            // The window is closed: what Apple or Google gave goes too.
            held = nil
            if case .identityPrompt = state { leaveToEntry(step: .first) }
        }
    }

    // screenAppeared, screenDisappeared: the view itself, which an app
    // may have placed on a page of its own and takes away as soon as
    // someone is signed in. "Google is connected" is then not shown, or
    // not waited for: the app hears of the session at once.
    // A view that goes after another has come (`view` tells them apart)
    // says nothing.
    func screenAppeared(_ view: UUID? = nil) {
        screenShown = view
        screenIsGone = false
    }

    func screenDisappeared(_ view: UUID? = nil) {
        guard view == screenShown else { return }
        screenIsGone = true
        reportConnected()
    }

    private func reportConnected() {
        if case .connected = state { _ = reportSession() }
    }

    // windowClosedByItself: the window under this one closed because it
    // lost the focus, which it does as the browser comes forward with a
    // provider's page. That is no reason to end the sign-in the person
    // is in the middle of; with none under way it is a cancel.
    func windowClosedByItself() {
        if !stayForNextOpening() { cancel() }
    }

    // stayForNextOpening keeps a sign-in that is under way until its
    // window is opened again, and says whether there is one.
    @discardableResult
    func stayForNextOpening() -> Bool {
        guard isUnderWay, !cancelled else { return false }
        nobodyWatches = true
        client.keep(self)
        return true
    }

    // isUnderWay: a request or a provider's page, or a step that needs
    // the person and could not be come back to otherwise.
    private var isUnderWay: Bool {
        guard mode != .mfaEnrol else { return false }
        if activity != nil { return true }
        switch state {
        case .emailCode, .terms, .mfaPrompt, .restorePrompt, .identityPrompt, .agentApproval: return true
        default: return false
        }
    }

    // isRedeeming: a request that can open the session is under way.
    var isRedeeming: Bool { activity != nil && !waitsForProvider }

    // attemptEnded is the end of a request. With nobody watching, what
    // it left for the person (a step, or an error to read) waits for the
    // next opening, from now on; with nothing left the client lets go.
    private func attemptEnded() {
        redeemWaitingLink()
        guard nobodyWatches else { return }
        if isUnderWay || error != nil {
            client.keep(self)
        } else {
            client.release(self)
        }
    }

    // dropped: the client has let this sign-in go, for good. A session it
    // had opened and not told of is told to the app, if that is still the
    // one signed in. The window goes back to its first step with nothing
    // of the person in it, and a late answer changes nothing.
    func dropped() {
        cancelProviderStep()
        providerStep = nil
        nobodyWatches = false
        if unreportedSession || activity != nil, let session = client.session(openedBy: attempt) {
            onComplete(session)
        }
        attempt.drop()
        attempt = SignInAttempt()
        activity = nil
        unreportedSession = false
        signingInForAgent = false
        agentTermsReturn = nil
        agentSwitchAsked = false
        agentCode = AgentUserCode()
        noAccountPending = nil
        waitingLink = nil
        held = nil
        attemptMethod = nil
        lastSubmittedCode = nil
        code = ""
        email = ""
        agreesToTerms = false
        useAnotherWayNow()
        entryProblem = nil
        noPasskeyHere = false
        if mode == .connectAgent { state = .agentCode }
    }

    // reportSession tells the app of the session this window opened on
    // the way to an agent's approval. When someone else has signed in
    // since, there is nothing to tell.
    private func reportSession() -> Bool {
        guard unreportedSession, let session = client.session(openedBy: attempt) else { return false }
        unreportedSession = false
        if case .connected = state { state = .signedIn(session) }
        onComplete(session)
        return true
    }

    // asking is `work`, a request to auth, as this window's sign-in. It
    // throws CancellationError, whatever the answer, when that has been
    // dropped meanwhile.
    private func asking<Answer>(_ work: () async throws -> Answer) async throws -> Answer {
        let attempt = self.attempt
        do {
            let answer = try await SignInAttempt.$current.withValue(attempt) { try await work() }
            if attempt.isDropped { throw CancellationError() }
            return answer
        } catch {
            throw attempt.isDropped ? CancellationError() : error
        }
    }

    func windowShown() {
        if case .entry = state, activity == nil { lastUsedAtStart = lastUsed }
        nobodyWatches = false
        cancelled = false
        place.left = false
        client.release(self)
        #if DEBUG
        AuthScreenViewModel.lastShownForTesting = self
        #endif
    }

    #if DEBUG
    // lastShownForTesting is the window shown last.
    internal private(set) static weak var lastShownForTesting: AuthScreenViewModel?
    #endif

    // reading names the provider in what went wrong with its page: a
    // ticket auth no longer takes, a provider auth cannot use, and an
    // answer with no words of its own are to the person a sign-in that
    // failed.
    private static func reading(_ error: Error, from provider: SignInProvider) -> AuthError {
        let read = reading(error)
        switch read {
        case .providerTicketInvalid, .providerUnavailable, .unexpectedStatus, .decode:
            return .providerSignInFailed(provider, message: "\(read)")
        default:
            return read
        }
    }

    // providerRefused answers a refusal of the credential itself, at
    // any step it is sent from: nothing can finish this sign-in, so the
    // window goes back to the first screen, saying so.
    private func providerRefused(_ err: AuthError, provider: SignInProvider) -> Bool {
        let read = AuthScreenViewModel.reading(err, from: provider)
        guard read != err else { return false }
        if err == .providerTicketInvalid { useAnotherWayNow() }
        error = read
        return true
    }

    // signInWithPasskey signs in with a passkey on the Sign in view and
    // makes an account with a new one on the Sign up view, named by the
    // typed email when there is one. The one screen of the small
    // card is the Sign in view: a passkey there never makes an
    // account.
    //
    // On an iPhone or iPad it asks for this device's own passkeys: with
    // none, the system would show a QR code to scan, on the very device
    // the person holds. The window says so instead (`noPasskeyHere`),
    // and offers `fromAnotherDevice`, which does show the code.
    public func signInWithPasskey(fromAnotherDevice: Bool = false) async {
        guard activity == nil else { return }
        beginAttempt(.passkey)
        // A passkey from another device is one the person has already.
        let signUp = view == .signUp && !fromAnotherDevice
        let name = trimmedEmail
        // An account made here has no authenticator yet.
        let pending = signUp ? nil : PrimaryPending(factorKind: .passkey, email: "")
        let here = !signUp && !fromAnotherDevice && Self.asksThisDeviceOnly
        passkeyFromHere = here
        let refused: (AuthError) -> Bool = { [weak self] err in
            guard here, err == .passkeyCancelled, let self else { return false }
            self.noPasskeyHere = true
            return true
        }
        await run(.passkey, pending: pending, refused: refused) {
            if signUp {
                try await self.client.signUpWithPasskey(name: name, termsAgreed: self.attemptTerms)
            } else {
                try await self.client.signInWithPasskey(
                    termsAgreed: self.attemptTerms, thisDeviceOnly: here, answered: self.notePasskey)
            }
            return true
        }
    }

    // asksThisDeviceOnly: true on iPhone and iPad. A Mac shows the code
    // on a screen the person's phone can scan.
    #if os(iOS)
    static var asksThisDeviceOnly = true
    #else
    static var asksThisDeviceOnly = false
    #endif
    // passkeyFromHere: how the passkey was asked for, for the second
    // asking with an authenticator's code.
    private var passkeyFromHere = false
    // passkeyWasElsewhere: the passkey of the sign-in under way came from
    // another device, by a QR code. It is then not this device's way in.
    private var passkeyWasElsewhere = false

    private func notePasskey(fromAnotherDevice: Bool) { passkeyWasElsewhere = fromAnotherDevice }

    // continueWithEmail emails a six-digit code to the typed address
    // and moves to the code step.
    public func continueWithEmail() async {
        guard activity == nil else { return }
        let address = trimmedEmail
        guard AuthScreenViewModel.looksLikeEmail(address) else {
            error = nil
            entryProblem = .invalidEmail
            return
        }
        beginAttempt(.magicLink)
        // Not a sign-up on the one screen of circles: an address with no
        // account is asked about first.
        codeKind = view == .signUp ? "signup" : "signin"
        let kind = codeKind
        let question = questionLeft
        await run(.email, pending: nil) {
            let service = try await self.asking {
                try await self.client.requestMagicLink(email: address, kind: kind, codeOnly: !self.client.config.opensEmailLinks)
            }
            self.finding = question
            self.enterCodeStep(EmailCodeEntry(email: address, sentAt: Date(), mailService: service))
            return false
        }
    }

    public func submitPassword(_ password: String) async {
        guard activity == nil else { return }
        let address = trimmedEmail
        guard AuthScreenViewModel.looksLikeEmail(address) else {
            error = nil
            entryProblem = .invalidEmail
            return
        }
        guard !password.isEmpty else {
            error = nil
            entryProblem = .missingPassword
            return
        }
        beginAttempt(.password)
        await run(.password, pending: PrimaryPending(factorKind: .password, email: address, password: password)) {
            try await self.client.signInWithPassword(
                email: address, password: password, termsAgreed: self.attemptTerms)
            return true
        }
    }

    // beginAttempt notes what the person agreed to as a sign-in starts:
    // from one of the first views, or with Google from the code step.
    private func beginAttempt(_ method: AuthScreenMethod) {
        switch state {
        case .entry, .emailCode, .identityPrompt: break
        default: return
        }
        cancelled = false
        client.dropKept(for: self)
        attemptMethod = method
        passkeyWasElsewhere = false
        attemptTerms = (view == .signUp && agreesToTerms) ? terms?.version : nil
        attemptCreates = view == .signUp
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // looksLikeEmail is a loose check, to catch a slip before the
    // server is asked: something, an @, a dot in what follows.
    internal static func looksLikeEmail(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !s.contains(" ") else { return false }
        let host = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return host.count >= 2 && host.allSatisfy { !$0.isEmpty }
    }

    // MARK: - The emailed code

    // enterCodeStep shows the step for a code sent just now, or, with
    // expired, for one that is known to be dead. With `before`, the step on
    // screen, it goes on offering what that one did.
    private func enterCodeStep(_ entry: EmailCodeEntry, before: EmailCodeEntry? = nil) {
        code = ""
        lastSubmittedCode = nil
        noAccountPending = nil
        codeSentUptime = entry.phase == .expired ? -.infinity : uptime()
        var entry = entry
        entry.offersGoogle = before?.offersGoogle ?? offersGoogle(for: entry.email)
        entry.findsAccount = before?.findsAccount ?? (finding != nil)
        state = .emailCode(entry)
        scheduleExpiry()
        scheduleMailHint()
    }

    private func scheduleMailHint() {
        mailHintTask?.cancel()
        let left = AuthScreenViewModel.mailHintDelay - codeAge
        guard left > 0 else { return }
        mailHintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.showMailHintIfDue()
        }
    }

    // showMailHintIfDue has the code step say where else to look for the
    // email. Whoever has typed something by now has the email.
    internal func showMailHintIfDue() {
        guard case .emailCode(var entry) = state, entry.phase == .entering, code.isEmpty,
              codeAge >= AuthScreenViewModel.mailHintDelay else { return }
        entry.showsMailHint = true
        state = .emailCode(entry)
    }

    private var codeAge: TimeInterval { uptime() - codeSentUptime }

    // scheduleExpiry turns the step to "Code expired" when the code's
    // time runs out while the person is still looking at it.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        let left = AuthScreenViewModel.codeLifetime - codeAge
        guard left > 0 else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.expireCodeIfDue()
        }
    }

    // expireCodeIfDue marks the code expired once it is older than it
    // lasts. Returns true when it is. The age is measured on a clock
    // that cannot be set (see uptime), so a code this calls expired
    // really is: the server would refuse it, at the cost of one of the
    // address's tries.
    @discardableResult
    internal func expireCodeIfDue() -> Bool {
        guard case .emailCode(var entry) = state else { return false }
        guard codeAge >= AuthScreenViewModel.codeLifetime else { return false }
        if entry.phase != .expired {
            entry.phase = .expired
            state = .emailCode(entry)
            error = nil
        }
        return true
    }

    // codeDigits is the code in whatever was typed, pasted or filled
    // in: its digits, six at most. "482 915" and "Your code is 482915"
    // both give 482915. Digits of any script count, since a keyboard
    // set to Arabic, Persian or Hindi types its own: ٤٨٢٩١٥ is 482915.
    internal static func codeDigits(in raw: String) -> String {
        // Decimal digits only (a circled 7 has a number value too),
        // read scalar by scalar so a digit with a joiner after it, as
        // Persian text can have, still counts.
        let digits = raw.unicodeScalars.compactMap { scalar -> Character? in
            guard scalar.properties.generalCategory == .decimalNumber,
                  let value = scalar.properties.numericValue, (0...9).contains(value) else { return nil }
            return Character(String(Int(value)))
        }
        return String(digits.prefix(6))
    }

    // codeChanged takes what the code field now holds. This is the one
    // place the code is cleaned and the one place that decides to send
    // it: a whole new code goes at once, and the same digits are never
    // sent twice by typing (a seventh key over a refused code changes
    // nothing). The returned task is the send, when there is one.
    @discardableResult
    public func codeChanged(to raw: String) -> Task<Void, Never>? {
        guard case .emailCode(let entry) = state, entry.phase != .expired, entry.phase != .noAccount else {
            return nil
        }
        guard activity != .code else {
            // A code is being checked. The field stays live, so the
            // keyboard stays up, and what is typed meanwhile is
            // dropped: drawing again puts the checked code back.
            objectWillChange.send()
            return nil
        }
        let digits = AuthScreenViewModel.codeDigits(in: raw)
        if digits != raw {
            // The field holds more than the code. Drawing again asks
            // it to show the cleaned text; a field being typed in may
            // keep its own text until the check starts (seen on a
            // Mac), which costs nothing: only `code` is ever sent.
            objectWillChange.send()
        }
        guard digits != code else { return nil }
        code = digits
        codeEdited()
        guard digits.count == 6, digits != lastSubmittedCode, activity == nil else { return nil }
        codeGoesByItself = true
        return Task { [weak self] in await self?.submitCode() }
    }

    // codeNeedsButton: a whole code is in the field and nothing is sending
    // it: its request failed, or it is the code just refused.
    var codeNeedsButton: Bool {
        guard case .emailCode(let entry) = state, entry.phase != .expired else { return false }
        return code.count == 6 && activity == nil && !codeGoesByItself
    }

    // submitCode redeems the six digits: those given, else those in
    // the field. A code the server refuses leaves the step up with the
    // field emptied, as wrong or, past its time, as expired.
    public func submitCode(_ given: String? = nil) async {
        codeGoesByItself = false
        guard case .emailCode(let entry) = state, entry.phase != .noAccount, activity == nil else { return }
        let digits = AuthScreenViewModel.codeDigits(in: given ?? code)
        guard digits.count == 6 else { return }
        if expireCodeIfDue() { return }
        codeEdited()
        lastSubmittedCode = digits
        let pending = PrimaryPending(factorKind: .magicLink, email: entry.email, emailCode: digits)
        await run(.code, pending: pending, refused: { [weak self] err in
            self?.codeRefused(err, pending: pending) ?? false
        }) {
            try await self.client.signInWithEmailCode(
                email: entry.email, code: digits, termsAgreed: self.attemptTerms)
            return true
        }
    }

    // codeRefused reads a refusal of the emailed code: wrong, past its
    // time, or right for an address with no account.
    private func codeRefused(_ err: AuthError, pending: PrimaryPending) -> Bool {
        guard case .emailCode(var now) = state else { return false }
        switch err {
        case .emailCodeInvalid:
            if !expireCodeIfDue() {
                now.phase = .wrong
                state = .emailCode(now)
                // Typing starts a new code, not a seventh digit.
                code = ""
            }
            return true
        case .noAccount:
            noAccountPending = pending
            now.phase = .noAccount
            state = .emailCode(now)
            return true
        case .magicLinkExpired, .magicLinkConsumed, .magicLinkInvalid:
            // The link died on "Create your account": only a new email helps.
            guard now.phase == .noAccount else { return false }
            // What is held is set aside while a link is sent.
            enterCodeStep(EmailCodeEntry(email: now.email, sentAt: .distantPast, phase: .expired), before: now)
            return true
        default:
            return false
        }
    }

    // createAccount is "Create account" on "Create your account": it sends
    // the same code or link again, asking auth to make the account (the
    // terms step follows in a project that has terms). From here on a
    // new code is a sign-up's too.
    public func createAccount() async {
        // Whoever is finding their account did not ask for a new one.
        guard case .emailCode(let entry) = state, entry.phase == .noAccount, !entry.findsAccount,
              activity == nil else { return }
        codeKind = "signup"
        // A new account: what was held was meant for one the person has.
        held = nil
        guard let pending = noAccountPending else { return }
        if expireCodeIfDue() { return }
        // The step says what making the account agrees to.
        attemptTerms = terms?.version ?? attemptTerms
        await run(.code, pending: pending, refused: { [weak self] err in
            self?.codeRefused(err, pending: pending) ?? false
        }) {
            if let token = pending.magicLinkToken {
                _ = try await self.client.redeemMagicLink(
                    token: token, termsAgreed: self.attemptTerms, createAccount: true)
            } else if let digits = pending.emailCode {
                try await self.client.signInWithEmailCode(
                    email: entry.email, code: digits, termsAgreed: self.attemptTerms, createAccount: true)
            } else {
                throw AuthError.malformedRequest
            }
            return true
        }
    }

    // codeEdited clears a "wrong code" mark as the person types again.
    public func codeEdited() {
        guard case .emailCode(var entry) = state, entry.phase == .wrong else { return }
        entry.phase = .entering
        entry.showsMailHint = false
        state = .emailCode(entry)
        error = nil
    }

    // resendCode emails a new code. Asked too often, the server says
    // how long to wait (AuthError.rateLimited), which is shown and
    // changes nothing else.
    public func resendCode() async {
        guard case .emailCode(let entry) = state, activity == nil else { return }
        // "That code isn't right" is about the last code, not about
        // this request.
        codeEdited()
        let kind = codeKind
        await run(.resend, pending: nil) {
            let service = try await self.asking {
                try await self.client.requestMagicLink(email: entry.email, kind: kind, codeOnly: !self.client.config.opensEmailLinks)
            }
            self.enterCodeStep(EmailCodeEntry(
                email: entry.email, sentAt: Date(), resent: true, mailService: service))
            return false
        }
    }

    // useAnotherWay goes back to the first view from any step.
    public func useAnotherWay() {
        held = nil
        leaveToEntry(step: .first)
    }

    private func leaveToEntry(step: EntryStep) {
        guard activity == nil else { return }
        expiryTask?.cancel()
        finding = nil
        entryStep = step
        state = .entry
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        attemptTerms = nil
    }

    // MARK: - The terms step

    public func setTermsTicked(_ ticked: Bool) {
        guard case .terms(var prompt) = state, prompt.phase != .timedOut else { return }
        prompt.ticked = ticked
        state = .terms(prompt)
    }

    // agreeToTerms sends the ticket with the version on screen. When
    // the terms changed meanwhile the step shows the new ones, unticked,
    // and the same ticket goes again; a ticket that is used or too old
    // leaves only "Start again".
    public func agreeToTerms() async {
        guard case .terms(let prompt) = state, prompt.ticked, prompt.phase != .timedOut else { return }
        let forAgent = agentTermsReturn
        await run(.terms, pending: nil, refused: { [weak self] err in
            guard let self, case .terms(var now) = self.state else { return false }
            switch err {
            case .termsVersionMismatch(let current):
                now.terms = current
                now.ticked = false
                now.phase = .changed
            case .termsTicketInvalid:
                now.ticked = false
                now.phase = .timedOut
            default:
                return false
            }
            self.state = .terms(now)
            return true
        }) {
            if let approval = forAgent {
                // A signed-in person agreeing so they can allow an
                // agent: back to the approval, where Allow is theirs
                // to press again.
                _ = try await self.asking { try await self.client.acceptTerms(version: prompt.terms.version) }
                self.agentTermsReturn = nil
                self.state = .agentApproval(approval)
                self.expireAgentIfDue()
                return false
            }
            try await self.client.agreeToTerms(ticket: prompt.ticket, version: prompt.terms.version)
            return true
        }
    }

    // termsAreForAgent: the terms step was opened from an agent's
    // approval, by a person who is signed in. Leaving it goes back
    // there and signs nobody out.
    public var termsAreForAgent: Bool { agentTermsReturn != nil }

    // leaveTerms is the step's "Cancel" (a new account, which then
    // never exists), "Sign out" (an account asked to agree again; no
    // session was opened) and "Start again": back to the Sign in view.
    public func leaveTerms() {
        guard case .terms = state, activity == nil else { return }
        if let approval = agentTermsReturn {
            agentTermsReturn = nil
            error = nil
            state = .agentApproval(approval)
            expireAgentIfDue()
            return
        }
        view = .signIn
        agreesToTerms = false
        useAnotherWay()
    }

    // MARK: - The authenticator code

    public func submitMFA(code: String) async {
        guard case .mfaPrompt(let pending) = state else { return }
        let terms = attemptTerms
        await run(.mfa, pending: pending, refused: { [weak self] err in
            guard let self else { return false }
            if let provider = pending.provider?.provider, self.providerRefused(err, provider: provider) {
                return true
            }
            switch err {
            case .mfaInvalid:
                // A wrong code keeps the prompt up with the error shown.
                self.error = err
                return true
            case .emailCodeInvalid where pending.emailCode != nil:
                // Each try at the authenticator code spends one of the
                // emailed code's tries; it has run out, or its time has.
                self.enterCodeStep(EmailCodeEntry(email: pending.email, sentAt: .distantPast, phase: .expired))
                return true
            case .magicLinkExpired, .magicLinkConsumed, .magicLinkInvalid, .malformedRequest:
                // What the person signed in with is no longer good
                // (malformedRequest: the client no longer holds it), so
                // no code can finish this sign-in. Back to the start,
                // saying why.
                self.useAnotherWayNow()
                self.error = err == .malformedRequest ? .unauthorized : err
                return true
            default:
                return false
            }
        }) {
            switch pending.factorKind {
            case .password:
                guard let password = pending.password else { throw AuthError.malformedRequest }
                try await self.client.signInWithPassword(
                    email: pending.email, password: password, mfaCode: code,
                    restore: pending.restore, termsAgreed: terms)
            case .apple:
                try await self.client.completeSignInWithApple(mfaCode: code)
            case .google:
                guard let google = pending.google, let nonce = pending.googleNonce else {
                    throw AuthError.malformedRequest
                }
                try await self.client.signInWithGoogle(
                    idToken: google.idToken, nonce: nonce, restore: pending.restore,
                    mfaCode: code, termsAgreed: terms, createAccount: self.attemptCreates)
            case .magicLink:
                if let token = pending.magicLinkToken {
                    _ = try await self.client.redeemMagicLink(token: token, mfaCode: code, termsAgreed: terms)
                } else if let emailCode = pending.emailCode {
                    try await self.client.signInWithEmailCode(
                        email: pending.email, code: emailCode, mfaCode: code, termsAgreed: terms)
                } else {
                    throw AuthError.malformedRequest
                }
            case .github, .x, .claude, .chatgpt:
                guard let provider = pending.provider else { throw AuthError.malformedRequest }
                try await self.client.signInWithProvider(
                    provider, restore: pending.restore, mfaCode: code, termsAgreed: terms,
                    createAccount: self.attemptCreates)
            case .passkey:
                // The system asks for the passkey again: its answer
                // works once. Closing that sheet leaves this step up.
                try await self.client.signInWithPasskey(
                    mfaCode: code, termsAgreed: terms, thisDeviceOnly: self.passkeyFromHere,
                    answered: self.notePasskey)
            }
            return true
        }
    }

    // MARK: - Restoring a deleted account

    // restoreAccount sends the stopped sign-in again, asking auth to
    // take the person's deletion of their account back.
    public func restoreAccount() async {
        guard case .restorePrompt(var pending) = state else { return }
        pending.restore = true
        let terms = attemptTerms
        let again = pending
        await run(.restore, pending: again, refused: { [weak self] err in
            guard let provider = again.provider?.provider else { return false }
            return self?.providerRefused(err, provider: provider) ?? false
        }) {
            switch again.factorKind {
            case .apple:
                try await self.client.completeSignInWithApple(restore: true)
            case .google:
                guard let google = again.google, let nonce = again.googleNonce else {
                    throw AuthError.malformedRequest
                }
                try await self.client.signInWithGoogle(
                    idToken: google.idToken, nonce: nonce, restore: true, termsAgreed: terms,
                    createAccount: self.attemptCreates)
            case .password:
                guard let password = again.password else { throw AuthError.malformedRequest }
                try await self.client.signInWithPassword(
                    email: again.email, password: password, restore: true, termsAgreed: terms)
            case .github, .x, .claude, .chatgpt:
                guard let provider = again.provider else { throw AuthError.malformedRequest }
                try await self.client.signInWithProvider(
                    provider, restore: true, termsAgreed: terms, createAccount: self.attemptCreates)
            case .magicLink, .passkey:
                throw AuthError.malformedRequest
            }
            return true
        }
    }

    // canRestore: the ways to sign in whose request can ask for the
    // restore.
    private static func canRestore(_ kind: FactorKind) -> Bool {
        kind == .apple || kind == .google || kind == .password || kind.provider != nil
    }

    // MARK: - Setting up an authenticator

    public func beginTOTPEnrolment(accountName: String? = nil) async {
        await run(.enrol, pending: nil) {
            let resp = try await self.client.beginTOTPEnrolment(accountName: accountName)
            self.state = .mfaEnrolPending(enrolment: TOTPEnrolmentArtefacts(
                enrolmentToken: resp.enrolmentToken,
                provisioningURI: resp.provisioningUri,
                secretBase32: resp.secretBase32,
                qrCodePngBase64: resp.qrCodePngBase64
            ))
            return false
        }
    }

    // finishTOTPEnrolment checks the first code. A wrong one leaves
    // the QR code up, so the person tries again without starting over.
    public func finishTOTPEnrolment(code: String) async {
        guard case .mfaEnrolPending(let enrolment) = state else { return }
        await run(.enrol, pending: nil) {
            let resp = try await self.client.finishTOTPEnrolment(
                enrolmentToken: enrolment.enrolmentToken,
                code: code
            )
            self.state = .mfaEnrolDone(recoveryCodes: resp.recoveryCodes)
            return false
        }
    }

    // cancel is the close button. A session this window opened on the
    // way to an agent's approval is reported as it closes. A provider's
    // page still up goes away with it, and signs nobody in.
    public func cancel() {
        cancelled = true
        closings += 1
        client.release(self)
        cancelProviderStep()
        waitingLink = nil
        held = nil
        if !reportSession() { close() }
    }

    // close closes the window without a session: the app's onCancel,
    // else the presenter's own way.
    private func close() {
        if let onCancel {
            onCancel()
        } else {
            hostClose?()
        }
    }

    // finishEnrolment is "Done" under the recovery codes: the
    // authenticator is set up, so the window reports the session it
    // was set up for and is finished. With no session left (signed out
    // meanwhile) it closes as if cancelled, or, where the app gave no
    // onCancel, goes back to the first view so Done never does nothing.
    public func finishEnrolment() {
        guard case .mfaEnrolDone = state else { return }
        if let session = client.session {
            state = .signedIn(session)
            onComplete(session)
        } else if closes {
            close()
        } else {
            entryStep = .first
            state = .entry
        }
    }

    // MARK: - The emailed link

    // didReceiveMagicLinkToken finishes the code step when the person
    // opens the link of the same email on this device instead. With
    // Google's sheet up, or a request under way, the link waits for its
    // end: the window cannot close a sheet that is the app's.
    public func didReceiveMagicLinkToken(_ token: String) async {
        guard case .emailCode(let entry) = state else { return }
        guard activity == nil else {
            waitingLink = (token, entry.email)
            return
        }
        await redeemLink(token, email: entry.email)
    }

    // redeemWaitingLink is for the end of a request: the link opened
    // meanwhile signs in, if the person is still on the code step. A
    // request that led anywhere else took its place.
    private func redeemWaitingLink() {
        guard case .emailCode = state, !cancelled else {
            waitingLink = nil
            return
        }
        guard waitingLink != nil else { return }
        Task { [weak self] in
            guard let self, let link = self.waitingLink else { return }
            self.waitingLink = nil
            await self.redeemLink(link.token, email: link.email)
        }
    }

    // redeemLink never connects what is held. A link says nothing of whose
    // it is: a stranger's, opened here, would connect this person's Apple
    // or Google to the stranger's account. (A typed code is sent with its
    // address.) So it is given up for good unless the link was refused and
    // the code step is still up, in a window not closed meanwhile.
    private func redeemLink(_ token: String, email: String) async {
        guard activity == nil, case .emailCode = state else { return }
        let kept = (held: held, finding: finding), attempt = self.attempt, closings = self.closings
        held = nil
        defer {
            if case .emailCode = state, closings == self.closings, !attempt.isDropped {
                held = kept.held
                finding = kept.finding
            }
        }
        let pending = PrimaryPending(factorKind: .magicLink, email: email, magicLinkToken: token)
        attemptMethod = .magicLink
        await run(.code, pending: pending, refused: { [weak self] err in
            self?.codeRefused(err, pending: pending) ?? false
        }) {
            let resp = try await self.asking {
                try await self.client.redeemMagicLink(token: token, termsAgreed: self.attemptTerms)
            }
            // A password-reset link opens no session: the app shows its
            // own reset screen.
            if resp.kind == "password_reset" {
                self.useAnotherWayNow()
                return false
            }
            return true
        }
    }

    private func useAnotherWayNow() {
        expiryTask?.cancel()
        finding = nil
        entryStep = .first
        state = .entry
        error = nil
        attemptTerms = nil
    }

    // MARK: - Running a request

    // run does one request at a time. work returns true when it opened
    // the session. A refusal goes to `refused` first (the step's own
    // reading of it), then to settle.
    private func run(
        _ activity: Activity,
        continuing: Bool = false,
        pending: PrimaryPending?,
        refused: ((AuthError) -> Bool)? = nil,
        _ work: () async throws -> Bool
    ) async {
        // continuing: the caller already holds the activity (Google's
        // sheet, then the request, are one).
        guard self.activity == nil || continuing else { return }
        self.activity = activity
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        let attempt = self.attempt
        defer {
            if !attempt.isDropped {
                self.activity = nil
                attemptEnded()
            }
        }
        do {
            if try await asking(work) {
                try await finish()
            }
        } catch is CancellationError {
            // The window went away.
        } catch {
            let err = AuthScreenViewModel.reading(error)
            dropMailHint()
            if !(error is AuthError) || refused?(err) != true {
                settle(err, pending: pending)
            }
        }
    }

    // dropMailHint: an error takes the hint's place for good, so that it
    // is said once.
    private func dropMailHint() {
        guard case .emailCode(var entry) = state, entry.showsMailHint else { return }
        entry.showsMailHint = false
        state = .emailCode(entry)
    }

    // reading says what went wrong when the failure is not one of
    // auth's own: the keychain refusing to keep the session, a request
    // that did not get through, or something else, which is not called
    // a network failure.
    internal static func reading(_ error: Error) -> AuthError {
        switch error {
        case let err as AuthError:
            return err
        case KeychainStorage.KeychainError.unhandled(let status):
            return .keychain(status: status)
        case let err as URLError:
            return .network(code: err.errorCode)
        default:
            return .unexpectedStatus(status: 0, code: nil)
        }
    }

    private func finish() async throws {
        // Not a session the app or another window opened meanwhile: what is
        // held would be connected to that account.
        guard let session = client.session(openedBy: attempt) else {
            throw AuthError.noSession
        }
        expiryTask?.cancel()
        finding = nil
        // What was last used before stays, after another device's passkey.
        if let attemptMethod, !(attemptMethod == .passkey && passkeyWasElsewhere) {
            lastUsedStore.remember(attemptMethod)
            lastUsed = lastUsedStore.method
        }
        let connected = try await linkHeld(to: session, after: attemptMethod?.factor)
        attemptMethod = nil
        // Signed out, or someone else signed in, while it was linked.
        guard client.session?.principalID == session.principalID else { throw AuthError.noSession }
        if signingInForAgent, place.left {
            // Nobody is there to answer the agent: the app is told of
            // the session now, not when a window that is gone closes.
            signingInForAgent = false
        }
        if signingInForAgent {
            // Signed in on the way to an agent's approval: the window
            // stays, and the app hears of the session when it closes.
            signingInForAgent = false
            unreportedSession = true
            attemptTerms = nil
            await lookUpAgent(afterSignIn: true)
            return
        }
        if let connected, !cancelled, !place.left, !screenIsGone, !nobodyWatches {
            // The app hears of the session when the window closes.
            unreportedSession = true
            attemptTerms = nil
            state = .connected(connected)
            return
        }
        state = .signedIn(session)
        // The app hears of it here: nothing of this sign-in is left to
        // tell.
        attempt = SignInAttempt()
        onComplete(session)
    }

    // MARK: - An identity with no account

    // HeldIdentity is what Apple or Google gave, kept to be linked.
    private struct HeldIdentity {
        let kind: FactorKind
        // When it was given: by the clock that is not set, and by the
        // client's count of sign-outs.
        let uptime: TimeInterval
        let moment: Int
        var apple: AuthClient.PendingApple?
        var google: (idToken: String, nonce: String)?
    }

    private func askAboutIdentity(_ identity: IdentityWithoutAccount, pending: PrimaryPending) {
        expiryTask?.cancel()
        held = nil
        let now = uptime(), moment = client.signInMoment()
        switch pending.factorKind {
        case .apple:
            held = client.takePendingApple().map {
                HeldIdentity(kind: .apple, uptime: now, moment: moment, apple: $0)
            }
        case .google:
            if let google = pending.google, let nonce = pending.googleNonce {
                held = HeldIdentity(
                    kind: .google, uptime: now, moment: moment, google: (google.idToken, nonce))
            }
        default:
            break
        }
        state = .identityPrompt(IdentityPrompt(pending: pending, identity: identity))
        // From the code step too this is a step on.
        goesBack = false
    }

    // offersFinding: the question's link is "Find it", which only simple
    // has; else it is "Sign in".
    func offersFinding(_ prompt: IdentityPrompt, in layout: AuthScreenLayout) -> Bool {
        layout == .simple && canFindAccount(prompt)
    }

    // offersGoogle: "Continue with Google" is under the code, in simple.
    func offersGoogle(_ entry: EmailCodeEntry, in layout: AuthScreenLayout) -> Bool {
        layout == .simple && entry.offersGoogle
    }

    // canFindAccount: "Find it" has an email to ask for.
    public func canFindAccount(_ prompt: IdentityPrompt) -> Bool {
        !prompt.identity.accountExists && (offers(.magicLink) || offers(.password))
    }

    // findAccount is "Find it": the step then asks for the email
    // the person used before. What Apple or Google gave stays held.
    public func findAccount() {
        guard case .identityPrompt(var prompt) = state, activity == nil, canFindAccount(prompt) else { return }
        view = .signIn
        // The other email: not one typed before.
        email = ""
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        prompt.findsAccount = true
        state = .identityPrompt(prompt)
    }

    // waysToFind are the ways under that email, for an account whose email
    // the person does not know: all but the one just used, which has no
    // account, and the agent, which is no way in.
    public func waysToFind(_ prompt: IdentityPrompt) -> [AuthScreenMethod] {
        let used = AuthScreenMethod(prompt.pending.factorKind)
        return orderedWays.filter { !$0.isEmail && $0 != .agent && $0 != used }
    }

    // submitOtherEmail emails that address a code, or, in a project with
    // passwords alone, asks for its password.
    public func submitOtherEmail() async {
        guard let question = questionLeft, activity == nil, !trimmedEmail.isEmpty else { return }
        if offersEmailCode {
            await continueWithEmail()
        } else if AuthScreenViewModel.looksLikeEmail(trimmedEmail) {
            leaveToEntry(step: .password)
            finding = question
        } else {
            error = nil
            entryProblem = .invalidEmail
        }
    }

    // questionLeft is the question on screen, when the person is finding
    // their account from it.
    private var questionLeft: IdentityPrompt? {
        guard case .identityPrompt(let prompt) = state, prompt.findsAccount else { return nil }
        return prompt
    }

    // backToTheQuestion is Back while the person is finding their
    // account: to the email they typed, and from there to the question.
    // What is held stays so. False when they are not finding it.
    private func backToTheQuestion() -> Bool {
        if var prompt = questionLeft {
            prompt.findsAccount = false
            state = .identityPrompt(prompt)
        } else if let finding {
            expiryTask?.cancel()
            self.finding = nil
            attemptTerms = nil
            state = .identityPrompt(finding)
        } else {
            return false
        }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        return true
    }

    // waysBack are the ways into the account that holds the same address
    // which this window can offer: at most two, then the password or the
    // emailed code. The way just used is not one: it opened no account.
    public func waysBack(_ prompt: IdentityPrompt) -> [AuthScreenMethod] {
        guard prompt.identity.accountExists else { return [] }
        let offered = orderedWays(for: .signIn)
        let known = prompt.identity.methods.compactMap(AuthScreenMethod.init(method:))
        let used = AuthScreenMethod(prompt.pending.factorKind)
        let others = known.filter {
            !$0.isEmail && $0 != .agent && $0 != used && offered.contains($0)
        }.prefix(2)
        guard prompt.identity.email != nil else { return Array(others) }
        if known.contains(.magicLink) && offers(.magicLink) { return others + [.magicLink] }
        if known.contains(.password) && showsPassword { return others + [.password] }
        return Array(others)
    }

    // connectsIdentity: signing in another way links this one too. A
    // GitHub, X, Claude or ChatGPT sign-in cannot be linked afterwards.
    public func connectsIdentity(_ prompt: IdentityPrompt) -> Bool {
        prompt.pending.factorKind == .apple || prompt.pending.factorKind == .google
    }

    // signInAnotherWay goes to the first screen and keeps what Apple or
    // Google gave, to link it to the account the person then opens.
    public func signInAnotherWay() {
        guard case .identityPrompt = state, activity == nil else { return }
        view = .signIn
        leaveToEntry(step: .first)
    }

    // signInBefore signs in the way the existing account is signed in to.
    public func signInBefore(with way: AuthScreenMethod) async {
        guard case .identityPrompt(let prompt) = state, activity == nil else { return }
        view = .signIn
        switch way {
        case .apple: await signInWithApple()
        case .google: await signInWithGoogle()
        case .github, .x, .claude, .chatgpt:
            if let provider = way.provider { await signInWithProvider(provider) }
        case .passkey:
            // The first screen says so when this device has no passkey.
            leaveToEntry(step: .first)
            await signInWithPasskey()
        case .magicLink:
            guard let address = prompt.identity.email else { return }
            email = address
            await continueWithEmail()
        case .password:
            guard let address = prompt.identity.email else { return }
            email = address
            leaveToEntry(step: .password)
        case .agent:
            signInAnotherWay()
        }
    }

    // createAccountForIdentity is "Create account": the same sign-in
    // again, now to make the account. The step says that this agrees to
    // the project's terms.
    public func createAccountForIdentity() async {
        guard case .identityPrompt(let prompt) = state, activity == nil else { return }
        let pending = prompt.pending
        cancelled = false
        attemptMethod = AuthScreenMethod(pending.factorKind)
        attemptCreates = true
        attemptTerms = terms?.version
        let agreed = attemptTerms
        if let apple = held?.apple { client.setPendingApple(apple) }
        // Nothing is linked to the new account. A failure leaves the
        // person on this step, with the other ways out as they were.
        let kept = held
        held = nil
        defer { if case .identityPrompt = state { held = kept } }
        await run(.createAccount, pending: pending, refused: { [weak self] err in
            guard let provider = pending.provider?.provider else {
                return self?.identityExpired(err) ?? false
            }
            return self?.providerRefused(err, provider: provider) ?? false
        }) {
            switch pending.factorKind {
            case .apple:
                try await self.client.completeSignInWithApple(createAccount: true, termsAgreed: agreed)
            case .google:
                guard let google = pending.google, let nonce = pending.googleNonce else {
                    throw AuthError.malformedRequest
                }
                try await self.client.signInWithGoogle(
                    idToken: google.idToken, nonce: nonce, termsAgreed: agreed, createAccount: true)
            default:
                guard let provider = pending.provider else { throw AuthError.malformedRequest }
                try await self.client.signInWithProvider(provider, termsAgreed: agreed, createAccount: true)
            }
            return true
        }
    }

    // identityExpired: the person read the question for longer than
    // Apple's or Google's answer is good for. They sign in again, from
    // the first screen.
    private func identityExpired(_ err: AuthError) -> Bool {
        guard err == .appleTokenInvalid || err == .googleTokenInvalid else { return false }
        useAnotherWayNow()
        error = err
        return true
    }

    // An identity is linked for as long after it was given, and the
    // sign-in waits this long for it.
    private static let heldLifetime: TimeInterval = 10 * 60
    private static let linkPatience: Duration = .seconds(8)

    // linkHeld connects the held identity to the account just opened with
    // `used`. Two accounts of one provider are not connected this way: the
    // window cannot tell them from the same one. A failure is no matter of the sign-in's: the person can add
    // the identity on their account page.
    private func linkHeld(to session: Session, after used: FactorKind?) async throws -> ConnectedIdentity? {
        guard let held else { return nil }
        self.held = nil
        guard let used, used != held.kind,
              uptime() - held.uptime < AuthScreenViewModel.heldLifetime,
              !client.wasSignedOut(since: held.moment),
              client.session?.principalID == session.principalID else { return nil }
        let client = self.client, attempt = self.attempt
        let link = Task {
            if let apple = held.apple {
                _ = try await client.linkApple(identityToken: apple.identityToken, nonce: apple.nonce)
            } else if let google = held.google {
                _ = try await client.linkGoogle(idToken: google.idToken, nonce: google.nonce)
            }
        }
        let patience = Task {
            try await Task.sleep(for: AuthScreenViewModel.linkPatience)
            link.cancel()
        }
        defer { patience.cancel() }
        do {
            try await asking { try await link.value }
        } catch {
            if attempt.isDropped { throw CancellationError() }
            return nil
        }
        return ConnectedIdentity(before: used, added: held.kind)
    }

    // finishConnected is "Done" on "Google is connected".
    public func finishConnected() {
        guard case .connected = state else { return }
        closeAfterAgent()
    }

    // MARK: - Connecting an agent

    // connectAgent is the Agent row: it opens the step where the
    // person types the code their agent shows.
    public func connectAgent() {
        guard case .entry = state, activity == nil, mode != .mfaEnrol else { return }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        state = .agentCode
    }

    // agentCodeChanged takes what the code field now holds, cleans it
    // (letters only, upper case, eight at most) and keeps it. Typing
    // never sends it: Continue does.
    public func agentCodeChanged(to raw: String) {
        guard case .agentCode = state else { return }
        guard activity == nil else {
            // The code is being looked up; the field stays live and
            // what is typed meanwhile is dropped.
            objectWillChange.send()
            return
        }
        let typed = AgentUserCode(raw)
        if typed.formatted != raw {
            // The field holds more than the code; drawing again shows
            // the cleaned text.
            objectWillChange.send()
        }
        guard typed != agentCode else { return }
        agentCode = typed
        if error == .agentUserCodeInvalid {
            error = nil
        }
    }

    // continueWithAgentCode looks the code up for the signed-in
    // person and shows what the agent asks for. With nobody signed in
    // it keeps the code and shows the Sign in view; the approval
    // follows the sign-in.
    public func continueWithAgentCode() async {
        guard case .agentCode = state, activity == nil, agentCode.isComplete else { return }
        await lookUpAgent(afterSignIn: false)
    }

    private func lookUpAgent(afterSignIn: Bool) async {
        // After a sign-in the request that signed in still holds the
        // activity.
        let held = activity, attempt = self.attempt
        if held == nil { activity = .agent }
        defer { if held == nil, !attempt.isDropped { activity = nil } }
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        let refusal: AuthError
        do {
            let (view, required) = try await asking {
                try await client.lookUpAgentRequestWithRequired(userCode: agentCode.letters)
            }
            // Which account is about to be opened to the agent. An
            // account without an address, or one that cannot be read
            // now, shows none.
            let account = (try? await client.listSignInMethods())?.first { $0.kind == "email" }?.email
            if attempt.isDropped { return }
            agentRequestUptime = uptime()
            agentRequestLifetime = TimeInterval(max(0, view.expiresIn))
            state = .agentApproval(AgentApproval(view, required: required, account: account))
            scheduleAgentExpiry()
            return
        } catch let err as AuthError {
            refusal = err
        } catch is CancellationError {
            return
        } catch {
            refusal = AuthScreenViewModel.reading(error)
        }
        state = .agentCode
        switch refusal {
        case .agentUserCodeInvalid:
            // One answer for every wrong code. The field is emptied:
            // typing starts a new code.
            agentCode = AgentUserCode()
            error = refusal
        case _ where !afterSignIn && AuthScreenViewModel.needsSignIn(refusal):
            signInForAgent()
        default:
            error = refusal
        }
    }

    // needsSignIn: nobody is signed in, or the session is over.
    private static func needsSignIn(_ err: AuthError) -> Bool {
        err == .noSession || err == .unauthorized || err.endsSession
    }

    // signInForAgent shows the Sign in view with the agent's code kept.
    private func signInForAgent() {
        expiryTask?.cancel()
        agentSwitchAsked = false
        signingInForAgent = true
        view = .signIn
        error = nil
        entryStep = .first
        // The person may have signed in since the window opened.
        lastUsedAtStart = lastUsed
        state = .entry
    }

    // backToAgentCode leaves the sign-in a person began for an agent
    // and shows the code again.
    public func backToAgentCode() {
        // While a provider's page is up, Back leaves the page.
        if waitsForProvider {
            cancelProviderStep()
            return
        }
        guard signingInForAgent, case .entry = state, activity == nil else { return }
        signingInForAgent = false
        error = nil
        entryProblem = nil
        noPasskeyHere = false
        attemptTerms = nil
        entryStep = .first
        state = .agentCode
    }

    // agentLeave is what the link under the code offers: the Sign in
    // view for someone not signed in, closing the window otherwise,
    // and nothing where the window cannot close itself.
    public var agentLeave: AgentLeave? {
        if client.session != nil {
            return .cancel
        }
        if mode == .connectAgent {
            return closes ? .cancel : nil
        }
        return .anotherWay
    }

    // leaveAgent is that link.
    public func leaveAgent() {
        guard case .agentCode = state, activity == nil, let leave = agentLeave else { return }
        agentCode = AgentUserCode()
        error = nil
        switch leave {
        case .anotherWay:
            // The Agent button may have been behind "Other ways".
            if entryStep != .otherWays { entryStep = .first }
            state = .entry
        case .cancel:
            closeAfterAgent()
        }
    }

    // setAgentTool turns one of the agent's permissions on or off on
    // the approval. Every permission starts on; a required one stays.
    public func setAgentTool(_ pattern: String, on: Bool) {
        guard case .agentApproval(var approval) = state, activity == nil else { return }
        approval.setTool(pattern, on: on)
        approval.changed = false
        if error == .agentToolsInvalid { error = nil }
        state = .agentApproval(approval)
    }

    // askSwitchAccount is "Switch account" on the approval. Answering
    // as someone else means signing this account out of the app, so
    // the step first says so and asks; nothing is signed out yet.
    public func askSwitchAccount() {
        guard case .agentApproval = state, activity == nil else { return }
        agentSwitchAsked = true
    }

    // cancelSwitchAccount is "Cancel" under that question.
    public func cancelSwitchAccount() {
        agentSwitchAsked = false
    }

    // switchAccountForAgent is "Sign out" under that question: it
    // signs the person out (the app sees auth.session go) and shows
    // the sign-in with the agent's code kept, so another account can
    // answer it. Without the question having been asked it does
    // nothing.
    public func switchAccountForAgent() async {
        guard case .agentApproval = state, activity == nil, agentSwitchAsked else { return }
        activity = .agent
        let attempt = self.attempt
        try? await client.signOut()
        guard !attempt.isDropped else { return }
        activity = nil
        agentSwitchAsked = false
        unreportedSession = false
        signInForAgent()
    }

    public func allowAgent() async {
        await answerAgent(allow: true)
    }

    public func denyAgent() async {
        await answerAgent(allow: false)
    }

    // answerAgent sends the person's answer. Nothing calls it but the
    // step's two buttons.
    private func answerAgent(allow: Bool) async {
        guard case .agentApproval(var approval) = state, activity == nil else { return }
        if allow && (approval.blocked != nil || approval.granted.isEmpty) { return }
        if expireAgentIfDue() { return }
        activity = allow ? .agentAllow : .agentDeny
        error = nil
        let attempt = self.attempt
        defer { if !attempt.isDropped { activity = nil } }
        let refusal: AuthError
        do {
            // `tools` goes only when something was turned off, so a
            // plain Allow is the request it always was.
            let left = allow && !approval.declined.isEmpty ? approval.granted.map(\.pattern) : nil
            let answer = try await asking {
                try await client.answerAgentRequest(userCode: agentCode.letters, allow: allow, tools: left)
            }
            let connected = allow && answer.status == "approved"
            concludeAgent(
                connected ? .connected(name: approval.name) : .denied,
                declined: connected ? approval.tools.filter { !approval.isOn($0) } : [])
            return
        } catch let err as AuthError {
            refusal = err
        } catch is CancellationError {
            return
        } catch {
            refusal = AuthScreenViewModel.reading(error)
        }
        switch refusal {
        case .agentUserCodeInvalid:
            // Answered elsewhere, or past its ten minutes.
            concludeAgent(.expired)
        case .agentSecondFactorNeeded:
            approval.blocked = .secondFactorNeeded
            state = .agentApproval(approval)
        case .agentTermsNotAgreed:
            await showTermsForAgent(approval)
        case .agentToolsInvalid:
            await refreshAgentRequest(after: approval)
        case _ where AuthScreenViewModel.needsSignIn(refusal):
            signInForAgent()
        default:
            error = refusal
        }
    }

    // refreshAgentRequest answers E_AUTH_AGENT_TOOLS_INVALID: what the
    // person left ticked no longer fits what the agent asks for (the
    // project's permissions changed while the step was open). The
    // request is still open, so it is looked up again and its ticks
    // drawn anew, with what the person turned off kept where it still
    // can be, and the step says the permissions changed. A choice
    // refused a second time for the same list cannot be made here at
    // all: the ticks lock, and Allow sends the request as asked.
    private func refreshAgentRequest(after earlier: AgentApproval) async {
        do {
            let (view, required) = try await asking {
                try await client.lookUpAgentRequestWithRequired(userCode: agentCode.letters)
            }
            var fresh = AgentApproval(view, required: required, account: earlier.account).keeping(earlier)
            if earlier.changed && fresh.tools == earlier.tools && fresh.declined == earlier.declined {
                fresh = AgentApproval(view, required: nil, account: earlier.account)
                fresh.blocked = earlier.blocked
            }
            fresh.changed = true
            agentRequestUptime = uptime()
            agentRequestLifetime = TimeInterval(max(0, view.expiresIn))
            state = .agentApproval(fresh)
            scheduleAgentExpiry()
        } catch AuthError.agentUserCodeInvalid {
            concludeAgent(.expired)
        } catch is CancellationError {
            return
        } catch {
            let refusal = AuthScreenViewModel.reading(error)
            if AuthScreenViewModel.needsSignIn(refusal) {
                signInForAgent()
            } else {
                self.error = refusal
            }
        }
    }

    // showTermsForAgent shows the project's current terms to a
    // signed-in person who must agree before they can allow an agent.
    private func showTermsForAgent(_ approval: AgentApproval) async {
        do {
            let status = try await asking { try await client.termsStatus() }
            guard let version = status.termsVersion, !version.isEmpty else {
                error = .agentTermsNotAgreed
                return
            }
            agentTermsReturn = approval
            state = .terms(TermsPrompt(
                ticket: "",
                terms: ProjectTerms(version: version, termsURL: status.termsUrl, privacyURL: status.privacyUrl),
                newAccount: false))
        } catch is CancellationError {
            return
        } catch {
            self.error = .agentTermsNotAgreed
        }
    }

    private func scheduleAgentExpiry() {
        expiryTask?.cancel()
        let left = agentRequestLifetime - (uptime() - agentRequestUptime)
        guard left > 0 else {
            expireAgentIfDue()
            return
        }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.expireAgentIfDue()
        }
    }

    // expireAgentIfDue ends the approval as "Code expired" once the
    // request is older than the server said it would last, measured
    // on the clock that cannot be set. Returns true when it is.
    @discardableResult
    internal func expireAgentIfDue() -> Bool {
        guard case .agentApproval = state else { return false }
        guard uptime() - agentRequestUptime >= agentRequestLifetime else { return false }
        concludeAgent(.expired)
        return true
    }

    private func concludeAgent(_ outcome: AgentConnectOutcome, declined: [AgentTool] = []) {
        expiryTask?.cancel()
        agentSwitchAsked = false
        agentDeclined = declined
        agentCode = AgentUserCode()
        agentTermsReturn = nil
        error = nil
        state = .agentDone(outcome)
        onAgentOutcome?(outcome)
    }

    // enterAnotherAgentCode is the link under "Code expired".
    public func enterAnotherAgentCode() {
        guard case .agentDone = state else { return }
        state = .agentCode
    }

    // finishAgent is "Done" on the last step.
    public func finishAgent() {
        guard case .agentDone = state else { return }
        closeAfterAgent()
    }

    // closeAfterAgent finishes the window: with the session when
    // there is one, as after a sign-in; else as if cancelled, or,
    // where the app gave no onCancel, back at the first view.
    private func closeAfterAgent() {
        // Someone else may have signed in since this window did.
        if let session = unreportedSession ? client.session(openedBy: attempt) : client.session {
            unreportedSession = false
            state = .signedIn(session)
            onComplete(session)
        } else if closes {
            close()
        } else {
            entryStep = .first
            state = mode == .connectAgent ? .agentCode : .entry
        }
    }

    // closeSignedIn is "Done" on the "You're signed in" step, which
    // shows only while the app has not closed the window from
    // onComplete. The app has heard onComplete, so it never hears
    // onCancel here: Done closes the window only where its presenter
    // can (hostClose), and is not shown otherwise.
    public func closeSignedIn() {
        guard case .signedIn = state else { return }
        hostClose?()
    }

    // swipedAway is a swipe down on a sheet the app closes itself: the
    // X, or on the last steps, which have none, their "Done".
    func swipedAway() {
        switch state {
        case .signedIn: closeSignedIn()
        case .agentDone: finishAgent()
        case .connected: finishConnected()
        default: cancel()
        }
    }

    // holdsSheet: a swipe down must not close the iPhone's sheet. The
    // recovery codes are shown once, "Done" is their way out, and they
    // are on their way while the authenticator is being set up.
    var holdsSheet: Bool {
        if activity == .enrol { return true }
        if case .mfaEnrolDone = state { return true }
        return false
    }

    // canCloseSignedIn: "Done" has something to do.
    public var canCloseSignedIn: Bool { hostClose != nil }

    // MARK: - The step on screen

    // stepID names the step on screen. A change of it turns the card
    // over (or cross-fades).
    public var stepID: String {
        switch state {
        case .entry:
            if mode == .mfaEnrol { return "enrolStart" }
            switch entryStep {
            case .first: return "entry"
            case .otherWays: return "otherWays"
            case .password: return "password"
            }
        case .emailCode(let entry): return entry.phase == .noAccount ? "noAccount" : "code"
        case .terms: return "terms"
        case .mfaPrompt: return "mfa"
        case .restorePrompt: return "restore"
        case .identityPrompt(let prompt): return prompt.findsAccount ? "findAccount" : "identity"
        case .connected: return "connected"
        case .mfaEnrolPending: return "enrol"
        case .mfaEnrolDone: return "codes"
        case .signedIn: return "done"
        case .agentCode: return "agentCode"
        case .agentApproval: return "agentApproval"
        case .agentDone: return "agentDone"
        }
    }

    // stepRank orders the steps as a person meets them, so the card
    // knows which way to turn.
    private var stepRank: Int {
        switch state {
        case .entry:
            let base = signingInForAgent ? 10 : 0
            switch entryStep {
            case .first: return base
            case .otherWays: return base + 1
            case .password: return base + 4
            }
        case .identityPrompt(let prompt): return (signingInForAgent ? 10 : 0) + (prompt.findsAccount ? 3 : 2)
        case .emailCode: return signingInForAgent ? 15 : 5
        case .mfaPrompt: return signingInForAgent ? 16 : 6
        case .restorePrompt: return signingInForAgent ? 17 : 7
        case .connected: return 39
        case .terms: return agentTermsReturn != nil ? 22 : (signingInForAgent ? 18 : 8)
        case .mfaEnrolPending: return 1
        case .mfaEnrolDone: return 2
        case .agentCode: return 2
        case .agentApproval: return 20
        case .agentDone: return 30
        case .signedIn: return 40
        }
    }

    private func noteStep() {
        let rank = stepRank
        guard rank != lastRank else { return }
        goesBack = rank < lastRank
        lastRank = rank
    }

    // settle reads a refusal: a next step the server asks for, a sheet
    // the person closed, or an error to show where they are.
    private func settle(_ err: AuthError, pending: PrimaryPending?) {
        switch err {
        case .termsRequired(let required):
            expiryTask?.cancel()
            keepQuestion()
            state = .terms(TermsPrompt(
                ticket: required.ticket, terms: required.terms, newAccount: required.newAccount))
        case .mfaRequired:
            if let pending {
                expiryTask?.cancel()
                keepQuestion()
                state = .mfaPrompt(pending: pending)
            } else {
                error = err
            }
        case .principalDeletionPending:
            if let pending, !pending.restore, AuthScreenViewModel.canRestore(pending.factorKind) {
                keepQuestion()
                state = .restorePrompt(pending: pending)
            } else {
                error = err
            }
        case .identityHasNoAccount(let identity):
            if let pending {
                askAboutIdentity(identity, pending: pending)
            } else {
                error = err
            }
        case .appleSignInCancelled, .passkeyCancelled, .googleSignInCancelled, .providerSignInCancelled:
            break
        default:
            error = err
        }
    }

    // keepQuestion: a way under "Find it" leads to a step that asks for
    // more, and Back from that returns to "Find it".
    private func keepQuestion() {
        if let question = questionLeft { finding = question }
    }

    // Test-only pokers, so the rendering tests can show any step
    // without a network round-trip.
    internal func setCodeForTesting(_ digits: String) {
        self.code = digits
    }

    internal func setAgentForTesting(offered: Bool, docURL: String?, code: String = "", signingIn: Bool = false) {
        self.offersAgent = offered
        self.agentDocURL = docURL
        self.agentCode = AgentUserCode(code)
        self.signingInForAgent = signingIn
    }

    internal func setStateForTesting(_ s: State) {
        self.state = s
    }

    internal func setErrorForTesting(_ e: AuthError?) {
        self.error = e
    }

    // A failure of one of the first screen's buttons.
    internal func setErrorForTesting(_ e: AuthError, of way: AuthScreenMethod) {
        self.attemptMethod = way
        self.error = e
    }

    internal func setActivityForTesting(_ a: Activity?) {
        self.activity = a
    }

    internal func setOptionsForTesting(methods: Set<FactorKind>?, terms: ProjectTerms?) {
        self.methods = methods
        self.terms = terms
    }

    internal func setEntryProblemForTesting(_ p: EntryProblem?) {
        self.entryProblem = p
    }

    internal func setViewForTesting(_ v: AuthScreenView) {
        // The one screen of the circles layout has no Sign up view.
        guard !(mergesSignUp && v == .signUp) else { return }
        self.view = v
    }

    internal func setEntryStepForTesting(_ step: EntryStep) {
        self.entryStep = step
    }

    internal func setNoPasskeyHereForTesting() {
        self.noPasskeyHere = true
    }

    internal func setLookForTesting(_ look: SignInLook?, order: [AuthScreenMethod] = []) {
        self.look = look
        self.serverOrder = order
    }

    internal func setLastUsedForTesting(_ method: AuthScreenMethod?) {
        self.lastUsed = method
        self.lastUsedAtStart = method
    }

    internal func setAgentDeclinedForTesting(_ tools: [AgentTool]) {
        self.agentDeclined = tools
    }

    internal func setAgentSwitchAskedForTesting(_ asked: Bool) {
        self.agentSwitchAsked = asked
    }

    private func registerMagicLinkObserver() {
        // Only this view model's AuthClient: two clients in one app
        // must not hand each other's links around.
        linkObserver.token = NotificationCenter.default.addObserver(
            forName: AuthClient.magicLinkReceivedNotification,
            object: client,
            queue: nil
        ) { [weak self] note in
            guard let self else { return }
            guard let token = note.userInfo?[AuthClient.magicLinkTokenKey] as? String else { return }
            Task { @MainActor [weak self] in
                await self?.didReceiveMagicLinkToken(token)
            }
        }
    }
}

// NotificationObserver removes its observer when it goes, or is given
// another, so the view
// model needs no deinit that reads main-actor state.
internal final class NotificationObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: NSObjectProtocol?

    var token: NSObjectProtocol? {
        get { lock.withLock { stored } }
        set {
            let before = lock.withLock {
                defer { stored = newValue }
                return stored
            }
            if let before { NotificationCenter.default.removeObserver(before) }
        }
    }

    deinit {
        if let stored {
            NotificationCenter.default.removeObserver(stored)
        }
    }
}

// The recovery codes are shown once, in the window. Printing the state
// that carries them shows none; the other cases print what they hold,
// which redacts itself.
extension AuthScreenViewModel.State: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .entry: return "entry"
        case .emailCode(let entry): return "emailCode(\(entry.email), \(entry.phase))"
        case .terms(let prompt): return "terms(\(prompt))"
        case .mfaPrompt(let pending): return "mfaPrompt(\(pending))"
        case .restorePrompt(let pending): return "restorePrompt(\(pending))"
        case .identityPrompt(let prompt): return "identityPrompt(\(prompt.pending.factorKind))"
        case .connected(let c): return "connected(\(c.added))"
        case .mfaEnrolPending(let enrolment): return "mfaEnrolPending(\(enrolment))"
        case .mfaEnrolDone(let codes): return "mfaEnrolDone(recoveryCodes: \(codes.count), redacted)"
        case .signedIn(let session): return "signedIn(\(session))"
        case .agentCode: return "agentCode"
        case .agentApproval(let approval): return "agentApproval(\(approval.agentID) \(approval.agentVersion))"
        case .agentDone(let outcome): return "agentDone(\(outcome))"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
