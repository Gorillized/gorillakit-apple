import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// AppleFactorView is the "Sign in with Apple" entrypoint. Tap forwards
// to the view model, which calls AuthClient.signInWithApple — that
// drives the real ASAuthorization flow. We render a plain themed
// button rather than `SignInWithAppleButton` so the on-tap handler
// can simply trigger the SDK's already-working Apple driver instead of
// having to bridge through the system button's completion delegate.
struct AppleFactorView: View {
    @Environment(\.authScreenTheme) private var theme
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "applelogo")
                    .font(.body.weight(.semibold))
                Text(AuthScreenStrings.appleButton)
                    .font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.black)
            .foregroundStyle(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
        }
        .accessibilityIdentifier("auth.factor.apple")
    }
}

#endif
