import Foundation

// Per-instance configuration for AuthClient.
//
// The simplest way to build one is from the project's config document,
// the gkit.json the gkit host returns when a project is made (see
// `AuthConfig(document:)` and `AuthConfig.load(resource:bundle:)`): it
// names where auth is, the project, its publishable key, its sign-in
// methods and its passkey domain.
//
// baseURL points at the gkit-auth deployment. publishableKey is the
// project's publishable key (`gk_pub_…`), sent with every request so
// auth answers in the app's project; a host that requires project keys
// refuses requests without it. It is not a secret.
//
// appleServiceID is informational: Sign in with Apple on iOS and macOS
// uses the app's own bundle id, which is what the project's settings
// list as its Apple audience. Leave it empty.
//
// keychainService scopes the SDK's keychain items so multiple gkit-auth
// SDKs hosted in the same app (different projects) don't collide;
// keychainAccessGroup, when set, enables shared-keychain access
// between an app and its extensions.
//
// refreshLeeway is the seconds-before-`exp` boundary at which getToken()
// proactively refreshes — defaults to 60s per the issue spec.
public struct AuthConfig: Sendable {
    public let baseURL: URL
    public let appleServiceID: String
    // webAuthnRPID is the relying-party identifier the iOS-side
    // ASAuthorizationPlatformPublicKeyCredentialProvider requires —
    // the effective domain of gkit-auth (no scheme). Empty when the
    // app does not use passkey sign-in.
    public let webAuthnRPID: String
    // publishableKey is the project's publishable key, sent as the
    // Gkit-Project-Key header with every request the SDK makes to auth.
    public var publishableKey: String?
    // projectID is the project the config document names; nil when the
    // config was built by hand.
    public var projectID: UUID?
    // enabledMethods are the project's sign-in methods as auth names
    // them ("apple", "google", "github", "x", "claude", "chatgpt",
    // "passkey", "magic_link", "password", "totp"); nil when not known,
    // which AuthScreen reads as every method but the four providers.
    public var enabledMethods: [String]?
    // signInReturnURL is where a provider's web page (GitHub, X,
    // Claude, ChatGPT) sends the person back: an address in a scheme of
    // the app's own, such as "divelab://sign-in", which the project
    // lists among its sign_in_return_urls. The scheme need not be in
    // the app's Info.plist. Without it, or with an http(s) address,
    // these ways to sign in are not offered.
    public var signInReturnURL: URL?
    // opensEmailLinks is true in an app that opens the link of a sign-in
    // email itself (a Universal Link given to handleUniversalLink).
    // AuthScreen then asks for emails with the link beside the code.
    // Otherwise the link would open a browser and sign in there, so the
    // email has the code alone.
    public var opensEmailLinks = false
    public var keychainService: String
    public var keychainAccessGroup: String?
    // refreshLeeway is capped at half an access token's lifetime, or a
    // short-lived token would be refreshed on every call.
    public var refreshLeeway: TimeInterval
    // sharedKeychainService is the service every project's session was
    // kept under before each project had its own; a session found there
    // moves to this project's service when its token is this project's.
    internal var sharedKeychainService: String?

    // defaultKeychainService is the keychain service of a config built
    // by hand; one built from a document adds the project's id to it.
    public static let defaultKeychainService = "com.gorillakit.auth"

    public init(
        baseURL: URL,
        appleServiceID: String = "",
        webAuthnRPID: String = "",
        publishableKey: String? = nil,
        keychainService: String = "com.gorillakit.auth",
        keychainAccessGroup: String? = nil,
        refreshLeeway: TimeInterval = 60,
        signInReturnURL: URL? = nil
    ) {
        self.baseURL = baseURL
        self.appleServiceID = appleServiceID
        self.webAuthnRPID = webAuthnRPID
        self.publishableKey = publishableKey
        self.keychainService = keychainService
        self.keychainAccessGroup = keychainAccessGroup
        self.refreshLeeway = refreshLeeway
        self.signInReturnURL = signInReturnURL
    }

    // providerCallback is signInReturnURL with its scheme, when the
    // web step can come back to it.
    internal var providerCallback: (url: URL, scheme: String)? {
        guard let url = signInReturnURL, let scheme = url.scheme?.lowercased(),
              !["http", "https", "javascript", "data", "file", "blob", "about"].contains(scheme) else {
            return nil
        }
        return (url, scheme)
    }

    // projectKeyHeader is the header the publishable key travels in.
    public static let projectKeyHeader = "Gkit-Project-Key"

    // configVersion is the version of the config document this SDK
    // reads.
    public static let configVersion = 1

