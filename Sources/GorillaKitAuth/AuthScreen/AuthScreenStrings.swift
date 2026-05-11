import Foundation

// AuthScreenStrings centralises every user-facing literal in the
// drop-in UI. Each entry runs through `NSLocalizedString` against the
// SDK module's bundle so consumers can override strings via standard
// `.strings` files in their app bundle. The SDK ships with English
// only; other locales are stub placeholders for downstream PRs.
//
// The reason for routing through this struct rather than dropping
// `Text("…")` literals directly into the view files is two-fold:
//   1. Acceptance criteria require zero hardcoded literals in views —
//      callers can audit the surface by grepping AuthScreenStrings.
//   2. Tests that exercise the UI assert on these constants instead of
//      hard-coded English copy, so localisation changes do not break
//      view tests.
internal enum AuthScreenStrings {
    static let signInTitle = localized("auth.signIn.title", "Sign in")
    static let signUpTitle = localized("auth.signUp.title", "Create account")
    static let mfaEnrolTitle = localized("auth.mfaEnrol.title", "Set up two-factor")
    static let recoveryTitle = localized("auth.recovery.title", "Recover access")

    static let appleButton = localized("auth.factor.apple.button", "Sign in with Apple")
    static let passkeyButton = localized("auth.factor.passkey.button", "Sign in with passkey")

    static let magicLinkSectionTitle = localized("auth.factor.magicLink.section", "Email magic link")
    static let magicLinkButton = localized("auth.factor.magicLink.button", "Send magic link")
    static let magicLinkSentHeadline = localized("auth.magicLinkSent.headline", "Check your email")
    static let magicLinkSentBody = localized(
        "auth.magicLinkSent.body",
        "We sent a sign-in link to %@. Tap the link in the email to continue."
    )
    static let useAnotherMethod = localized("auth.useAnotherMethod", "Use another method")

    static let passwordSectionTitle = localized("auth.factor.password.section", "Email & password")
    static let emailPlaceholder = localized("auth.placeholder.email", "you@example.com")
    static let passwordPlaceholder = localized("auth.placeholder.password", "Password")
    static let passwordButton = localized("auth.factor.password.button", "Sign in")

    static let mfaPromptTitle = localized("auth.mfa.title", "Two-factor required")
    static let mfaPromptBody = localized("auth.mfa.body",
        "Enter the 6-digit code from your authenticator app to continue.")
    static let mfaCodePlaceholder = localized("auth.mfa.codePlaceholder", "123456")
    static let mfaVerifyButton = localized("auth.mfa.verify", "Verify")

    static let mfaEnrolHeadline = localized("auth.mfaEnrol.headline",
        "Scan with your authenticator app")
    static let mfaEnrolBody = localized("auth.mfaEnrol.body",
        "Or enter this code into your app, then enter the 6-digit verification code below.")
    static let mfaEnrolFinishButton = localized("auth.mfaEnrol.finish", "Verify and enable")
    static let mfaQrAccessibility = localized("auth.mfaEnrol.qrA11y", "TOTP enrolment QR code")

    static let recoveryCodesHeadline = localized("auth.recoveryCodes.headline",
        "Save your recovery codes")
    static let recoveryCodesBody = localized("auth.recoveryCodes.body",
        "These codes can replace your authenticator app if you lose access. Store them somewhere safe — they will not be shown again.")
    static let doneButton = localized("auth.done", "Done")

    static let tryAgain = localized("auth.tryAgain", "Try again")
    static let cancel = localized("auth.cancel", "Cancel")

    static let loadingApple = localized("auth.loading.apple", "Signing in with Apple…")
    static let loadingPasskey = localized("auth.loading.passkey", "Authenticating with passkey…")
    static let loadingMagicLink = localized("auth.loading.magicLink", "Sending magic link…")
    static let loadingPassword = localized("auth.loading.password", "Verifying…")

