import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// MagicLinkFactorView is the email-input + "send link" card. The form
// validates loosely (non-empty + contains "@") and the actual delivery
// is best-effort server-side: gkit-auth always returns 202 to the
// magic-link request to keep enumeration off the table.
struct MagicLinkFactorView: View {
    @Environment(\.authScreenTheme) private var theme
    @Binding var email: String
    let onSubmit: (String) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "envelope")
                Text(AuthScreenStrings.magicLinkSectionTitle)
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
                .accessibilityIdentifier("auth.factor.magicLink.email")
            Button(action: { onSubmit(email) }) {
                Text(AuthScreenStrings.magicLinkButton)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(canSubmit ? theme.primaryColor : theme.primaryColor.opacity(0.4))
                    .foregroundStyle(theme.primaryTextColor)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("auth.factor.magicLink.submit")
        }
    }

    private var canSubmit: Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && trimmed.count >= 5
    }
}

#endif
