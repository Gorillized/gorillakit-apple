import Foundation

// Per-instance configuration for AuthClient. baseURL points at the
// gkit-auth deployment serving the consuming app's tenant;
// appleServiceID is the Apple Service ID / app bundle id passed as
// the `aud` claim Apple writes into the identity token (gkit-auth
// validates this server-side via APPLE_AUDIENCE).
//
// keychainService scopes the SDK's keychain items so multiple gkit-auth
// SDKs hosted in the same app (different tenants) don't collide;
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
    public var keychainService: String
    public var keychainAccessGroup: String?
    public var refreshLeeway: TimeInterval

    public init(
        baseURL: URL,
        appleServiceID: String,
        webAuthnRPID: String = "",
        keychainService: String = "com.gorillakit.auth",
        keychainAccessGroup: String? = nil,
        refreshLeeway: TimeInterval = 60
    ) {
        self.baseURL = baseURL
        self.appleServiceID = appleServiceID
        self.webAuthnRPID = webAuthnRPID
        self.keychainService = keychainService
        self.keychainAccessGroup = keychainAccessGroup
        self.refreshLeeway = refreshLeeway
    }
}
