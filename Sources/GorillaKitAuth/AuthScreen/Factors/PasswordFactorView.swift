import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// PasswordFactorView is the email + password form. Submission posts to
// /v1/sessions/password via AuthClient. If MFA is required the view
// model transitions to `.mfaPrompt` and the parent screen swaps to the
// TOTP factor view automatically — the password card stays mounted
// while loading so re-renders do not lose the user's typed values.
struct PasswordFactorView: View {
    @Environment(\.authScreenTheme) private var theme
    @Binding var email: String
    @Binding var password: String
    let onSubmit: (String, String) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "lock")
                Text(AuthScreenStrings.passwordSectionTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(theme.secondaryTextColor)
            TextField(AuthScreenStrings.emailPlaceholder, text: $email)
                .textContentType(.emailAddress)
                #if canImport(UIKit)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                #endif
                .padding(12)
                .overlay(
                    RoundedRectangle(cornerRadius: theme.cornerRadius)
                        .stroke(theme.borderColor)
                )
                .accessibilityIdentifier("auth.factor.password.email")
            SecureField(AuthScreenStrings.passwordPlaceholder, text: $password)
                .textContentType(.password)
                .padding(12)
                .overlay(
                    RoundedRectangle(cornerRadius: theme.cornerRadius)
                        .stroke(theme.borderColor)
                )
                .accessibilityIdentifier("auth.factor.password.password")
            Button(action: { onSubmit(email, password) }) {
                Text(AuthScreenStrings.passwordButton)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(canSubmit ? theme.primaryColor : theme.primaryColor.opacity(0.4))
                    .foregroundStyle(theme.primaryTextColor)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("auth.factor.password.submit")
        }
    }

    private var canSubmit: Bool {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedEmail.contains("@") && trimmedEmail.count >= 5 && !password.isEmpty
    }
}

#endif
