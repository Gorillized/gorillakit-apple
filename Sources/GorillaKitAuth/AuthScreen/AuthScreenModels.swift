import Foundation

// FactorKind identifies the authentication factors AuthScreen knows
// how to render. The enum is the ordered key — when a consumer passes
// `enabledFactors`, factor-selection buttons render in the iteration
// order defined here so the UI is stable across launches.
public enum FactorKind: String, CaseIterable, Sendable, Hashable {
    case apple
    case passkey
    case magicLink
    case password

    public static let all: Set<FactorKind> = Set(FactorKind.allCases)
}

// AuthScreenMode is the high-level intent the screen renders for. The
// factor-selection UI for sign-in and sign-up is identical at the
// surface — the difference is which copy strings are chosen from the
// localization catalog and which server endpoints the magic-link / OAuth
// callback flows hit. `.mfaEnrol` and `.recovery` are post-sign-in
// flows that bypass factor selection and drop straight into the
// matching factor view.
public enum AuthScreenMode: Equatable, Sendable {
    case signIn
    case signUp
    case mfaEnrol
    case recovery
}

// PrimaryPending captures the information an in-progress primary
// authentication has accumulated by the time the server signals MFA is
// required. The view model holds this so the user can submit a TOTP
// code without re-entering the primary credential.
public struct PrimaryPending: Equatable, Sendable {
    public let factorKind: FactorKind
    public let email: String
    public let password: String?
    // magicLinkToken is the link waiting for the authenticator code;
    // the server leaves it usable until the code is right.
    public let magicLinkToken: String?

    public init(
        factorKind: FactorKind,
        email: String,
        password: String? = nil,
        magicLinkToken: String? = nil
    ) {
        self.factorKind = factorKind
        self.email = email
        self.password = password
        self.magicLinkToken = magicLinkToken
    }
}
