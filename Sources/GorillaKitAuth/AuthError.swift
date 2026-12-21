import Foundation

// Public error surface of the SDK. Maps server-issued
// `application/problem+json` `code` fields onto typed cases per the
// issue spec; transport, decode, and unmapped-status failures are kept
// as their own variants so callers can branch on signal vs noise.
public enum AuthError: Error, Sendable, Equatable {
    case appleSignInCancelled
    case appleSignInFailed(message: String)
    case appleTokenInvalid       // E_AUTH_APPLE_TOKEN_INVALID
    case googleTokenInvalid      // E_AUTH_GOOGLE_TOKEN_INVALID
    case googleJWKSStale         // E_GOOGLE_JWKS_STALE: auth could not reach Google's keys; try again
    case emailCodeInvalid        // E_AUTH_EMAIL_CODE_INVALID: wrong, used, expired or out of tries
    case identityTaken           // E_AUTH_IDENTITY_TAKEN: that sign-in belongs to another account
    case lastSignInMethod        // E_AUTH_LAST_SIGN_IN_METHOD: the account's only way in
    case emailAlreadySet         // E_AUTH_EMAIL_ALREADY_SET
    case principalDeleted        // E_AUTH_PRINCIPAL_DELETED
    case principalDeletionPending // E_AUTH_PRINCIPAL_DELETION_PENDING: sign in with restore: true
    case sessionNotFound         // E_AUTH_SESSION_NOT_FOUND
    case sessionExpired          // E_AUTH_SESSION_EXPIRED
    case sessionRevoked          // E_AUTH_SESSION_REVOKED
    case refreshReplay           // E_AUTH_REFRESH_REPLAY
    case sessionUnconfirmed      // E_AUTH_SESSION_UNCONFIRMED: a resource server could not confirm the session; refresh once
    case sessionCheckUnavailable // E_AUTH_SESSION_CHECK_UNAVAILABLE: auth could not check the session; try again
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

extension AuthError {
    // endsSession is true for an answer that the session is over: the
    // stored credential can never work again and the person must sign in.
    // A network error, a rate limit or a server error is not one.
    var endsSession: Bool {
        switch self {
        // Not .unauthorized: the refresh route never sends it, and a
        // proxy that did must not sign everyone out.
        case .sessionNotFound, .sessionExpired, .sessionRevoked, .refreshReplay,
             .principalDeleted:
            return true
        default:
            return false
        }
    }

    // refusesTheToken is true for a 401 that refused the access token
    // itself, which a refresh may get past: auth's own E_UNAUTHORIZED, a
    // session a server could not confirm, or a bare 401. Other 401s (a
    // wrong email code, a bad Apple or Google token) are about the
    // request, and sending it again would only spend another try.
    var refusesTheToken: Bool {
        switch self {
        case .unauthorized, .sessionUnconfirmed:
            return true
        case .unexpectedStatus(let status, let code):
            return status == 401 && code == nil
        default:
            return false
        }
    }

    // isRetryable is true for a failure that the same request may get
    // past later: the network, a rate limit, auth unable to check the
    // session for a moment, or a server error. None of them ends the
    // session.
    public var isRetryable: Bool {
        switch self {
        case .network, .rateLimited, .sessionCheckUnavailable, .appleJWKSStale, .googleJWKSStale:
            return true
        case .unexpectedStatus(let status, _):
            return status >= 500
        default:
            return false
        }
    }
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
        case "E_AUTH_GOOGLE_TOKEN_INVALID":
            return .googleTokenInvalid
        case "E_GOOGLE_JWKS_STALE":
            return .googleJWKSStale
        case "E_AUTH_EMAIL_CODE_INVALID":
            return .emailCodeInvalid
        case "E_AUTH_IDENTITY_TAKEN":
            return .identityTaken
        case "E_AUTH_LAST_SIGN_IN_METHOD":
            return .lastSignInMethod
        case "E_AUTH_EMAIL_ALREADY_SET":
            return .emailAlreadySet
        case "E_AUTH_PRINCIPAL_DELETED":
            return .principalDeleted
        case "E_AUTH_PRINCIPAL_DELETION_PENDING":
            return .principalDeletionPending
        case "E_AUTH_SESSION_NOT_FOUND":
            return .sessionNotFound
        case "E_AUTH_SESSION_EXPIRED":
            return .sessionExpired
        case "E_AUTH_SESSION_REVOKED":
            return .sessionRevoked
        case "E_AUTH_REFRESH_REPLAY":
            return .refreshReplay
        case "E_AUTH_SESSION_UNCONFIRMED":
            return .sessionUnconfirmed
        case "E_AUTH_SESSION_CHECK_UNAVAILABLE":
            return .sessionCheckUnavailable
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
