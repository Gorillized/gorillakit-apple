import Foundation

// FactorKind names the ways to sign in the sign-in window can offer.
// The order of the cases is the order of the window's rows.
public enum FactorKind: String, CaseIterable, Sendable, Hashable {
    case apple
    // google shows only when the app gives the window a
    // GoogleSignInProvider: the SDK does not carry Google's own SDK.
    case google
    // github, x, claude and chatgpt show only when the app gave
    // AuthConfig a signInReturnURL (see SignInProvider).
    case github
    case x
    case claude
    case chatgpt
    case passkey
    // magicLink is sign-in by email: a six-digit code to type, and
    // where AuthConfig.opensEmailLinks is set a link beside it.
    case magicLink
    case password

    public static let all: Set<FactorKind> = Set(FactorKind.allCases)

    public init(_ provider: SignInProvider) {
        switch provider {
        case .github: self = .github
        case .x: self = .x
        case .claude: self = .claude
        case .chatgpt: self = .chatgpt
        }
    }

    // provider is the web page behind the way to sign in, for the four
    // that have one.
    public var provider: SignInProvider? { SignInProvider(rawValue: rawValue) }

    // init(method:) reads a method as auth names it ("magic_link").
    public init?(method: String) {
        switch method {
        case "apple": self = .apple
        case "google": self = .google
        case "github": self = .github
        case "x": self = .x
        case "claude": self = .claude
        case "chatgpt": self = .chatgpt
        case "passkey": self = .passkey
        case "magic_link": self = .magicLink
        case "password": self = .password
        default: return nil
        }
    }
}

// AuthScreenMode is what the window is opened for. `.signIn` and
// `.signUp` choose the view it opens on; the person can change between
// the two. `.mfaEnrol` sets up an authenticator for the signed-in
// person and shows no sign-in at all. `.connectAgent` connects an AI
// agent.
public enum AuthScreenMode: Equatable, Sendable {
    case signIn
    case signUp
    case mfaEnrol
    // connectAgent opens on the step where a person types the code
    // their AI agent shows, for an app's own "Connect an agent"
    // button. Someone who is not signed in is taken through the sign-in
    // first.
    case connectAgent
}

// AuthScreenView is which of the window's two first views is showing.
public enum AuthScreenView: String, Equatable, Sendable {
    case signIn
    case signUp
}

// GoogleSignInRequest is what the SDK hands the app's Google provider:
// the nonce for this attempt and the project's Google client ids.
public struct GoogleSignInRequest: Sendable, Equatable {
    // nonce is the raw nonce auth checks; hashedNonce is what Google
    // must be given (GoogleSignIn's `nonce:` parameter), so the token
    // works for this attempt only.
    public let nonce: String
    public let hashedNonce: String
    // clientIDs are the project's Google client ids, when auth has
    // told the window (see AuthClient.signInOptions); the token's
    // audience must be one of them.
    public let clientIDs: [String]

    public init(nonce: String, hashedNonce: String, clientIDs: [String]) {
        self.nonce = nonce
        self.hashedNonce = hashedNonce
        self.clientIDs = clientIDs
    }
}

// GoogleCredential is the provider's answer: Google's ID token, made
// with request.hashedNonce. The window sends it to auth with the raw
// nonce it made itself.
public struct GoogleCredential: Sendable, Equatable {
    public let idToken: String

    public init(idToken: String) {
        self.idToken = idToken
    }
}

// Printing a credential, or anything that carries one, shows no token.
extension GoogleCredential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "GoogleCredential(idToken: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

// GoogleSignInProvider is how an app lends the window Sign in with
// Google: it runs Google's own SDK (which this package does not depend
// on) with request.hashedNonce and returns the ID token. Throw CancellationError, or
// AuthError.googleSignInCancelled, when the person closes Google's
// sheet; any other error is shown as a failed Google sign-in.
public typealias GoogleSignInProvider = @MainActor @Sendable (GoogleSignInRequest) async throws -> GoogleCredential

// PrimaryPending is a sign-in that stopped for a second step (the
// authenticator code, or restoring a deleted account), with what is
// needed to send it again.
public struct PrimaryPending: Equatable, Sendable {
    public let factorKind: FactorKind
    public let email: String
    public let password: String?
    // magicLinkToken is the link waiting for the authenticator code;
    // the server leaves it usable until the code is right.
    public let magicLinkToken: String?
    // emailCode is the six-digit code waiting for the authenticator
    // code.
    public let emailCode: String?
    // google is the Google token of the attempt, and googleNonce the
    // raw nonce it was made for.
    public let google: GoogleCredential?
    public let googleNonce: String?
    // provider is what the person came back from a provider's page
    // with.
    public let provider: ProviderCredential?
    // restore is true once the person chose to restore their account.
    public var restore: Bool

