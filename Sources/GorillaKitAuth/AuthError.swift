import Foundation

// Public error surface of the SDK. Maps server-issued
// `application/problem+json` `code` fields onto typed cases per the
// issue spec; transport, decode, and unmapped-status failures are kept
// as their own variants so callers can branch on signal vs noise.
public enum AuthError: Error, Sendable, Equatable {
    case appleSignInCancelled
    case appleSignInFailed(message: String)
    case appleTokenInvalid       // E_AUTH_APPLE_TOKEN_INVALID
    case googleSignInCancelled   // the app's Google provider was cancelled
    case googleSignInFailed(message: String) // the app's Google provider failed
    case googleTokenInvalid      // E_AUTH_GOOGLE_TOKEN_INVALID
    case googleJWKSStale         // E_GOOGLE_JWKS_STALE: auth could not reach Google's keys; try again
    // A provider sign-in (GitHub, X, Claude, ChatGPT): the person closed
    // its page or said no there; or it failed.
    case providerSignInCancelled(SignInProvider)
    case providerSignInFailed(SignInProvider, message: String)
    // E_AUTH_PROVIDER_TICKET_INVALID: the credential is unknown, used,
    // older than ten minutes, or for another purpose. Start again.
    case providerTicketInvalid
    case providerUnavailable     // E_AUTH_PROVIDER_UNAVAILABLE: auth cannot use the project's client for the provider
    // E_AUTH_RETURN_URL_NOT_ALLOWED: AuthConfig.signInReturnURL is not
    // among the project's sign_in_return_urls.
    case returnURLNotAllowed
    // E_AUTH_NO_ACCOUNT: the emailed code is right and its address has
    // no account. Send the same code with createAccount: true to make it.
    case noAccount
    // identityHasNoAccount: the same for an Apple, Google or provider
    // sign-in sent with createAccount: false. Nothing was made, and the
    // same credential can be sent again with createAccount: true.
    case identityHasNoAccount(IdentityWithoutAccount)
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
    case signedInAsAnother       // the call was for someone who is no longer the one signed in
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
    // E_AUTH_TERMS_REQUIRED: the person must agree to the project's
    // terms before the session opens. Show them and call
    // AuthClient.agreeToTerms(ticket:version:).
    case termsRequired(TermsRequired)
    // E_AUTH_TERMS_VERSION_MISMATCH: the terms changed; these are the
    // current ones. A terms ticket sent with the old version still works.
    case termsVersionMismatch(ProjectTerms)
    // E_AUTH_TERMS_TICKET_INVALID: the ticket is unknown, used or
    // expired (it lasts 15 minutes). Sign in again.
    case termsTicketInvalid
    // E_AUTH_AGENT_USER_CODE_INVALID: the code a person typed to
    // connect an agent is wrong, malformed, expired, already answered
    // or another project's. The server gives one answer for all.
    case agentUserCodeInvalid
    // E_AUTH_AGENT_SECOND_FACTOR_NEEDED: the account has an
    // authenticator and this session was opened without its code.
    case agentSecondFactorNeeded
    // E_AUTH_AGENT_TERMS_NOT_AGREED: the person has not agreed to the
    // project's current terms (see AuthClient.acceptTerms).
    case agentTermsNotAgreed
    // E_AUTH_AGENT_DELEGATION_REQUIRES_HUMAN: only a person's own
    // session connects or removes an agent.
    case agentDelegationRequiresHuman
    // E_AUTH_AGENT_GRANT_NOT_FOUND: no such connected agent of this
    // person's.
    case agentGrantNotFound
    // E_AUTH_AGENT_TOOLS_INVALID: the permissions sent with "Allow"
    // are not a part of what the agent asked for, or leave out one it
    // cannot work without. The request stays open: look it up again.
    case agentToolsInvalid
    // The project does not let people connect agents: its agent
    // routes answer as paths nothing serves (a 404 with no code).
    case agentsUnavailable
    // E_AUTH_QR_CODE_INVALID: the scanned code to sign a computer in
    // with is unknown, expired, answered, someone else's or another
    // project's. The server gives one answer for all.
    case qrCodeInvalid
    // E_AUTH_QR_SECOND_FACTOR_NEEDED: the account has an authenticator
    // and this session was opened without its code.
    case qrSecondFactorNeeded
    // E_AUTH_QR_TERMS_NOT_AGREED: the person has not agreed to the
    // project's current terms (see AuthClient.acceptTerms).
    case qrTermsNotAgreed
    // The project does not sign computers in with a QR code: its
    // routes answer as paths nothing serves (a 404 with no code).
    case qrSignInUnavailable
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
        case .network, .rateLimited, .sessionCheckUnavailable, .appleJWKSStale, .googleJWKSStale,
             .providerUnavailable:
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
    // map reads a refusal: its status, its problem+json body (when the
    // content type says it is one) and its Retry-After header.
    static func map(status: Int, body: Data, contentType: String?, retryAfter: String? = nil) -> AuthError {
        let isProblem = contentType?.lowercased().contains("application/problem+json") ?? false
        let problem = isProblem && !body.isEmpty
            ? try? JSONDecoder().decode(ProblemDocument.self, from: body)
            : nil
        return map(status: status, problem: problem, retryAfter: retryAfter)
    }

