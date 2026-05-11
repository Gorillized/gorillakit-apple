import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

#if canImport(SwiftUI)

// TOTPFactorView serves two roles:
//   * `.verify` mode — render the 6-digit code prompt fired during
//     sign-in's MFA step.
//   * `.enrol` mode — render the QR code and the verification field
//     during a fresh TOTP factor setup.
struct TOTPFactorView: View {
    enum Mode { case verify, enrol }

    @Environment(\.authScreenTheme) private var theme
    let mode: Mode
    @ObservedObject var viewModel: AuthScreenViewModel
    @State private var code: String = ""

    var body: some View {
        VStack(spacing: 16) {
            switch mode {
            case .verify:
                Text(AuthScreenStrings.mfaPromptTitle)
                    .font(.headline)
                Text(AuthScreenStrings.mfaPromptBody)
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryTextColor)
                    .multilineTextAlignment(.center)
            case .enrol:
                if case .mfaEnrolPending(let enrolment) = viewModel.state {
                    enrolmentArtefacts(enrolment)
                }
            }
            TextField(AuthScreenStrings.mfaCodePlaceholder, text: $code)
                #if canImport(UIKit)
                .keyboardType(.numberPad)
                #endif
                .textContentType(.oneTimeCode)
                .padding(12)
                .overlay(
                    RoundedRectangle(cornerRadius: theme.cornerRadius)
                        .stroke(theme.borderColor)
                )
                .accessibilityIdentifier("auth.totp.code")
            Button(action: submit) {
                Text(submitTitle)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(canSubmit ? theme.primaryColor : theme.primaryColor.opacity(0.4))
                    .foregroundStyle(theme.primaryTextColor)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("auth.totp.submit")
        }
        .accessibilityIdentifier("auth.totp")
    }

    @ViewBuilder
    private func enrolmentArtefacts(_ enrolment: AuthScreenViewModel.TOTPEnrolmentArtefacts) -> some View {
        VStack(spacing: 12) {
            Text(AuthScreenStrings.mfaEnrolHeadline)
                .font(.headline)
            Text(AuthScreenStrings.mfaEnrolBody)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryTextColor)
                .multilineTextAlignment(.center)
            qrImage(base64: enrolment.qrCodePngBase64)
                .frame(width: 200, height: 200)
                .accessibilityLabel(Text(AuthScreenStrings.mfaQrAccessibility))
            Text(enrolment.secretBase32)
                .font(.caption.monospaced())
                .foregroundStyle(theme.secondaryTextColor)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func qrImage(base64: String) -> some View {
        if let data = Data(base64Encoded: base64) {
            #if canImport(UIKit)
            if let img = UIImage(data: data) {
                Image(uiImage: img).resizable().interpolation(.none)
            } else {
                placeholderQR
            }
            #else
            placeholderQR
            #endif
        } else {
            placeholderQR
        }
    }

    private var placeholderQR: some View {
        RoundedRectangle(cornerRadius: theme.cornerRadius)
            .stroke(theme.borderColor)
    }

    private var canSubmit: Bool {
        code.count >= 6
    }

    private var submitTitle: String {
        mode == .verify ? AuthScreenStrings.mfaVerifyButton : AuthScreenStrings.mfaEnrolFinishButton
    }

    private func submit() {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let viewModel = self.viewModel
        switch mode {
        case .verify:
            Task { await viewModel.submitMFA(code: trimmed) }
        case .enrol:
            Task { await viewModel.finishTOTPEnrolment(code: trimmed) }
        }
    }
}

// TOTPRecoveryCodesView shows the recovery codes returned by
// `/v1/factors/totp/enrol/finish`. The recovery codes are shown ONCE —
// callers are expected to capture / archive / let the user copy them
// before the screen is dismissed.
struct TOTPRecoveryCodesView: View {
    @Environment(\.authScreenTheme) private var theme
    let codes: [String]
    @ObservedObject var viewModel: AuthScreenViewModel

    var body: some View {
        VStack(spacing: 16) {
            Text(AuthScreenStrings.recoveryCodesHeadline)
                .font(.headline)
            Text(AuthScreenStrings.recoveryCodesBody)
                .font(.subheadline)
                .foregroundStyle(theme.secondaryTextColor)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(codes, id: \.self) { code in
                    Text(code)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("auth.totp.recoveryCode")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: theme.cornerRadius)
                    .stroke(theme.borderColor)
            )
            Button(action: { viewModel.cancel() }) {
                Text(AuthScreenStrings.doneButton)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(theme.primaryColor)
                    .foregroundStyle(theme.primaryTextColor)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            }
            .accessibilityIdentifier("auth.totp.recoveryCodesDone")
        }
        .accessibilityIdentifier("auth.totp.recoveryCodes")
    }
}

#endif
