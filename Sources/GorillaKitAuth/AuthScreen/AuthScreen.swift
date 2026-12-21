import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// AuthScreen is the top-level drop-in auth UI. The screen reads the
// view model's state and renders the matching child view (factor
// selection, per-factor input, MFA prompt, magic-link confirmation,
// signed-in handoff, error retry).
//
// Theming flows through the SwiftUI environment so per-factor child
// views can be rendered standalone (e.g., in previews or snapshot
// tests) without prop-drilling. The host app picks the theme by
// passing one to the initializer; further nested overrides via
// `.environment(\.authScreenTheme, ...)` are honoured.
public struct AuthScreen: View {
    @StateObject private var viewModel: AuthScreenViewModel
    public let theme: AuthScreenTheme

    public init(
        client: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        enabledFactors: Set<FactorKind>? = nil,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.theme = theme
        _viewModel = StateObject(wrappedValue: AuthScreenViewModel(
            client: client,
            mode: mode,
            enabledFactors: AuthScreen.factors(enabledFactors, client: client),
            onComplete: onComplete,
            onCancel: onCancel
        ))
    }

    // factors are the factors to show: those given, else the project's
    // own sign-in methods from its config document, or every factor
    // when the config does not say.
    internal static func factors(_ given: Set<FactorKind>?, client: AuthClient) -> Set<FactorKind> {
        given ?? client.config.enabledFactors
    }

    // Test seam — lets unit tests inject a pre-built view model so
    // the state machine can be exercised end-to-end without a real
    // AuthClient. Internal-only; consumers go through the public init.
    internal init(viewModel: AuthScreenViewModel, theme: AuthScreenTheme = .default) {
        self.theme = theme
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    public var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 24) {
                    AuthScreenHeader(mode: viewModel.mode)
                    contentBody
                    if let error = viewModel.error {
                        ErrorBanner(error: error)
                    }
                    if let _ = viewModel.onCancel {
                        Button(action: { viewModel.cancel() }) {
                            Text(AuthScreenStrings.cancel)
                                .font(.body)
                        }
                        .foregroundStyle(theme.secondaryTextColor)
                        .accessibilityIdentifier("auth.cancel")
                    }
                }
                .frame(maxWidth: theme.cardMaxWidth)
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.authScreenTheme, theme)
        .foregroundStyle(theme.textColor)
        .fontDesign(theme.fontDesign)
    }

    @ViewBuilder
    private var contentBody: some View {
        switch viewModel.state {
        case .factorSelection:
            FactorSelectionView(viewModel: viewModel)
        case .loading(let factor):
            LoadingView(factor: factor)
        case .magicLinkSent(let email):
            MagicLinkConfirmationView(email: email, viewModel: viewModel)
        case .mfaPrompt:
            TOTPFactorView(mode: .verify, viewModel: viewModel)
        case .mfaEnrolPending:
            TOTPFactorView(mode: .enrol, viewModel: viewModel)
        case .mfaEnrolDone(let codes):
            TOTPRecoveryCodesView(codes: codes, viewModel: viewModel)
        case .signedIn:
            SignedInView()
        case .error:
            RetryView(viewModel: viewModel)
        }
    }
}

// AuthScreenHeader renders the brand row above the content. Reads the
// theme's `brandName` + optional `logoSystemImageName` so consumers can
// brand the screen without a custom view.
struct AuthScreenHeader: View {
    @Environment(\.authScreenTheme) private var theme
    let mode: AuthScreenMode

    var body: some View {
        VStack(spacing: 8) {
            if let logo = theme.logoSystemImageName {
                Image(systemName: logo)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(theme.primaryColor)
                    .accessibilityHidden(true)
            }
            if !theme.brandName.isEmpty {
                Text(theme.brandName)
                    .font(.title3.weight(.semibold))
            }
            Text(headerTitle)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
        }
        .padding(.top, 24)
        .accessibilityIdentifier("auth.header")
    }

    private var headerTitle: String {
        switch mode {
        case .signIn:    return AuthScreenStrings.signInTitle
        case .signUp:    return AuthScreenStrings.signUpTitle
        case .mfaEnrol:  return AuthScreenStrings.mfaEnrolTitle
        case .recovery:  return AuthScreenStrings.recoveryTitle
        }
    }
}

// FactorSelectionView renders the list of factor cards in the order
// declared by `FactorKind.allCases`, filtered by `viewModel.enabledFactors`.
struct FactorSelectionView: View {
    @Environment(\.authScreenTheme) private var theme
    @ObservedObject var viewModel: AuthScreenViewModel
    @State private var emailDraft: String = ""
    @State private var passwordDraft: String = ""

    var body: some View {
        VStack(spacing: 16) {
            ForEach(orderedFactors, id: \.self) { factor in
                factorRow(factor)
            }
        }
        .accessibilityIdentifier("auth.factorSelection")
    }

