import Foundation

// Session is the runtime authentication state surfaced to consumers via
// AuthClient.session. Hand-coded (not generated from schemas) because
// it folds the wire-format access-token expiry (relative seconds)
// into an absolute Date and joins the principal id with metadata
// fetched lazily via /v1/principal.
//
// accessToken / refreshToken are intentionally NOT public on Session —
// callers obtain a non-expired access token via AuthClient.getToken()
// (which auto-refreshes within `refreshLeeway` of expiry). This avoids
// a stale-token foot-gun where callers cache a copied accessToken
// past the refresh window.
public struct Session: Sendable, Equatable {
    public let principalID: UUID
    public let scopes: [String]
    public let accessTokenExpiresAt: Date

    public init(principalID: UUID, scopes: [String], accessTokenExpiresAt: Date) {
        self.principalID = principalID
        self.scopes = scopes
        self.accessTokenExpiresAt = accessTokenExpiresAt
    }
}
