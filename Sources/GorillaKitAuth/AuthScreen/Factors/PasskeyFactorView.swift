import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// PasskeyFactorView surfaces the "Sign in with passkey" button. Tap
// forwards into the view model, which invokes
// AuthClient.signInWithPasskey — that drives the WebAuthn discoverable-
// credential ceremony via ASAuthorizationPlatformPublicKeyCredentialProvider
// and then mints a session against /v1/sessions/webauthn.
struct PasskeyFactorView: View {
    @Environment(\.authScreenTheme) private var theme
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.body.weight(.semibold))
                Text(AuthScreenStrings.passkeyButton)
                    .font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(theme.textColor)
            .background(theme.backgroundColor)
            .overlay(
                RoundedRectangle(cornerRadius: theme.cornerRadius)
                    .stroke(theme.borderColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
        }
        .accessibilityIdentifier("auth.factor.passkey")
    }
}

#endif