    // init(document:) builds the config from the project's config
    // document (gkit.json): the auth block's url, the project, its
    // publishable key, its sign-in methods and its passkey domain.
    // Throws AuthConfigError for a document of another version, one
    // without an auth block, an auth url that is not https (except on
    // localhost), or no publishable key or a secret one.
    //
    // publishableKey, when given, is used in place of the document's.
    // The host puts the key only in the answer that made it, so the
    // setup writes it into gkit.json; without one every request would
    // land in the host's default project.
    //
    // keychainService defaults to "com.gorillakit.auth.<project id>", so
    // two projects' apps sharing a keychain group keep separate sessions.
    public init(
        document: Data,
        publishableKey: String? = nil,
        keychainService: String? = nil,
        keychainAccessGroup: String? = nil,
        refreshLeeway: TimeInterval = 60,
        signInReturnURL: URL? = nil
    ) throws {
        let doc: ConfigDocument
        do {
            doc = try JSONDecoder().decode(ConfigDocument.self, from: document)
        } catch {
            throw AuthConfigError.invalid("not a gkit config document: \(error)")
        }
        guard let version = doc.version else {
            throw AuthConfigError.invalid("no gkit_config_version")
        }
        guard version == AuthConfig.configVersion else {
            throw AuthConfigError.unsupportedVersion(version)
        }
        guard let auth = doc.auth else {
            throw AuthConfigError.noAuthBlock
        }
        // The host's url for the block is where the app reaches it;
        // base_url is auth's own idea of it, for a document written by
        // an older host.
        guard let raw = auth.url ?? auth.baseURL,
              let base = URL(string: raw), let scheme = base.scheme?.lowercased(),
              scheme == "https" || scheme == "http", base.host != nil else {
            throw AuthConfigError.invalid("the auth block has no usable url")
        }
        guard scheme == "https" || AuthConfig.isLoopback(base.host) else {
            throw AuthConfigError.insecureURL(raw)
        }
        var project: UUID?
        if let id = doc.projectID ?? auth.projectID {
            guard let parsed = UUID(uuidString: id) else {
                throw AuthConfigError.invalid("project_id is not a UUID: \(id)")
            }
            project = parsed
        }
        if let a = doc.projectID, let b = auth.projectID, UUID(uuidString: a) != UUID(uuidString: b) {
            throw AuthConfigError.invalid("the auth block names project \(b), the document \(a)")
        }
        guard let key = (publishableKey ?? doc.publishableKey).flatMap({ $0.isEmpty ? nil : $0 }) else {
            throw AuthConfigError.noPublishableKey
        }
        try AuthConfig.checkPublishable(key)
        var service = keychainService ?? AuthConfig.defaultKeychainService
        var shared: String?
        if keychainService == nil, let project {
            service = AuthConfig.defaultKeychainService + "." + project.uuidString.lowercased()
            shared = AuthConfig.defaultKeychainService
        }
        self.init(
            baseURL: base,
            appleServiceID: "",
            webAuthnRPID: auth.passkeyRPID ?? "",
            publishableKey: key,
            keychainService: service,
            keychainAccessGroup: keychainAccessGroup,
            refreshLeeway: refreshLeeway,
            signInReturnURL: signInReturnURL
        )
        self.projectID = project
        self.enabledMethods = auth.enabledMethods
        self.sharedKeychainService = shared
    }

    // checkPublishable refuses a key that is not a publishable key: an
    // app's bundle is readable by anyone who has the app, so a secret
    // key in it is a leak, not a setting.
    internal static func checkPublishable(_ key: String) throws {
        if !key.hasPrefix("gk_pub_") {
            throw AuthConfigError.notPublishable
        }
    }

    // isLoopback is true for this machine, where http is fine.
    internal static func isLoopback(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]"
    }

    // leeway is refreshLeeway, capped at half the lifetime of
    // accessToken when the token says how long it lives.
    internal func leeway(for accessToken: String) -> TimeInterval {
        guard let life = TokenClaims(accessToken)?.lifetime else { return refreshLeeway }
        return min(refreshLeeway, life / 2)
    }

    // load reads the config document from a resource in bundle,
    // gkit.json by default, and builds the config from it.
    public static func load(
        resource: String = "gkit",
        withExtension ext: String = "json",
        bundle: Bundle = .main,
        publishableKey: String? = nil,
        keychainService: String? = nil,
        keychainAccessGroup: String? = nil,
        refreshLeeway: TimeInterval = 60,
        signInReturnURL: URL? = nil
    ) throws -> AuthConfig {
        guard let url = bundle.url(forResource: resource, withExtension: ext) else {
            throw AuthConfigError.resourceNotFound("\(resource).\(ext)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AuthConfigError.invalid("read \(resource).\(ext): \(error)")
        }
        return try AuthConfig(
            document: data,
            publishableKey: publishableKey,
            keychainService: keychainService,
            keychainAccessGroup: keychainAccessGroup,
            refreshLeeway: refreshLeeway,
            signInReturnURL: signInReturnURL
        )
    }

    // enabledFactors are the AuthScreen factors the project's sign-in
    // methods allow. When the methods are not known it is every factor
    // but GitHub, X, Claude and ChatGPT, which work only in a project
    // that has set them up.
    public var enabledFactors: Set<FactorKind> {
        guard let methods = enabledMethods else {
            return FactorKind.all.subtracting(SignInProvider.allCases.map { FactorKind($0) })
        }
        var out = Set<FactorKind>()
        for m in methods {
            // totp is a second step, not a way in: it reads as none.
            if let kind = FactorKind(method: m) { out.insert(kind) }
        }
        return out
    }

    // projectKey is the key to send, refusing one that is not a
    // publishable key (a config built by hand is not checked earlier).
    internal func projectKey() throws -> String? {
        guard let key = publishableKey, !key.isEmpty else { return nil }
        try AuthConfig.checkPublishable(key)
        return key
    }

    // applyProjectKey sets the publishable key on a request to auth.
    internal func applyProjectKey(to request: inout URLRequest) throws {
        if let key = try projectKey() {
            request.setValue(key, forHTTPHeaderField: AuthConfig.projectKeyHeader)
        }
    }
}

