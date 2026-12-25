import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The screens only the simple layout has. It asks for an email and
// never which way to sign in; the ways are behind "Other ways".

// SimpleFirstView is the first screen: the way last used on this device
// and "or", the email field with Continue under it, Continue with Apple
// where the project has it, and "Other ways" for the rest. In a project
// without email every way stands here.
struct SimpleFirstView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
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
                } else {
                    if let way = viewModel.wayOnTop {
                        WayOnTop(
                            viewModel: viewModel, way: way,
                            alone: !viewModel.showsEmail && viewModel.waysOnCard.isEmpty)
                    }
                    if viewModel.showsEmail {
                        email
                    } else {
                        WayRows(viewModel: viewModel, ways: viewModel.waysOnCard)
                    }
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
            lastUsed: viewModel.emailWasLast,
            leads: viewModel.continueLeads,
            onSubmit: { Task { await viewModel.submitEmail() } })
            .disabled(viewModel.isBusy && viewModel.activity != .email)
        if viewModel.appleStandsFirst {
            WayButton(
                way: .apple, title: FirstView.fullName(.apple),
                busy: viewModel.isBusy(with: .apple), identifier: FirstView.identifier(.apple),
                action: { viewModel.press(.apple) })
                .disabled(viewModel.isBusy)
        }
        // A passkey asked for from "You already have an account" is
        // answered here.
        if viewModel.passkeyNotePlace == .underEmail {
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

// WayOnTop is what a known device sees above the rest of the first
// screen: the way last used on it, and "or" where something follows.
struct WayOnTop: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let way: AuthScreenMethod
    // alone: nothing follows it.
    let alone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LastUsedButton(
                way: way, title: FirstView.fullName(way), busy: viewModel.isBusy(with: way),
                identifier: FirstView.identifier(way), action: { viewModel.press(way) })
                .disabled(viewModel.isBusy)
            if viewModel.passkeyNotePlace == .onTop {
                NoPasskeyNote(viewModel: viewModel)
                    .padding(.top, 14)
            }
            if !alone {
                OrDivider()
                    // Much more than between the button and "Last used".
                    .padding(.top, 20)
                    .padding(.bottom, 6)
            }
        }
    }
}

// OtherWaysView is behind "Other ways": the rest of the project's ways
// to sign in, in its order.
struct OtherWaysView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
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
                WayRows(viewModel: viewModel, ways: viewModel.otherWays)
            }
            .padding(.top, 14)
        }
    }
}

// WayRows is a list of ways to sign in, one full-width row each, all of
// one shape.
struct WayRows: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let ways: [AuthScreenMethod]
    var lastUsed: AuthScreenMethod?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ways, id: \.self) { way in
                WayButton(
                    way: way, title: FirstView.fullName(way), lastUsed: lastUsed == way,
                    busy: viewModel.isBusy(with: way), listed: true, identifier: FirstView.identifier(way),
                    action: { viewModel.press(way) })
                    .disabled(viewModel.isBusy)
                    // "Last used" is under its own button, clear of the next.
                    .padding(.bottom, lastUsed == way ? 8 : 0)
                if way == .passkey, viewModel.noPasskeyHere {
                    NoPasskeyNote(viewModel: viewModel)
                }
            }
        }
    }
}

#endif
