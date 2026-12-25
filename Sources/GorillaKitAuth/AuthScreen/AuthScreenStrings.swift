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
    // The two first views
    static let signInTitle = localized("auth.signIn.title", "Sign in")
    static let signUpTitle = localized("auth.signUp.title", "Sign up")
    static let signUpSub = localized("auth.signUp.sub", "Create your account")
    static let rowApple = localized("auth.row.apple", "Apple")
    static let rowGoogle = localized("auth.row.google", "Google")
    static let providerGitHub = localized("auth.provider.github", "GitHub")
    static let providerX = localized("auth.provider.x", "X")
    static let providerClaude = localized("auth.provider.claude", "Claude")
    static let providerChatGPT = localized("auth.provider.chatgpt", "ChatGPT")
    static let rowPasskey = localized("auth.row.passkey", "Passkey")
    static let rowSignInWith = localized("auth.row.signInWith", "Sign in with %@")
    static let fieldEmail = localized("auth.field.email", "Email")
    static let fieldPassword = localized("auth.field.password", "Password")
    static let continueButton = localized("auth.continue", "Continue")
    static let passwordButton = localized("auth.factor.password.button", "Sign in")
    static let emailCodeInstead = localized("auth.emailCodeInstead", "Email me a code instead")
    static let footerNoAccount = localized("auth.footer.noAccount", "No account?")
    static let footerHaveAccount = localized("auth.footer.haveAccount", "Have an account?")
    static let footerSignIn = localized("auth.footer.signIn", "Sign in")
    static let noMethods = localized("auth.noMethods", "There is no way to sign in here yet.")
    static let loadingOptions = localized("auth.loadingOptions", "Loading")
    static let working = localized("auth.working", "Working")
    static let close = localized("auth.close", "Close")
    static let creditPoweredBy = localized("auth.credit.poweredBy", "Powered by")
    static let creditLabel = localized("auth.credit.label", "Powered by gkit")
    static let back = localized("auth.back", "Back")

    // The simple layout: its first screen, and what is behind "Other ways"
    static let fieldYourEmail = localized("auth.simple.email", "Your email")
    static let otherWays = localized("auth.simple.otherWays", "Other ways")
    static let otherWaysTitle = localized("auth.simple.otherWays.title", "Other ways to sign in")

    // The first screen of the circles layout, where signing in and
    // signing up are one, and its email and password steps
    static let firstTitle = localized("auth.first.title", "Sign in to %@")
    static let firstSub = localized("auth.first.sub", "New here? You can create an account next")
    static let wayEmail = localized("auth.way.email", "Email")
    static let wayEmailAccessibility = localized("auth.way.email.a11y", "Continue with email")
    static let wayPasskeyAccessibility = localized("auth.way.passkey.a11y", "Sign in with a passkey")
    static let lastUsed = localized("auth.lastUsed", "Last used")
    static let lastUsedAccessibility = localized("auth.lastUsed.a11y", "%@, last used")
    static let passwordTitle = localized("auth.password.title", "Your password")
    static let passwordTitleClassic = localized("auth.password.titleClassic", "Enter your password")
    static let change = localized("auth.change", "Change")
    static let signedInTitle = localized("auth.signedIn.title", "You\u{2019}re signed in")

    // The classic layout's first views
    static let or = localized("auth.or", "or")
    static let continueWith = localized("auth.continueWith", "Continue with %@")
    static let continueWithPasskey = localized("auth.continueWith.passkey", "Continue with a passkey")
    static let connectAgentButton = localized("auth.connectAgent", "Connect an AI agent")
    static let newTo = localized("auth.footer.newTo", "New to %@?")
    static let createAccountLink = localized("auth.footer.createAccount", "Create an account")
    static let welcomeTo = localized("auth.signUp.welcomeTo", "Welcome to %@")
    static let createAccountButton = localized("auth.signUp.button", "Create account")

    // The terms tick box and step
    static let termsAgreeBoth = localized("auth.terms.agreeBoth", "I agree to the %1$@ and the %2$@")
    static let termsAgreeOne = localized("auth.terms.agreeOne", "I agree to the %@")
    static let termsOfUse = localized("auth.terms.termsOfUse", "Terms of Use")
    static let privacyPolicy = localized("auth.terms.privacyPolicy", "Privacy Policy")
    static let termsTicked = localized("auth.terms.ticked", "Ticked")
    static let termsNotTicked = localized("auth.terms.notTicked", "Not ticked")
    static let termsNewTitle = localized("auth.terms.new.title", "One last step")
    static let termsNewSub = localized("auth.terms.new.sub", "Agree to the terms to create your account")
    static let termsUpdatedTitle = localized("auth.terms.updated.title", "Updated terms")
    static let termsUpdatedSub = localized("auth.terms.updated.sub", "The terms have changed since you last agreed")
    static let termsUpdatedSubNamed = localized("auth.terms.updated.subNamed", "Agree to keep using %@")
    static let termsAgreeButton = localized("auth.terms.agreeButton", "Agree and continue")
    static let termsSignOut = localized("auth.terms.signOut", "Sign out")
    static let termsChanged = localized("auth.terms.changed", "The terms have changed. Read them, then agree again.")
    static let termsTimedOut = localized("auth.terms.timedOut", "This step took too long. Sign in again.")
    static let termsStartAgain = localized("auth.terms.startAgain", "Start again")
    static let termsNeeded = localized("auth.terms.needed", "Agree to the terms to continue.")

    // The emailed code
    static let codeTitle = localized("auth.code.title", "Check your email")
    static let codeTitleShort = localized("auth.code.titleShort", "Enter the code")
    static let codeSentTo = localized("auth.code.sentTo", "Sent to %@")
    static let codeNewSentTo = localized("auth.code.newSentTo", "New code sent to %@")
    static let codeSentToLong = localized("auth.code.sentToLong", "We sent a code to %@")
    static let codeNewSentToLong = localized("auth.code.newSentToLong", "We sent a new code to %@")
    static let codeLabel = localized("auth.code.label", "Code")
    static let codeField = localized("auth.code.field", "Six-digit code")
    static let codeResend = localized("auth.code.resend", "Send a new code")
    static let codeHintICloud = localized(
        "auth.code.hint.icloud", "iCloud may have put it in Junk. Look for your %@ sign-in code.")
    static let codeHintICloudPlain = localized("auth.code.hint.icloudPlain", "iCloud may have put it in Junk.")
    static let codeHintGmail = localized(
        "auth.code.hint.gmail", "Can\u{2019}t find it? Look in Spam and Updates.")
    static let codeHintOther = localized(
        "auth.code.hint.other", "Can\u{2019}t find it? Check your junk folder.")
    static let codeChecking = localized("auth.code.checking", "Checking")
    static let codeSending = localized("auth.code.sending", "Sending")
    static let codeWrong = localized("auth.code.wrong", "That code isn\u{2019}t right")
    static let codeExpiredTitle = localized("auth.code.expired.title", "Code expired")
    static let codeExpiredSub = localized("auth.code.expired.sub", "Codes work for 15 minutes. Send a new one to %@")
    static let codeDigits = localized("auth.code.digits", "%d of 6 digits entered")
    // The code was right, and its address has no account
    static let noAccountTitle = localized("auth.noAccount.title", "Create your account")
    static let noAccountTitleNamed = localized("auth.noAccount.titleNamed", "Create your %@ account")
    static let noAccountSub = localized("auth.noAccount.sub", "There\u{2019}s no account for %@ yet.")
    static let useAnotherEmail = localized("auth.noAccount.anotherEmail", "Use another email")
    static let createAccount = localized("auth.noAccount.create", "Create account")
    static let creatingAgreesBoth = localized(
        "auth.noAccount.agreesBoth", "Creating an account means you agree to the %1$@ and %2$@.")
    static let creatingAgreesOne = localized(
        "auth.noAccount.agreesOne", "Creating an account means you agree to the %@.")
    // An Apple, Google or provider account nobody signed up with
    static let identityNewSub = localized(
        "auth.identity.new.sub",
        "This %@ account isn\u{2019}t connected to this app. Have you signed in another way before?")
    static let identityNewSubNamed = localized(
        "auth.identity.new.subNamed",
        "This %1$@ account isn\u{2019}t connected to %2$@. Have you signed in another way before?")
    static let identityAnotherWay = localized("auth.identity.anotherWay", "Sign in another way")
    // "Already have an account? Find it", the last two words a link
    static let identityHave = localized("auth.identity.have", "Already have an account?")
    static let identityHaveFind = localized("auth.identity.have.find", "Find it")
    static let identityHaveSignIn = localized(
        "auth.identity.have.signIn", "Already have an account? Sign in")
    // "Find it", in the simple layout
    static let identityFindTitle = localized("auth.identity.find.title", "Find your account")
    static let identityFindSub = localized("auth.identity.find.sub", "Enter the email you used before.")
    static let identityFindConnects = localized(
        "auth.identity.find.connects",
        "Enter the email you used before. We\u{2019}ll connect %@ to that account.")
    static let identityFindAnother = localized("auth.identity.find.another", "Try another email")
    static let identityKnownTitle = localized("auth.identity.known.title", "You already have an account")
    static let identityKnownConnects = localized(
        "auth.identity.known.connects",
        "You signed in with %1$@ before. Do that once more, and we\u{2019}ll connect %2$@ to the same account.")
    static let identityKnownAgain = localized(
        "auth.identity.known.again",
        "You signed in with %@ before. Do that again to open the same account.")
    static let identityAnEmailCode = localized("auth.identity.anEmailCode", "an email code")
    static let identityAPasskey = localized("auth.identity.aPasskey", "a passkey")
    static let identityAPassword = localized("auth.identity.aPassword", "a password")
    static let identityUsePassword = localized("auth.identity.usePassword", "Use your password")
    static let identityUseEmailCode = localized("auth.identity.useEmailCode", "Use an email code")
    static let identitySeparate = localized("auth.identity.separate", "Create a separate account")
    static let identityConnectedTitle = localized("auth.identity.connected.title", "%@ is connected")
    static let identityConnectedSub = localized(
        "auth.identity.connected.sub", "Next time, use either one. Both open the same account.")
    static let useAnotherMethod = localized("auth.useAnotherMethod", "Use another way")

    // The authenticator code
    static let mfaPromptTitle = localized("auth.mfa.title", "Two-step sign-in")
    static let mfaPromptBody = localized("auth.mfa.body",
        "Enter the six-digit code from your authenticator app")
    static let mfaPromptPasskeyBody = localized("auth.mfa.passkeyBody",
        "Enter the six-digit code from your authenticator app, then use your passkey again")
    static let mfaCodeField = localized("auth.mfa.codeField", "Authenticator code")

    static let mfaEnrolTitle = localized("auth.mfaEnrol.title", "Set up two-step sign-in")
    static let mfaEnrolBody = localized("auth.mfaEnrol.body",
        "Scan this with your authenticator app, or type the key into it. Then enter the six-digit code it shows.")
    static let mfaEnrolKey = localized("auth.mfaEnrol.key", "Key")
    static let mfaEnrolFinishButton = localized("auth.mfaEnrol.finish", "Verify and turn on")
    static let mfaQrAccessibility = localized("auth.mfaEnrol.qrA11y", "QR code for your authenticator app")

    static let recoveryCodesHeadline = localized("auth.recoveryCodes.headline",
        "Save your recovery codes")
    static let recoveryCodesBody = localized("auth.recoveryCodes.body",
        "Each code signs you in once if you lose your authenticator. They are not shown again.")
    static let doneButton = localized("auth.done", "Done")

    // Restoring a deleted account
    static let restoreTitle = localized("auth.restore.title", "Restore your account?")
    static let restoreSub = localized("auth.restore.sub",
        "You asked to delete it, and it has not been deleted yet")
    static let restoreButton = localized("auth.restore.button", "Restore account")

    // Connecting an agent
    static let rowAgent = localized("auth.row.agent", "Agent")
    static let rowAgentAccessibility = localized("auth.row.agent.a11y", "Connect an AI agent")
    static let agentSignInSub = localized("auth.agent.signInSub", "Sign in to connect your agent")
    static let agentBackToCode = localized("auth.agent.backToCode", "Back to the code")
    static let agentTitle = localized("auth.agent.title", "Connect an agent")
    static let agentSub = localized("auth.agent.sub", "Enter the code your agent shows")
    static let agentCodeLabel = localized("auth.agent.code.label", "Agent\u{2019}s code")
    static let agentCodePlaceholder = localized("auth.agent.code.placeholder", "XXXX-XXXX")
    static let agentCodeAccessibility = localized("auth.agent.code.a11y", "Code, eight letters")
    static let agentNoCodeInline = localized("auth.agent.noCode.inline",
        "No code yet? Give your agent this address:")
    static let agentNoCodeBox = localized("auth.agent.noCode.box",
        "No code yet? Give your agent this address")
    static let agentCopy = localized("auth.agent.copy", "Copy")
    static let agentCopied = localized("auth.agent.copied", "Copied")
    static let agentCopyAccessibility = localized("auth.agent.copy.a11y", "Copy the address")
    static let agentAccessTitle = localized("auth.agent.access.title",
        "\u{201C}%@\u{201D} would like to access your account")
    static let agentAccessTitleNamed = localized("auth.agent.access.titleNamed",
        "\u{201C}%1$@\u{201D} would like to access your %2$@ account")
    static let agentApproveSub = localized("auth.agent.approve.sub", "Only continue if you started this yourself")
    static let agentClaim = localized("auth.agent.claim",
        "\u{201C}%1$@\u{201D} is the name this agent gave. Nothing has checked it. It asked %2$@ from %3$@.")
    static let agentClaimNoAddress = localized("auth.agent.claimNoAddress",
        "\u{201C}%1$@\u{201D} is the name this agent gave. Nothing has checked it. It asked %2$@.")
    static let agentRequired = localized("auth.agent.required", "Required")
    static let agentToolOn = localized("auth.agent.tool.on", "Allowed")
    static let agentToolOff = localized("auth.agent.tool.off", "Not allowed")
    static let agentSignedInAs = localized("auth.agent.signedInAs", "Signed in as %@")
    static let agentSwitchAccount = localized("auth.agent.switchAccount", "Switch account")
    static let agentNotAllowed = localized("auth.agent.done.notAllowed", "Not allowed: %@")
    static let agentAskedNow = localized("auth.agent.asked.now", "just now")
    static let agentAskedMinute = localized("auth.agent.asked.minute", "a minute ago")
    static let agentAskedMinutes = localized("auth.agent.asked.minutes", "%d minutes ago")
    static let agentAllow = localized("auth.agent.allow", "Allow")
    static let agentDeny = localized("auth.agent.deny", "Deny")
    static let agentConnectedTitle = localized("auth.agent.done.connected.title", "\u{201C}%@\u{201D} is connected")
    static let agentConnectedSub = localized("auth.agent.done.connected.sub", "You can remove it at any time from your account")
    static let agentDeniedTitle = localized("auth.agent.done.denied.title", "Not connected")
    static let agentDeniedSub = localized("auth.agent.done.denied.sub", "Nothing was connected.")
    static let agentExpiredTitle = localized("auth.agent.done.expired.title", "Code expired")
    static let agentExpiredSub = localized("auth.agent.done.expired.sub",
        "That code is used or older than ten minutes. Ask your agent for a new one.")
    static let agentAnotherCode = localized("auth.agent.anotherCode", "Enter another code")
    static let agentCodeWrong = localized("auth.agent.error.codeWrong",
        "That code is wrong, used or expired. Check the letters, or ask your agent for a new code.")
    static let agentSecondFactorNeeded = localized("auth.agent.error.secondFactor",
        "This account has an authenticator, and you signed in without its code. Sign out, then sign in again with the code to connect an agent.")
    static let agentTermsNotAgreed = localized("auth.agent.error.terms",
        "The terms of use have changed. Agree to them to connect an agent.")
    static let agentNeedsPerson = localized("auth.agent.error.needsPerson",
        "Only a person signed in to their own account can connect an agent.")
    static let agentToolsChanged = localized("auth.agent.error.toolsChanged",
        "The permissions this agent asks for have changed. Check them and answer again.")
    static let agentToolsFixed = localized("auth.agent.error.toolsFixed",
        "These permissions can\u{2019}t be changed here. Allow them all, or deny.")
    static let agentSwitchQuestion = localized("auth.agent.switch.question",
        "Sign out of this account to answer with another?")
    static let agentSwitchSignOut = localized("auth.agent.switch.signOut", "Sign out")
    static let agentGrantNotFound = localized("auth.agent.error.grantNotFound",
        "That agent is no longer connected.")
    static let agentsUnavailable = localized("auth.agent.error.unavailable",
        "Agents cannot be connected here.")

    // Connected agents (ConnectedAgentsList)
    static let agentsHeader = localized("auth.agents.header", "Connected agents")
    static let agentsNone = localized("auth.agents.none", "No agent is connected.")
    static let agentsConnectedOn = localized("auth.agents.connectedOn", "Connected %@")
    static let agentsRemoveTitle = localized("auth.agents.remove.title", "Remove %@?")
    static let agentsRemoveMessage = localized("auth.agents.remove.message",
        "It loses its access to your account at once.")
    static let agentsUnnamed = localized("auth.agents.unnamed", "Agent")

    static let cancel = localized("auth.cancel", "Cancel")
    static let tryAgain = localized("auth.tryAgain", "Try again")
    static let emailPlaceholder = localized("auth.placeholder.email", "name@example.com")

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
        "This account was deleted and can still be restored. Sign in another way to restore it, or contact the app's support.")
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
    static let noPasskeyHere = localized("auth.passkey.noneHere",
        "No passkey on this device yet? Sign in another way, then add one to your account.")
    static let passkeyFromAnotherDevice = localized("auth.passkey.anotherDevice",
        "Use a passkey from another device")
    static let errorPasskeyFailed = localized("auth.error.passkeyFailed",
        "Passkey sign-in failed. Please try again.")
    static let errorPasskeyAlreadyRegistered = localized("auth.error.passkeyAlreadyRegistered",
        "That passkey is already registered.")
    static let errorPasskeySignCountRollback = localized("auth.error.passkeySignCountRollback",
        "Passkey sign-count rolled back; refusing for safety.")
    static let errorPasskeyVerificationFailed = localized("auth.error.passkeyVerificationFailed",
        "That passkey didn't work. Try another one.")
    static let errorRpidMismatch = localized("auth.error.rpidMismatch",
        "Passkey domain mismatch. Please contact support.")
    static let errorWebauthnChallenge = localized("auth.error.webauthnChallenge",
        "Passkey challenge expired. Please try again.")
    static let errorMfaRequired = localized("auth.error.mfaRequired",
        "Two-factor verification is required.")
    static let errorMfaInvalid = localized("auth.error.mfaInvalid",
        "That code isn't right. Check your authenticator app and try again.")
    static let errorMagicLinkExpired = localized("auth.error.magicLinkExpired",
        "That link has expired. Send a new one.")
    static let errorMagicLinkConsumed = localized("auth.error.magicLinkConsumed",
        "That link has already been used.")
    static let errorMagicLinkInvalid = localized("auth.error.magicLinkInvalid",
        "That link is no longer valid.")
    static let errorGoogleFailed = localized("auth.error.googleFailed",
        "Google sign-in failed. Please try again.")
    static let errorProviderFailed = localized("auth.error.providerFailed",
        "Couldn\u{2019}t sign in with %@. Try again.")
    static let errorProviderCancelled = localized("auth.error.providerCancelled",
        "Signing in with %@ was cancelled.")
    static let errorProviderTicket = localized("auth.error.providerTicket",
        "That sign-in took too long or was already used. Try again.")
    static let errorProviderUnavailable = localized("auth.error.providerUnavailable",
        "That service can\u{2019}t be reached right now. Try again.")
    static let errorReturnURL = localized("auth.error.returnURL",
        "This app isn\u{2019}t set up for this way to sign in.")
    static let errorNoAccount = localized("auth.error.noAccount",
        "There\u{2019}s no account for that email address.")
    static let errorEmailCodeInvalid = localized("auth.error.emailCodeInvalid",
        "That code is wrong, used or expired. Check the newest email, or send a new one.")
    static let errorIdentityTaken = localized("auth.error.identityTaken",
        "That sign-in already belongs to another account.")
    static let errorLastSignInMethod = localized("auth.error.lastSignInMethod",
        "This is your last way to sign in. Add another one first.")
    static let errorEmailAlreadySet = localized("auth.error.emailAlreadySet",
        "Your account already has an email address.")
    static let errorRateLimited = localized("auth.error.rateLimited",
        "Too many tries. Wait a moment and try again.")
    static let errorRateLimitedMinute = localized("auth.error.rateLimitedMinute",
        "Too many tries. Wait a minute and try again.")
    static let errorRateLimitedMinutes = localized("auth.error.rateLimitedMinutes",
        "Too many tries. Wait %d minutes and try again.")
    static let errorInvalidEmail = localized("auth.error.invalidEmail",
        "Enter a full email address, like name@example.com")
    static let errorMissingPassword = localized("auth.error.missingPassword",
        "Enter your password")
    static let errorGoogleCancelled = localized("auth.error.googleCancelled",
        "Google sign-in was cancelled.")
    static let errorUnexpected = localized("auth.error.unexpected",
        "Something went wrong. Please try again.")

    // Signing a computer in with its QR code
    static let computerButton = localized("auth.computer.button",
        "Sign in on a computer")
    static let computerTitle = localized("auth.computer.title",
        "Sign in on a computer")
    static let computerSub = localized("auth.computer.sub",
        "Point the camera at the code on its screen")
    static let computerNotACode = localized("auth.computer.notACode",
        "That isn\u{2019}t a code to sign in with")
    static let computerCameraOff = localized("auth.computer.cameraOff",
        "Allow the camera in Settings to scan the code")
    static let computerNoCamera = localized("auth.computer.noCamera",
        "There\u{2019}s no camera to scan with")
    static let computerOpenSettings = localized("auth.computer.openSettings",
        "Open Settings")
    static let computerAskTitle = localized("auth.computer.ask.title",
        "Sign in on this computer?")
    static let computerBrowser = localized("auth.computer.browser",
        "Browser")
    static let computerBrowserUnknown = localized("auth.computer.browser.unknown",
        "Not known")
    static let computerNetwork = localized("auth.computer.network",
        "Network")
    static let computerNetworkSame = localized("auth.computer.network.same",
        "Same as this phone")
    static let computerAsked = localized("auth.computer.asked",
        "Asked")
    static let computerAskedNow = localized("auth.computer.asked.now",
        "Just now")
    static let computerWarning = localized("auth.computer.warning",
        "Approve only if this is the computer in front of you. If someone sent you the code, tap Deny.")
    static let computerApprove = localized("auth.computer.approve",
        "Approve")
    static let computerDeny = localized("auth.computer.deny",
        "Deny")
    static let computerConfirmFaceID = localized("auth.computer.confirm.faceID",
        "Face ID confirms it\u{2019}s you")
    static let computerConfirmTouchID = localized("auth.computer.confirm.touchID",
        "Touch ID confirms it\u{2019}s you")
    static let computerConfirmPasscode = localized("auth.computer.confirm.passcode",
        "Your passcode confirms it\u{2019}s you")
    static let computerConfirmReason = localized("auth.computer.confirm.reason",
        "Sign in on a computer")
    static let computerNotConfirmed = localized("auth.computer.notConfirmed",
        "This phone couldn\u{2019}t confirm it\u{2019}s you. Try again.")
    static let computerDoneTitle = localized("auth.computer.done.title",
        "Computer signed in")
    static let computerDoneSub = localized("auth.computer.done.sub",
        "You can sign it out at any time in your account settings.")
    static let computerFailedTitle = localized("auth.computer.failed.title",
        "Not signed in")
    static let computerScanAgain = localized("auth.computer.scanAgain",
        "Scan again")
    static let computerExpired = localized("auth.computer.expired",
        "That code is used or has expired. Get a new one on the computer.")
    static let computerSecondFactor = localized("auth.computer.secondFactor",
        "This account has an authenticator, and you signed in without its code. Sign in again with the code to sign a computer in.")
    static let computerTerms = localized("auth.computer.terms",
        "The terms of use have changed. Sign in again and agree to them to sign a computer in.")
    static let computerCameraBusy = localized("auth.computer.cameraBusy",
        "The camera is in use. Close the other app to scan the code")
    static let computerUnsureTitle = localized("auth.computer.unsure.title",
        "Check your computer")
    static let computerUnsure = localized("auth.computer.unsure",
        "Your answer may not have arrived, so the computer could be signed in. If you didn\u{2019}t want that, sign it out in your account settings.")
    static let computerUnavailable = localized("auth.computer.unavailable",
        "This app doesn\u{2019}t sign computers in this way.")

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