    static let signedInHeadline = localized("auth.signedIn.headline", "Signed in")

    // Errors
    static let errorAppleCancelled = localized("auth.error.appleCancelled",
        "Apple sign-in was cancelled.")
    static let errorAppleFailed = localized("auth.error.appleFailed",
        "Apple sign-in failed. Please try again.")
    static let errorAppleTokenInvalid = localized("auth.error.appleTokenInvalid",
        "Apple identity token was rejected. Please try signing in again.")
    static let errorPrincipalDeleted = localized("auth.error.principalDeleted",
        "This account has been removed.")
    static let errorSessionNotFound = localized("auth.error.sessionNotFound",
        "Your session could not be found.")
    static let errorSessionEnded = localized("auth.error.sessionEnded",
        "Your session has ended. Please sign in again.")
    static let errorForbidden = localized("auth.error.forbidden",
        "You don't have access to this resource.")
    static let errorUnauthorized = localized("auth.error.unauthorized",
        "Email or password didn't match. Please try again.")
    static let errorMalformedRequest = localized("auth.error.malformedRequest",
        "Something about the request was wrong. Please try again.")
    static let errorKeychain = localized("auth.error.keychain",
        "Couldn't access secure storage. Please try again.")
    static let errorNoSession = localized("auth.error.noSession",
        "You're signed out.")
    static let errorNetwork = localized("auth.error.network",
        "Couldn't reach the network. Check your connection and try again.")
    static let errorDecode = localized("auth.error.decode",
        "Couldn't read the server's response. Please try again.")
    static let errorPasskeyCancelled = localized("auth.error.passkeyCancelled",
        "Passkey sign-in was cancelled.")
    static let errorPasskeyFailed = localized("auth.error.passkeyFailed",
        "Passkey sign-in failed. Please try again.")
    static let errorPasskeyAlreadyRegistered = localized("auth.error.passkeyAlreadyRegistered",
        "That passkey is already registered.")
    static let errorPasskeySignCountRollback = localized("auth.error.passkeySignCountRollback",
        "Passkey sign-count rolled back; refusing for safety.")
    static let errorPasskeyVerificationFailed = localized("auth.error.passkeyVerificationFailed",
        "Passkey signature didn't verify.")
    static let errorRpidMismatch = localized("auth.error.rpidMismatch",
        "Passkey domain mismatch. Please contact support.")
    static let errorWebauthnChallenge = localized("auth.error.webauthnChallenge",
        "Passkey challenge expired. Please try again.")
    static let errorMfaRequired = localized("auth.error.mfaRequired",
        "Two-factor verification is required.")
    static let errorMfaInvalid = localized("auth.error.mfaInvalid",
        "That two-factor code didn't match. Please try again.")
    static let errorMagicLinkExpired = localized("auth.error.magicLinkExpired",
        "That link has expired. Send a new one.")
    static let errorMagicLinkConsumed = localized("auth.error.magicLinkConsumed",
        "That link has already been used.")
    static let errorMagicLinkInvalid = localized("auth.error.magicLinkInvalid",
        "That link is no longer valid.")
    static let errorRateLimited = localized("auth.error.rateLimited",
        "Too many attempts. Please wait a moment and try again.")
    static let errorUnexpected = localized("auth.error.unexpected",
        "Something went wrong. Please try again.")

    private static func localized(_ key: String, _ fallback: String) -> String {
        // Routes through Bundle.main first so consumers can override
        // any string by dropping a matching entry into their own
        // Localizable.strings. The fallback is the SDK-shipped english
        // copy. We deliberately avoid `Bundle.module` here because the
        // SDK ships strings as a stub `strings.xcstrings` catalog (see
        // AuthScreen/Localization/) that downstream localization PRs
        // populate; the Bundle.module lookup would otherwise return
        // an empty string before translations land.
        let value = Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
        return value.isEmpty ? fallback : value
    }
}