    static func map(status: Int, problem: ProblemDocument?, retryAfter: String? = nil) -> AuthError {
        switch problem?.code {
        case "E_AUTH_TERMS_REQUIRED":
            // Without its ticket the refusal cannot be acted on.
            if let d = problem?.data, let ticket = d.termsTicket, !ticket.isEmpty,
               let version = d.termsVersion, !version.isEmpty {
                return .termsRequired(TermsRequired(
                    ticket: ticket,
                    terms: ProjectTerms(version: version, termsURL: d.termsUrl, privacyURL: d.privacyUrl),
                    newAccount: d.newAccount ?? false,
                    expiresIn: TimeInterval(d.expiresIn ?? 0)
                ))
            }
            return .unexpectedStatus(status: status, code: problem?.code)
        case "E_AUTH_TERMS_VERSION_MISMATCH":
            if let d = problem?.data, let version = d.termsVersion, !version.isEmpty {
                return .termsVersionMismatch(
                    ProjectTerms(version: version, termsURL: d.termsUrl, privacyURL: d.privacyUrl))
            }
            return .unexpectedStatus(status: status, code: problem?.code)
        case "E_AUTH_TERMS_TICKET_INVALID":
            return .termsTicketInvalid
        case "E_AUTH_NO_ACCOUNT":
            if let d = problem?.data, let exists = d.accountExists {
                return .identityHasNoAccount(IdentityWithoutAccount(
                    email: d.email, accountExists: exists, methods: d.methods ?? []))
            }
        default:
            break
        }
        let mapped = map(status: status, code: problem?.code)
        if case .rateLimited = mapped, let raw = retryAfter, let seconds = retryAfterSeconds(raw, now: Date()) {
            return .rateLimited(retryAfter: seconds)
        }
        return mapped
    }

    // retryAfterSeconds reads a Retry-After header: a number of
    // seconds, or an HTTP date (RFC 9110), which is turned into the
    // seconds from now.
    static func retryAfterSeconds(_ raw: String, now: Date) -> TimeInterval? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(value) {
            // "inf" and "1e300" parse as numbers; a day is the most a
            // wait can say.
            guard seconds.isFinite, seconds >= 0 else { return nil }
            return min(seconds, 86_400)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return min(86_400, max(0, date.timeIntervalSince(now).rounded(.up)))
    }

    static func map(status: Int, code: String?) -> AuthError {
        switch code {
        case "E_AUTH_APPLE_TOKEN_INVALID":
            return .appleTokenInvalid
        case "E_AUTH_GOOGLE_TOKEN_INVALID":
            return .googleTokenInvalid
        case "E_GOOGLE_JWKS_STALE":
            return .googleJWKSStale
        case "E_AUTH_PROVIDER_TICKET_INVALID":
            return .providerTicketInvalid
        case "E_AUTH_PROVIDER_UNAVAILABLE":
            return .providerUnavailable
        case "E_AUTH_RETURN_URL_NOT_ALLOWED":
            return .returnURLNotAllowed
        case "E_AUTH_NO_ACCOUNT":
            return .noAccount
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
        case "E_AUTH_AGENT_USER_CODE_INVALID":
            return .agentUserCodeInvalid
        case "E_AUTH_AGENT_SECOND_FACTOR_NEEDED":
            return .agentSecondFactorNeeded
        case "E_AUTH_AGENT_TERMS_NOT_AGREED":
            return .agentTermsNotAgreed
        case "E_AUTH_AGENT_DELEGATION_REQUIRES_HUMAN":
            return .agentDelegationRequiresHuman
        case "E_AUTH_AGENT_GRANT_NOT_FOUND":
            return .agentGrantNotFound
        case "E_AUTH_AGENT_TOOLS_INVALID":
            return .agentToolsInvalid
        case "E_AUTH_QR_CODE_INVALID":
            return .qrCodeInvalid
        case "E_AUTH_QR_SECOND_FACTOR_NEEDED":
            return .qrSecondFactorNeeded
        case "E_AUTH_QR_TERMS_NOT_AGREED":
            return .qrTermsNotAgreed
        default:
            if status == 429 {
                return .rateLimited(retryAfter: nil)
            }
            return .unexpectedStatus(status: status, code: code)
        }
    }
}

