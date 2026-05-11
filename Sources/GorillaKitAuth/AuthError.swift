import Foundation

// Public error surface of the SDK. Maps server-issued
// `application/problem+json` `code` fields onto typed cases per the
// issue spec; transport, decode, and unmapped-status failures are kept
// as their own variants so callers can branch on signal vs noise.
public enum AuthError: Error, Sendable, Equatable {
    case appleSignInCancelled
    case appleSignInFailed(message: String)
    case appleTokenInvalid       // E_AUTH_APPLE_TOKEN_INVALID
    case principalDeleted        // E_AUTH_PRINCIPAL_DELETED
    case sessionNotFound         // E_AUTH_SESSION_NOT_FOUND
    case sessionExpired          // E_AUTH_SESSION_EXPIRED
    case sessionRevoked          // E_AUTH_SESSION_REVOKED
    case refreshReplay           // E_AUTH_REFRESH_REPLAY
    case appleJWKSStale          // E_APPLE_JWKS_STALE
    case forbidden               // E_AUTH_FORBIDDEN
    case unauthorized            // E_UNAUTHORIZED
    case malformedRequest        // E_MALFORMED_REQUEST
    case keychain(status: Int32)
    case noSession               // restoreSession found nothing
    case network(code: Int)      // URLError surfaced by code
    case decode(message: String)
    case passkeyCancelled
    case passkeyFailed(message: String)
    case passkeyAlreadyRegistered    // E_AUTH_PASSKEY_ALREADY_REGISTERED
    case passkeySignCountRollback    // E_AUTH_PASSKEY_SIGN_COUNT_ROLLBACK
    case passkeyVerificationFailed   // E_AUTH_PASSKEY_VERIFICATION_FAILED
    case rpidMismatch                // E_AUTH_RPID_MISMATCH
    case webAuthnChallengeInvalid    // E_AUTH_WEBAUTHN_CHALLENGE_INVALID
    case mfaRequired                 // E_AUTH_MFA_REQUIRED
    case mfaInvalid                  // E_AUTH_MFA_INVALID
    case magicLinkExpired            // E_AUTH_MAGIC_LINK_EXPIRED
    case magicLinkConsumed           // E_AUTH_MAGIC_LINK_CONSUMED
    case magicLinkInvalid            // E_AUTH_MAGIC_LINK_INVALID
    case rateLimited(retryAfter: TimeInterval?) // 429
    case unexpectedStatus(status: Int, code: String?)
}

// Map of server `code` → matching AuthError case. Keep in lock-step with
// the codes registered by `src/auth/store/errors.go`,
// `src/auth/apple/errors.go`, and shared/errors. Unknown codes fall back
// to `.unexpectedStatus(_, code:)` at the call site.
internal enum AuthErrorMapper {
    static func map(status: Int, code: String?) -> AuthError {
        switch code {
        case "E_AUTH_APPLE_TOKEN_INVALID":
            return .appleTokenInvalid
        case "E_AUTH_PRINCIPAL_DELETED":
            return .principalDeleted
        case "E_AUTH_SESSION_NOT_FOUND":
            return .sessionNotFound
        case "E_AUTH_SESSION_EXPIRED":
            return .sessionExpired
        case "E_AUTH_SESSION_REVOKED":
            return .sessionRevoked
        case "E_AUTH_REFRESH_REPLAY":
            return .refreshReplay
        case "E_APPLE_JWKS_STALE":
            return .appleJWKSStale
        case "E_AUTH_FORBIDDEN":
            return .forbidden
        case "E_UNAUTHORIZED":
            return .unauthorized
        case "E_MALFORMED_REQUEST":
            return .malformedRequest
        case "E_AUTH_PASSKEY_ALREADY_REGISTERED":
            return .passkeyAlreadyRegistered
        case "E_AUTH_PASSKEY_SIGN_COUNT_ROLLBACK":
            return .passkeySignCountRollback
        case "E_AUTH_PASSKEY_VERIFICATION_FAILED":
            return .passkeyVerificationFailed
        case "E_AUTH_RPID_MISMATCH":
            return .rpidMismatch
        case "E_AUTH_WEBAUTHN_CHALLENGE_INVALID":
            return .webAuthnChallengeInvalid
        case "E_AUTH_MFA_REQUIRED":
            return .mfaRequired
        case "E_AUTH_MFA_INVALID":
            return .mfaInvalid
        case "E_AUTH_MAGIC_LINK_EXPIRED":
            return .magicLinkExpired
        case "E_AUTH_MAGIC_LINK_CONSUMED":
            return .magicLinkConsumed
        case "E_AUTH_MAGIC_LINK_INVALID":
            return .magicLinkInvalid
        default:
            if status == 429 {
                return .rateLimited(retryAfter: nil)
            }
            return .unexpectedStatus(status: status, code: code)
        }
    }
}

// Decoded body of an `application/problem+json` response. Only `code`
// is read by error-mapping logic.
internal struct ProblemDocument: Decodable {
    let code: String?
    let detail: String?
    let title: String?
}