    private var orderedFactors: [FactorKind] {
        FactorKind.allCases.filter { viewModel.enabledFactors.contains($0) }
    }

    @ViewBuilder
    private func factorRow(_ factor: FactorKind) -> some View {
        switch factor {
        case .apple:
            AppleFactorView { Task { await viewModel.selectAppleFactor() } }
        case .passkey:
            PasskeyFactorView { Task { await viewModel.selectPasskeyFactor() } }
        case .magicLink:
            MagicLinkFactorView(email: $emailDraft) { email in
                Task { await viewModel.submitMagicLink(email: email) }
            }
        case .password:
            PasswordFactorView(email: $emailDraft, password: $passwordDraft) { email, password in
                Task { await viewModel.submitPassword(email: email, password: password) }
            }
        }
    }
}

// LoadingView shows a progress indicator while a factor's network
// round-trip is in flight.
struct LoadingView: View {
    @Environment(\.authScreenTheme) private var theme
    let factor: FactorKind

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.large)
                .tint(theme.primaryColor)
            Text(label)
                .font(.body)
                .foregroundStyle(theme.secondaryTextColor)
        }
        .padding(32)
        .accessibilityIdentifier("auth.loading")
    }

    private var label: String {
        switch factor {
        case .apple:     return AuthScreenStrings.loadingApple
        case .passkey:   return AuthScreenStrings.loadingPasskey
        case .magicLink: return AuthScreenStrings.loadingMagicLink
        case .password:  return AuthScreenStrings.loadingPassword
        }
    }
}

// MagicLinkConfirmationView is the post-submit "check your email" panel.
// The view stays alive until the user taps the universal link, which
// fires `AuthClient.handleUniversalLink` → notification → view model's
// observer → `redeemMagicLink` → `.signedIn`.
struct MagicLinkConfirmationView: View {
    @Environment(\.authScreenTheme) private var theme
    let email: String
    @ObservedObject var viewModel: AuthScreenViewModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "envelope.badge")
                .font(.system(size: 36))
                .foregroundStyle(theme.primaryColor)
                .accessibilityHidden(true)
            Text(AuthScreenStrings.magicLinkSentHeadline)
                .font(.headline)
            Text(String(format: AuthScreenStrings.magicLinkSentBody, email))
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.secondaryTextColor)
                .font(.subheadline)
            Button(AuthScreenStrings.useAnotherMethod) {
                viewModel.retry()
            }
            .foregroundStyle(theme.primaryColor)
            .padding(.top, 8)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(theme.backgroundColor)
        .overlay(
            RoundedRectangle(cornerRadius: theme.cornerRadius)
                .stroke(theme.borderColor)
        )
        .accessibilityIdentifier("auth.magicLinkSent")
    }
}

// ErrorBanner renders a typed AuthError above the content. Uses the
// localized error description from the AuthError extension.
struct ErrorBanner: View {
    @Environment(\.authScreenTheme) private var theme
    let error: AuthError

    var body: some View {
        Text(error.localizedDescription)
            .font(.subheadline)
            .foregroundStyle(theme.errorColor)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(theme.errorColor.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: theme.cornerRadius)
                    .stroke(theme.errorColor.opacity(0.4))
            )
            .accessibilityIdentifier("auth.error")
    }
}

// RetryView fires when the view model is in `.error`. Clicking
// "try again" resets the state machine to `.factorSelection`.
struct RetryView: View {
    @Environment(\.authScreenTheme) private var theme
    @ObservedObject var viewModel: AuthScreenViewModel

    var body: some View {
        VStack(spacing: 16) {
            Button(action: { viewModel.retry() }) {
                Text(AuthScreenStrings.tryAgain)
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
            }
            .background(theme.primaryColor)
            .foregroundStyle(theme.primaryTextColor)
            .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            .accessibilityIdentifier("auth.retry")
        }
    }
}

// SignedInView is a brief acknowledgement panel rendered while the
// host app's `onComplete` callback advances the navigation stack out
// of AuthScreen.
struct SignedInView: View {
    @Environment(\.authScreenTheme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(theme.primaryColor)
                .accessibilityHidden(true)
            Text(AuthScreenStrings.signedInHeadline)
                .font(.headline)
        }
        .padding(24)
        .accessibilityIdentifier("auth.signedIn")
    }
}

// AuthError -> LocalizedError shim. Each case maps to a string from
// the localization catalog; unknown cases fall back to a generic
// "Something went wrong" so the UI never shows a Swift enum value.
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
        case .googleTokenInvalid, .googleJWKSStale:
            return AuthScreenStrings.errorGoogleFailed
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
        case .noSession:                   return AuthScreenStrings.errorNoSession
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
        case .rateLimited:                 return AuthScreenStrings.errorRateLimited
        case .unexpectedStatus:            return AuthScreenStrings.errorUnexpected
        }
    }
}

#endif
