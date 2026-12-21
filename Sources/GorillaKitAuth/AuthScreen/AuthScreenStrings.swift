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

    // Sign-in methods (SignInMethodsView)
    static let methodsHeader = localized("auth.methods.header", "Sign-in methods")
    static let methodApple = localized("auth.methods.kind.apple", "Apple")
    static let methodGoogle = localized("auth.methods.kind.google", "Google")
    static let methodPasskey = localized("auth.methods.kind.passkey", "Passkey")
    static let methodPassword = localized("auth.methods.kind.password", "Password")
    static let methodEmail = localized("auth.methods.kind.email", "Email")
    static let methodAdded = localized("auth.methods.added", "Added %@")
    static let methodNotVerified = localized("auth.methods.notVerified", "%@ · Not verified")
    static let methodsAdd = localized("auth.methods.add", "Add a way to sign in")
    static let methodsAddEmail = localized("auth.methods.add.email", "Email address")
    static let methodsRemove = localized("auth.methods.remove", "Remove")
    static let methodsRemoveTitle = localized("auth.methods.remove.title", "Remove %@?")
    static let methodsRemoveMessage = localized("auth.methods.remove.message",
        "You won't be able to sign in with it any more.")
    static let methodsEmailTitle = localized("auth.methods.email.title", "Add email address")
    static let methodsEmailMessage = localized("auth.methods.email.message",
        "We'll email a code to this address.")
    static let methodsSendCode = localized("auth.methods.email.send", "Send code")
    static let methodsCodeHeader = localized("auth.methods.code.header", "Confirm email address")
    static let methodsCodeFooter = localized("auth.methods.code.footer", "Enter the code sent to %@")
    static let methodsCodePlaceholder = localized("auth.methods.code.placeholder", "Code")
    static let methodsConfirm = localized("auth.methods.code.confirm", "Confirm")
    static let methodsErrorTitle = localized("auth.methods.error.title", "Couldn't change how you sign in")
    static let methodsLastTitle = localized("auth.methods.last.title", "This is your only way to sign in")
    static let methodsLastMessage = localized("auth.methods.last.message",
        "Add another way to sign in first, then remove this one.")
    static let methodsVerify = localized("auth.methods.verify", "Verify")
    static let methodsLoadErrorTitle = localized("auth.methods.error.load", "Couldn't load how you sign in")
    static let methodsPasskeyNameFallback = localized("auth.methods.passkeyName", "Account")
    static let ok = localized("auth.ok", "OK")

    // Errors
    static let errorAppleCancelled = localized("auth.error.appleCancelled",
        "Apple sign-in was cancelled.")
    static let errorAppleFailed = localized("auth.error.appleFailed",
        "Apple sign-in failed. Please try again.")
    static let errorAppleTokenInvalid = localized("auth.error.appleTokenInvalid",
        "Apple identity token was rejected. Please try signing in again.")
    static let errorPrincipalDeleted = localized("auth.error.principalDeleted",
        "This account was deleted.")
    static let errorPrincipalDeletionPending = localized("auth.error.principalDeletionPending",
        "This account was deleted and can still be restored. Contact the app's support.")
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
    static let errorGoogleFailed = localized("auth.error.googleFailed",
        "Google sign-in failed. Please try again.")
    static let errorEmailCodeInvalid = localized("auth.error.emailCodeInvalid",
        "That code is wrong, used or expired. Check the newest email, or send a new one.")
    static let errorIdentityTaken = localized("auth.error.identityTaken",
        "That sign-in already belongs to another account.")
    static let errorLastSignInMethod = localized("auth.error.lastSignInMethod",
        "This is your last way to sign in. Add another one first.")
    static let errorEmailAlreadySet = localized("auth.error.emailAlreadySet",
        "Your account already has an email address.")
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
