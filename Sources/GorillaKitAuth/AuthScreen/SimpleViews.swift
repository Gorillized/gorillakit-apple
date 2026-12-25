import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The screens only the simple layout has. It asks for an email and
// never which way to sign in; the ways are behind "Other ways".

// SimpleFirstView is the first screen: the email field with Continue
// under it, Continue with Apple where the project has it, and "Other
// ways" for the rest. In a project without email every way stands here.
struct SimpleFirstView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()
    // The way last used as this screen opened; see FirstView.
    @State private var lastUsed: AuthScreenMethod?

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
        _lastUsed = State(initialValue: viewModel.lastUsed)
    }

    private var invalid: Bool { viewModel.entryProblem == .invalidEmail }

    var body: some View {
        StepFrame(
            icon: .logo,
            title: FirstView.firstTitle(appName: style.appName),
            sub: viewModel.signingInForAgent ? Text(AuthScreenStrings.agentSignInSub) : nil,
            leave: viewModel.leave(in: style.layout, step: "entry"),
            identifier: "auth.entry"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let message = viewModel.error?.errorDescription {
                    ErrorLine(message)
                }
                if viewModel.isLoading(style.theme) {
                    WindowSpinner(color: style.palette.muted)
                        .accessibilityLabel(AuthScreenStrings.loadingOptions)
                        .frame(maxWidth: .infinity)
                        .frame(height: style.fieldHeight)
                } else if viewModel.orderedWays.isEmpty {
                    Text(AuthScreenStrings.noMethods)
                        .font(style.small)
                        .foregroundStyle(style.palette.muted)
                } else if viewModel.showsEmail {
                    email
                } else {
                    WayRows(viewModel: viewModel, ways: viewModel.orderedWays, lastUsed: lastUsed)
                }
            }
            .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var email: some View {
        StepField(
            label: AuthScreenStrings.fieldYourEmail,
            text: $viewModel.email,
            kind: .email,
            placeholder: AuthScreenStrings.fieldYourEmail,
            invalid: invalid,
            busy: viewModel.activity == .email,
            dimmed: viewModel.email.isEmpty,
            error: invalid ? AuthScreenStrings.errorInvalidEmail : nil,
            errorBelow: true,
            buttonTitle: AuthScreenStrings.continueButton,
            identifier: "auth.email",
            focuses: FirstView.focusesEmail,
            lastUsed: lastUsed?.isEmail ?? false,
            onSubmit: { Task { await viewModel.submitEmail() } })
            .disabled(viewModel.isBusy && viewModel.activity != .email)
        if viewModel.appleStandsFirst {
            WayButton(
                way: .apple, title: FirstView.fullName(.apple), lastUsed: lastUsed == .apple,
                busy: viewModel.isBusy(with: .apple), identifier: FirstView.identifier(.apple),
                action: { viewModel.press(.apple) })
                .disabled(viewModel.isBusy)
        }
        // A passkey asked for from "You already have an account" is
        // answered here.
        if viewModel.noPasskeyHere {
            NoPasskeyNote(viewModel: viewModel)
        }
        if !viewModel.otherWays.isEmpty {
            TextLink(AuthScreenStrings.otherWays, identifier: "auth.otherWays") {
                viewModel.showOtherWays()
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .disabled(viewModel.isBusy)
        }
    }
}

// OtherWaysView is behind "Other ways": the rest of the project's ways
// to sign in, in its order.
struct OtherWaysView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()
    @State private var lastUsed: AuthScreenMethod?

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
        _lastUsed = State(initialValue: viewModel.lastUsed)
    }

    var body: some View {
        StepFrame(
            icon: .logo,
            title: AuthScreenStrings.otherWaysTitle,
            leave: viewModel.leave(in: style.layout, step: "otherWays"),
            identifier: "auth.otherWays.step"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let message = viewModel.error?.errorDescription {
                    ErrorLine(message)
                }
                WayRows(viewModel: viewModel, ways: viewModel.otherWays, lastUsed: lastUsed)
            }
            .padding(.top, 14)
        }
    }
}

// WayRows is a list of ways to sign in, one full-width row each.
struct WayRows: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let ways: [AuthScreenMethod]
    let lastUsed: AuthScreenMethod?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ways, id: \.self) { way in
                WayButton(
                    way: way, title: FirstView.fullName(way), lastUsed: lastUsed == way,
                    busy: viewModel.isBusy(with: way), identifier: FirstView.identifier(way),
                    action: { viewModel.press(way) })
                    .disabled(viewModel.isBusy)
                if way == .passkey, viewModel.noPasskeyHere {
                    NoPasskeyNote(viewModel: viewModel)
                }
            }
        }
    }
}

#endif