// AuthConfigError is why a config document could not be read.
public enum AuthConfigError: Error, Sendable, Equatable, LocalizedError {
    // The document is of a version this SDK does not read; update the
    // SDK (or the document).
    case unsupportedVersion(Int)
    // The project has no auth block: add auth to the project.
    case noAuthBlock
    // The key is not a publishable key.
    case notPublishable
    // The document has no publishable key, and none was given.
    case noPublishableKey
    // The auth url is not https and not on this machine.
    case insecureURL(String)
    // No such resource in the bundle.
    case resourceNotFound(String)
    // Anything else wrong with the document.
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let v):
            return "gkit config: gkit_config_version \(v) is not supported; this SDK reads version \(AuthConfig.configVersion)"
        case .noAuthBlock:
            return "gkit config: the project has no auth block; add auth to the project and fetch the config again"
        case .notPublishable:
            return "gkit config: publishable_key is not a publishable key (gk_pub_…); never ship a secret key in an app"
        case .noPublishableKey:
            return "gkit config: the document has no publishable_key. The host returns it only in the answer that made the key, so write it into gkit.json (it is not a secret) or pass publishableKey"
        case .insecureURL(let url):
            return "gkit config: the auth url must be https (or http on localhost): \(url)"
        case .resourceNotFound(let name):
            return "gkit config: \(name) is not in the bundle"
        case .invalid(let why):
            return "gkit config: \(why)"
        }
    }
}

// ConfigDocument is the part of the config document the SDK reads.
private struct ConfigDocument: Decodable {
    let version: Int?
    let projectID: String?
    let publishableKey: String?
    // auth is the auth block; other blocks' entries have shapes of
    // their own and are not read.
    let auth: AuthBlock?

    enum CodingKeys: String, CodingKey {
        case version = "gkit_config_version"
        case projectID = "project_id"
        case publishableKey = "publishable_key"
        case blocks
    }

    struct BlockName: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID)
        publishableKey = try c.decodeIfPresent(String.self, forKey: .publishableKey)
        if c.contains(.blocks), try !c.decodeNil(forKey: .blocks) {
            let blocks = try c.nestedContainer(keyedBy: BlockName.self, forKey: .blocks)
            auth = try blocks.decodeIfPresent(AuthBlock.self, forKey: BlockName(stringValue: "auth"))
        } else {
            auth = nil
        }
    }
}

private struct AuthBlock: Decodable {
    let url: String?
    let baseURL: String?
    let projectID: String?
    let enabledMethods: [String]?
    let passkeyRPID: String?

    enum CodingKeys: String, CodingKey {
        case url
        case baseURL = "base_url"
        case projectID = "project_id"
        case enabledMethods = "enabled_methods"
        case passkeyRPID = "passkey_rp_id"
    }
}

// TokenClaims reads an access token's claims without checking its
// signature: the SDK uses them only for its own bookkeeping (how long a
// token lives, which project a stored session belongs to).
internal struct TokenClaims {
    // defaultProject is the host's default project: a token issued
    // before projects names none and is its.
    static let defaultProject = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    let claims: [String: Any]

    init?(_ token: String) {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let data = Data(base64URLEncoded: String(parts[1])),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        claims = obj
    }

    // lifetime is exp − iat, when both are there.
    var lifetime: TimeInterval? {
        guard let iat = (claims["iat"] as? NSNumber)?.doubleValue,
              let exp = (claims["exp"] as? NSNumber)?.doubleValue, exp > iat else {
            return nil
        }
        return exp - iat
    }

    // project is the gkit_project claim, or the default project.
    var project: UUID {
        if let s = claims["gkit_project"] as? String, let id = UUID(uuidString: s) {
            return id
        }
        return TokenClaims.defaultProject
    }
}
