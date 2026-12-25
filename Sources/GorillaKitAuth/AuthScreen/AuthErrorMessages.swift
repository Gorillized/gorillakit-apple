import Foundation

// What the sign-in window says for each AuthError. Every case has
// words of its own, so a window never shows a Swift enum's name.
extension AuthError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .appleSignInCancelled:        return AuthScreenStrings.errorAppleCancelled
        case .appleSignInFailed:           return AuthScreenStrings.errorAppleFailed
        case .appleTokenInvalid:           return AuthScreenStrings.errorAppleTokenInvalid
        case .principalDeleted:            return AuthScreenStrings.errorPrincipalDeleted
        case .principalDeletionPending:    return AuthScreenStrings.errorPrincipalDeletionPending
        case .sessionNotFound:             return AuthScreenStrings.errorSessionNotFound
        case .sessionExpired, .sessionRevoked, .refreshReplay:
            return AuthScreenStrings.errorSessionEnded
        case .appleJWKSStale:              return AuthScreenStrings.errorAppleFailed
        case .googleSignInCancelled:       return AuthScreenStrings.errorGoogleCancelled
        case .googleSignInFailed, .googleTokenInvalid, .googleJWKSStale:
            return AuthScreenStrings.errorGoogleFailed
        case .providerSignInCancelled(let provider):
            return String(format: AuthScreenStrings.errorProviderCancelled, provider.name)
        case .providerSignInFailed(let provider, _):
            return String(format: AuthScreenStrings.errorProviderFailed, provider.name)
        case .providerTicketInvalid:       return AuthScreenStrings.errorProviderTicket
        case .providerUnavailable:         return AuthScreenStrings.errorProviderUnavailable
        case .returnURLNotAllowed:         return AuthScreenStrings.errorReturnURL
        case .noAccount, .identityHasNoAccount: return AuthScreenStrings.errorNoAccount
        case .emailCodeInvalid:            return AuthScreenStrings.errorEmailCodeInvalid
        case .identityTaken:               return AuthScreenStrings.errorIdentityTaken
        case .lastSignInMethod:            return AuthScreenStrings.errorLastSignInMethod
        case .emailAlreadySet:             return AuthScreenStrings.errorEmailAlreadySet
        case .sessionUnconfirmed, .sessionCheckUnavailable:
            return AuthScreenStrings.errorUnexpected
        case .forbidden:                   return AuthScreenStrings.errorForbidden
        case .unauthorized:                return AuthScreenStrings.errorUnauthorized
        case .malformedRequest:            return AuthScreenStrings.errorMalformedRequest
        case .keychain:                    return AuthScreenStrings.errorKeychain
        case .noSession, .signedInAsAnother: return AuthScreenStrings.errorNoSession
        case .network:                     return AuthScreenStrings.errorNetwork
        case .decode:                      return AuthScreenStrings.errorDecode
        case .passkeyCancelled:            return AuthScreenStrings.errorPasskeyCancelled
        case .passkeyFailed:               return AuthScreenStrings.errorPasskeyFailed
        case .passkeyAlreadyRegistered:    return AuthScreenStrings.errorPasskeyAlreadyRegistered
        case .passkeySignCountRollback:    return AuthScreenStrings.errorPasskeySignCountRollback
        case .passkeyVerificationFailed:   return AuthScreenStrings.errorPasskeyVerificationFailed
        case .rpidMismatch:                return AuthScreenStrings.errorRpidMismatch
        case .webAuthnChallengeInvalid:    return AuthScreenStrings.errorWebauthnChallenge
        case .mfaRequired:                 return AuthScreenStrings.errorMfaRequired
        case .mfaInvalid:                  return AuthScreenStrings.errorMfaInvalid
        case .magicLinkExpired:            return AuthScreenStrings.errorMagicLinkExpired
        case .magicLinkConsumed:           return AuthScreenStrings.errorMagicLinkConsumed
        case .magicLinkInvalid:            return AuthScreenStrings.errorMagicLinkInvalid
        case .rateLimited(let retryAfter): return AuthError.waitMessage(retryAfter)
        case .termsRequired:               return AuthScreenStrings.termsNeeded
        case .termsVersionMismatch:        return AuthScreenStrings.termsChanged
        case .termsTicketInvalid:          return AuthScreenStrings.termsTimedOut
        case .agentUserCodeInvalid:        return AuthScreenStrings.agentCodeWrong
        case .agentSecondFactorNeeded:     return AuthScreenStrings.agentSecondFactorNeeded
        case .agentTermsNotAgreed:         return AuthScreenStrings.agentTermsNotAgreed
        case .agentDelegationRequiresHuman: return AuthScreenStrings.agentNeedsPerson
        case .agentGrantNotFound:          return AuthScreenStrings.agentGrantNotFound
        case .agentToolsInvalid:           return AuthScreenStrings.agentToolsChanged
        case .agentsUnavailable:           return AuthScreenStrings.agentsUnavailable
        case .qrCodeInvalid:               return AuthScreenStrings.computerExpired
        case .qrSecondFactorNeeded:        return AuthScreenStrings.computerSecondFactor
        case .qrTermsNotAgreed:            return AuthScreenStrings.computerTerms
        case .qrSignInUnavailable:         return AuthScreenStrings.computerUnavailable
        case .unexpectedStatus:            return AuthScreenStrings.errorUnexpected
        }
    }

    // waitMessage says how long to wait after a 429, in whole minutes
    // when the server gave a time.
    internal static func waitMessage(_ retryAfter: TimeInterval?) -> String {
        guard let retryAfter, retryAfter > 0 else { return AuthScreenStrings.errorRateLimited }
        if retryAfter <= 60 { return AuthScreenStrings.errorRateLimitedMinute }
        return String(format: AuthScreenStrings.errorRateLimitedMinutes, Int((min(retryAfter, 86_400) / 60).rounded(.up)))
    }
}