    public init(
        factorKind: FactorKind,
        email: String,
        password: String? = nil,
        magicLinkToken: String? = nil,
        emailCode: String? = nil,
        google: GoogleCredential? = nil,
        googleNonce: String? = nil,
        restore: Bool = false,
        provider: ProviderCredential? = nil
    ) {
        self.factorKind = factorKind
        self.email = email
        self.password = password
        self.magicLinkToken = magicLinkToken
        self.emailCode = emailCode
        self.google = google
        self.googleNonce = googleNonce
        self.provider = provider
        self.restore = restore
    }
}

// A pending sign-in holds a password, a code or a token. Printing it,
// or a state that carries it, shows none of them.
extension PrimaryPending: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "PrimaryPending(\(factorKind), restore: \(restore))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["factorKind": factorKind, "restore": restore])
    }
}

// EmailCodeEntry is the "Check your email" step.
public struct EmailCodeEntry: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        // entering: waiting for the six digits.
        case entering
        // wrong: the server refused the code.
        case wrong
        // expired: the code is older than it lasts (15 minutes).
        case expired
        // noAccount: the code is right and the address has no account.
        // The step is "Create your account", which offers to make one.
        case noAccount
    }

    public let email: String
    public var sentAt: Date
    public var phase: Phase
    // resent is true after "Send a new code" sent one.
    public var resent: Bool
    // mailService is who holds the address's mail (see
    // AuthClient.requestMagicLink).
    public var mailService: String?
    // showsMailHint is true once the step says where else to look for
    // the email.
    public var showsMailHint: Bool
    // offersGoogle: the address is a Gmail one and the window signs in
    // with Google, so the `simple` layout offers that beside the code.
    public internal(set) var offersGoogle = false
    // findsAccount: the code is to an email the person says they have an
    // account with. With no account there, none is made.
    public internal(set) var findsAccount = false

    public init(
        email: String, sentAt: Date, phase: Phase = .entering, resent: Bool = false,
        mailService: String? = nil, showsMailHint: Bool = false
    ) {
        self.email = email
        self.sentAt = sentAt
        self.phase = phase
        self.resent = resent
        self.mailService = mailService
        self.showsMailHint = showsMailHint
    }
}

// TermsPrompt is the terms step: the server stopped a sign-in until
// the person agrees to the project's terms.
public struct TermsPrompt: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case asking
        // changed: the terms changed while the step was open; `terms`
        // are the new ones and the box is unticked again.
        case changed
        // timedOut: the ticket is used or too old. Only "Start again"
        // is offered.
        case timedOut
    }

    public var ticket: String
    public var terms: ProjectTerms
    // newAccount is true for a person signing up, false for one whose
    // account agreed to an older version.
    public var newAccount: Bool
    public var ticked: Bool
    public var phase: Phase

    public init(ticket: String, terms: ProjectTerms, newAccount: Bool, ticked: Bool = false, phase: Phase = .asking) {
        self.ticket = ticket
        self.terms = terms
        self.newAccount = newAccount
        self.ticked = ticked
        self.phase = phase
    }
}

// The terms ticket finishes a sign-in, so printing a prompt, or a state
// that carries it, does not show it.
extension TermsPrompt: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "TermsPrompt(version: \(terms.version), newAccount: \(newAccount), ticked: \(ticked), phase: \(phase))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: [
            "version": terms.version, "newAccount": newAccount, "ticked": ticked, "phase": phase,
        ])
    }
}

// The key of an authenticator being set up is shown to its person on
// the screen, and to no log.
extension AuthScreenViewModel.TOTPEnrolmentArtefacts:
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "TOTPEnrolmentArtefacts(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

// IdentityPrompt is the step that asks before an account is made for an
// Apple, Google or provider account nobody signed up with.
public struct IdentityPrompt: Equatable, Sendable {
    // pending is the sign-in that waits for the answer.
    public let pending: PrimaryPending
    public let identity: IdentityWithoutAccount
    // findsAccount: the person pressed "Find it" and is asked
    // for the email they used before.
    public internal(set) var findsAccount = false

    public init(pending: PrimaryPending, identity: IdentityWithoutAccount) {
        self.pending = pending
        self.identity = identity
    }
}

// ConnectedIdentity is the last step after the person signed in the way
// they used before: the new one now opens the same account.
public struct ConnectedIdentity: Equatable, Sendable {
    public let before: FactorKind
    public let added: FactorKind

    public init(before: FactorKind, added: FactorKind) {
        self.before = before
        self.added = added
    }
}
