import Foundation

// AuthScreenLayout is which of the sign-in window's layouts draws:
// `simple`, the small card with one field and the other ways behind
// "Other ways"; `circles`, the same card with a row of round method
// buttons; or `classic`, the tall card with a labelled field and
// full-width buttons. The same steps and rules in all.
public enum AuthScreenLayout: String, Sendable, Equatable, CaseIterable {
    case simple
    case circles
    case classic

    // smallCard: the card of `circles`, which `simple` draws in too: one
    // screen signs in and signs up, and on a Mac the card turns over.
    var smallCard: Bool { self != .classic }
}

// AuthScreenMethod is one thing the first screen offers, as auth names
// it. An ordered list of them is the app's way to say which show and
// in what order (`methodOrder:`); without one the order is the
// project's (`methods` of GET /v1/sign_in_options).
//
// `magicLink` and `password` are both the one Email button; it stands
// where the first of the two is. `agent` is the button that opens
// "Connect an agent"; it shows only in a project that connects agents.
public enum AuthScreenMethod: String, Sendable, Hashable, CaseIterable {
    case apple
    case google
    case github
    case x
    case claude
    case chatgpt
    case passkey
    case magicLink = "magic_link"
    case password
    case agent

    // init(method:) reads a method as auth names it ("magic_link").
    public init?(method: String) {
        self.init(rawValue: method)
    }

    public init(_ kind: FactorKind) {
        switch kind {
        case .apple: self = .apple
        case .google: self = .google
        case .github: self = .github
        case .x: self = .x
        case .claude: self = .claude
        case .chatgpt: self = .chatgpt
        case .passkey: self = .passkey
        case .magicLink: self = .magicLink
        case .password: self = .password
        }
    }

    // factor is the way to sign in behind it; nil for `agent`.
    public var factor: FactorKind? {
        switch self {
        case .apple: return .apple
        case .google: return .google
        case .github: return .github
        case .x: return .x
        case .claude: return .claude
        case .chatgpt: return .chatgpt
        case .passkey: return .passkey
        case .magicLink: return .magicLink
        case .password: return .password
        case .agent: return nil
        }
    }

    // provider is the web page behind the way, for the four that have
    // one.
    public var provider: SignInProvider? { SignInProvider(rawValue: rawValue) }

    // isEmail: one of the two that the Email button stands for.
    public var isEmail: Bool { self == .magicLink || self == .password }
}

// SignInLook is `look` of GET /v1/sign_in_options: how the project
// asks its sign-in window to be drawn. Every field is optional and the
// whole object may be absent. What the app passes in its theme wins
// over it (AuthScreenTheme.resolving).
public struct SignInLook: Codable, Equatable, Sendable {
    // layout is "simple", "circles" or "classic".
    public var layout: String?
    public var appName: String?
    // logoUrl is an https address of a square image.
    public var logoUrl: String?
    // accent and accentDark are #RRGGBB.
    public var accent: String?
    public var accentDark: String?
    // hideCredit is true when the project turned the "Powered by gkit"
    // line under the card off.
    public var hideCredit: Bool?

    private enum CodingKeys: String, CodingKey {
        case hideCredit = "hide_credit"
        case layout
        case appName = "app_name"
        case logoUrl = "logo_url"
        case accent
        case accentDark = "accent_dark"
    }

    public init(
        layout: String? = nil, appName: String? = nil, logoUrl: String? = nil,
        accent: String? = nil, accentDark: String? = nil, hideCredit: Bool? = nil
    ) {
        self.hideCredit = hideCredit
        self.layout = layout
        self.appName = appName
        self.logoUrl = logoUrl
        self.accent = accent
        self.accentDark = accentDark
    }

    // A field of the wrong type is read as absent, not as a failure.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            guard let value = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        layout = text(.layout)
        appName = text(.appName)
        logoUrl = text(.logoUrl)
        accent = text(.accent)
        accentDark = text(.accentDark)
        hideCredit = (try? c.decodeIfPresent(Bool.self, forKey: .hideCredit)) ?? nil
    }

    // layoutValue is the layout, when it names one this window draws; a
    // name it does not know is as none.
    public var layoutValue: AuthScreenLayout? {
        layout.flatMap { AuthScreenLayout(rawValue: $0.lowercased()) }
    }

    // logoURL is the logo's address, when it is https.
    public var logoURL: URL? {
        guard let logoUrl, let url = URL(string: logoUrl), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    // rgb reads "#RRGGBB" (the # may be missing); nil for anything else.
    public static func rgb(_ text: String?) -> UInt32? {
        guard var hex = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt32(hex, radix: 16)
    }
}

// The answer of GET /v1/sign_in_options, read for its look only.
internal struct SignInLookEnvelope: Decodable {
    let look: SignInLook?

    private enum CodingKeys: String, CodingKey { case look }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        look = (try? c.decodeIfPresent(SignInLook.self, forKey: .look)) ?? nil
    }
}

// LastUsedStore remembers, on this device only, the way a person last
// signed in to one project: a line in UserDefaults keyed by the auth
// address and the project. `agent` is never kept.
internal struct LastUsedStore: @unchecked Sendable {
    let defaults: UserDefaults
    let key: String

    init(config: AuthConfig, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.key = "com.gorillakit.auth.lastUsed." + LastUsedStore.project(config)
    }

    // project names one project of one auth address.
    static func project(_ config: AuthConfig) -> String {
        config.baseURL.absoluteString + "|"
            + (config.projectID?.uuidString.lowercased() ?? config.publishableKey ?? "")
    }

    var method: AuthScreenMethod? {
        guard let raw = defaults.string(forKey: key), let method = AuthScreenMethod(rawValue: raw),
              method != .agent else { return nil }
        return method
    }

    func remember(_ method: AuthScreenMethod) {
        guard method != .agent else { return }
        defaults.set(method.rawValue, forKey: key)
    }
}

// LayoutStore remembers, on this device only, the layout a project's
// window was last drawn in, so that the next opening draws it at once.
internal struct LayoutStore: @unchecked Sendable {
    let defaults: UserDefaults
    let key: String

    init(config: AuthConfig, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.key = "com.gorillakit.auth.layout." + LastUsedStore.project(config)
    }

    var layout: AuthScreenLayout? {
        defaults.string(forKey: key).flatMap(AuthScreenLayout.init(rawValue:))
    }

    func remember(_ layout: AuthScreenLayout) {
        defaults.set(layout.rawValue, forKey: key)
    }
}