// Decoded body of an `application/problem+json` response: `code` picks
// the AuthError, and `data` carries what the terms refusals need.
internal struct ProblemDocument: Decodable {
    let code: String?
    let detail: String?
    let title: String?
    let data: ProblemData?

    private enum CodingKeys: String, CodingKey {
        case code, detail, title, data
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try? c.decodeIfPresent(String.self, forKey: .code)
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        // Other problems carry data of other shapes; those read as nil.
        data = try? c.decodeIfPresent(ProblemData.self, forKey: .data)
    }
}

// ProblemData is the data of E_AUTH_TERMS_REQUIRED (TermsRequiredData),
// E_AUTH_TERMS_VERSION_MISMATCH (TermsVersionData) and E_AUTH_NO_ACCOUNT
// (NoAccountData), every field optional so one shape reads them all.
internal struct ProblemData: Decodable {
    let termsTicket: String?
    let termsVersion: String?
    let termsUrl: String?
    let privacyUrl: String?
    let newAccount: Bool?
    let expiresIn: Int?
    let email: String?
    let accountExists: Bool?
    let methods: [String]?

    private enum CodingKeys: String, CodingKey {
        case termsTicket = "terms_ticket"
        case termsVersion = "terms_version"
        case termsUrl = "terms_url"
        case privacyUrl = "privacy_url"
        case newAccount = "new_account"
        case expiresIn = "expires_in"
        case email
        case accountExists = "account_exists"
        case methods
    }
}

// ProjectTerms are a project's terms of use: the version a person
// agrees to and where the terms and the privacy policy are read.
public struct ProjectTerms: Equatable, Sendable {
    public let version: String
    // termsURL and privacyURL are kept as the server sent them; `url`
    // helpers below give the links a window may open.
    public let termsURL: String?
    public let privacyURL: String?

    public init(version: String, termsURL: String? = nil, privacyURL: String? = nil) {
        self.version = version
        self.termsURL = termsURL.flatMap { $0.isEmpty ? nil : $0 }
        self.privacyURL = privacyURL.flatMap { $0.isEmpty ? nil : $0 }
    }

    // termsLink and privacyLink are the addresses as URLs, only when
    // they are https (or http): nothing else is opened from a window.
    public var termsLink: URL? { ProjectTerms.webURL(termsURL) }
    public var privacyLink: URL? { ProjectTerms.webURL(privacyURL) }

    private static func webURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            return nil
        }
        return url
    }
}

// TermsRequired is what an E_AUTH_TERMS_REQUIRED answer carries: the
// terms to show and the ticket that finishes the sign-in once the
// person agrees.
public struct TermsRequired: Equatable, Sendable {
    // ticket goes to AuthClient.agreeToTerms with terms.version. It
    // works once, for expiresIn seconds.
    public let ticket: String
    public let terms: ProjectTerms
    // newAccount is true for an account that exists only once the
    // person agrees; false for one whose person agreed to an older
    // version.
    public let newAccount: Bool
    public let expiresIn: TimeInterval

    public init(ticket: String, terms: ProjectTerms, newAccount: Bool, expiresIn: TimeInterval) {
        self.ticket = ticket
        self.terms = terms
        self.newAccount = newAccount
        self.expiresIn = expiresIn
    }
}

// The ticket finishes a sign-in, so printing the refusal (or the error
// that carries it) does not show it.
extension TermsRequired: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "TermsRequired(version: \(terms.version), newAccount: \(newAccount), expiresIn: \(expiresIn))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["version": terms.version, "newAccount": newAccount, "expiresIn": expiresIn])
    }
}

// IdentityWithoutAccount is what auth says of an Apple, Google or
// provider account nobody has signed up with.
public struct IdentityWithoutAccount: Equatable, Sendable {
    // email is the address the provider vouches for, if it gave one.
    public let email: String?
    // accountExists: another account holds that address.
    public let accountExists: Bool
    // methods are the ways into that account the project offers now, as
    // auth names them ("apple", "magic_link").
    public let methods: [String]

    public init(email: String?, accountExists: Bool, methods: [String]) {
        self.email = email
        self.accountExists = accountExists
        self.methods = methods
    }
}
