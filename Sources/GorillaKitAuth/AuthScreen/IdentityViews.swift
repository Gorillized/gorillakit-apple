#if canImport(SwiftUI)
import SwiftUI

// IdentityRow is one sign-in of the person's: the provider's mark, and
// its name or the address it gave.
struct IdentityRow: View {
    let way: AuthScreenMethod
    let words: String
    var ticked = false
    private var style = WindowStyle()

    init(way: AuthScreenMethod, words: String, ticked: Bool = false) {
        self.way = way
        self.words = words
        self.ticked = ticked
    }

    var body: some View {
        HStack(spacing: 12) {
            WayIcon(way)
                .foregroundStyle(style.palette.ink)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(words)
                .font(style.font(16))
                .foregroundStyle(style.palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if ticked {
                Image(systemName: "checkmark")
                    .font(style.font(14, .semibold))
                    .foregroundStyle(style.palette.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(
            RoundedRectangle(cornerRadius: style.isCircles ? 16 : 10, style: .continuous)
                .fill(style.palette.fill))
        .accessibilityElement(children: .combine)
    }
}

// IdentityPromptView asks before an account is made for an Apple, Google
// or provider account nobody signed up with. Where another account has
// the same address, it leads there first.
struct IdentityPromptView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let prompt: IdentityPrompt
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, prompt: IdentityPrompt) {
        self.viewModel = viewModel
        self.prompt = prompt
    }

    private var known: Bool { prompt.identity.accountExists }
    private var way: AuthScreenMethod { AuthScreenMethod(prompt.pending.factorKind) }
    private var provider: String { FirstView.shortName(way) }

    private var title: String {
        if known { return AuthScreenStrings.identityKnownTitle }
        return NoAccountView.title(appName: style.appName)
    }

    // words name the way the other account is signed in to, the first one
    // this window can offer.
    private var words: String {
        let offered = viewModel.waysBack(prompt).first
        let elsewhere = prompt.identity.methods.compactMap(AuthScreenMethod.init(method:)).first { $0 != way }
        guard let before = offered ?? elsewhere else {
            return style.appName.isEmpty
                ? String(format: AuthScreenStrings.identityNewSub, provider)
                : String(format: AuthScreenStrings.identityNewSubNamed, provider, style.appName)
        }
        let name: String
        switch before {
        case .magicLink: name = AuthScreenStrings.identityAnEmailCode
        case .passkey: name = AuthScreenStrings.identityAPasskey
        case .password: name = AuthScreenStrings.identityAPassword
        default: name = FirstView.shortName(before)
        }
        return offered != nil && viewModel.connectsIdentity(prompt)
            ? String(format: AuthScreenStrings.identityKnownConnects, name, provider)
            : String(format: AuthScreenStrings.identityKnownAgain, name)
    }

    var body: some View {
        StepFrame(
            icon: .logo,
            title: title,
            leave: viewModel.leave(in: style.layout, step: "identity"),
            identifier: "auth.identity"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let email = prompt.identity.email {
                    IdentityRow(way: way, words: email)
                }
                if known {
                    Text(words)
                        .font(style.font(15))
                        .foregroundStyle(style.palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = viewModel.error?.errorDescription {
                    ErrorLine(message)
                }
                if !known {
                    // New people are most of who comes here: the button is
                    // right under who they are.
                    newAccount
                }
            }
            .padding(.top, style.isCircles ? 16 : 20)
        } bottom: {
            if known { existing }
        }
    }

    private var newAccount: some View {
        VStack(spacing: 10) {
            NoAccountView.createButton(busy: viewModel.activity == .createAccount) { create() }
            if let terms = viewModel.terms {
                AgreesLine(terms: terms).padding(.top, 2)
            }
            haveAccount
            .multilineTextAlignment(.center)
            // Its two lines at large text sizes count in the card's height.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
            .disabled(viewModel.isBusy)
        }
        .frame(maxWidth: .infinity)
    }

    // haveAccount is for someone who has an account: "Find it" asks for the
    // email they used before, "Sign in" goes to the first screen.
    @ViewBuilder
    private var haveAccount: some View {
        if viewModel.offersFinding(prompt, in: style.layout) {
            TextLink(
                AuthScreenStrings.identityHaveFind, lead: AuthScreenStrings.identityHave,
                identifier: "auth.identity.find"
            ) { viewModel.findAccount() }
        } else if style.isSimple {
            TextLink(
                AuthScreenStrings.footerSignIn, lead: AuthScreenStrings.identityHave,
                identifier: "auth.identity.anotherWay"
            ) { viewModel.signInAnotherWay() }
        } else {
            TextLink(AuthScreenStrings.identityHaveSignIn, identifier: "auth.identity.anotherWay") {
                viewModel.signInAnotherWay()
            }
        }
    }

    private var existing: some View {
        VStack(spacing: 10) {
            let ways = viewModel.waysBack(prompt)
            if ways.isEmpty {
                // An account is there, and this window cannot open it: a
                // second one is still not what is offered first.
                MainButton(
                    title: AuthScreenStrings.identityAnotherWay, identifier: "auth.identity.anotherWay"
                ) { viewModel.signInAnotherWay() }
            } else {
                ForEach(ways, id: \.self) { before in
                    back(before, first: before == ways.first)
                }
            }
            TextLink(AuthScreenStrings.identitySeparate, identifier: "auth.identity.separate") { create() }
                .disabled(viewModel.isBusy)
                .padding(.top, 8)
            if let terms = viewModel.terms {
                AgreesLine(terms: terms).padding(.top, 2)
            }
        }
        .padding(.top, style.isCircles ? 0 : 24)
    }

    private func create() {
        Task { await viewModel.createAccountForIdentity() }
    }

    // Apple's and the others' buttons keep the look their makers ask for;
    // the emailed code is the window's own.
    @ViewBuilder
    private func back(_ before: AuthScreenMethod, first: Bool) -> some View {
        if before.isEmail {
            MainButton(
                title: before == .password
                    ? AuthScreenStrings.identityUsePassword : AuthScreenStrings.identityUseEmailCode,
                busy: viewModel.activity == .email,
                secondary: !first, identifier: "auth.identity.email"
            ) { Task { await viewModel.signInBefore(with: before) } }
        } else if !style.isCircles {
            ClassicMethodButton(
                way: before, title: FirstView.fullName(before), busy: viewModel.isBusy(with: before),
                identifier: "auth.identity.\(before.rawValue)"
            ) { Task { await viewModel.signInBefore(with: before) } }
            .disabled(viewModel.isBusy)
        } else {
            LastUsedButton(
                way: before, title: FirstView.fullName(before), busy: viewModel.isBusy(with: before), tagged: false,
                identifier: "auth.identity.\(before.rawValue)"
            ) { Task { await viewModel.signInBefore(with: before) } }
            .disabled(viewModel.isBusy)
        }
    }
}

// FindAccountView is "Find it": it asks for the email the person used
// before, for a code to it, and has the other ways to sign in under it.
struct FindAccountView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let prompt: IdentityPrompt
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, prompt: IdentityPrompt) {
        self.viewModel = viewModel
        self.prompt = prompt
    }

    private var words: String {
        viewModel.connectsIdentity(prompt)
            ? String(
                format: AuthScreenStrings.identityFindConnects,
                FirstView.shortName(AuthScreenMethod(prompt.pending.factorKind)))
            : AuthScreenStrings.identityFindSub
    }

    var body: some View {
        let invalid = viewModel.entryProblem == .invalidEmail
        let ways = viewModel.waysToFind(prompt)
        StepFrame(
            icon: .logo,
            title: AuthScreenStrings.identityFindTitle,
            sub: Text(words),
            leave: viewModel.leave(in: style.layout, step: "findAccount"),
            identifier: "auth.findAccount"
        ) {
            VStack(alignment: .leading, spacing: 24) {
                StepField(
                    label: AuthScreenStrings.fieldYourEmail,
                    text: $viewModel.email,
                    kind: .email,
                    placeholder: AuthScreenStrings.fieldYourEmail,
                    invalid: invalid,
                    busy: viewModel.activity == .email,
                    dimmed: viewModel.email.isEmpty,
                    error: invalid ? AuthScreenStrings.errorInvalidEmail : viewModel.error?.errorDescription,
                    errorBelow: invalid,
                    buttonTitle: AuthScreenStrings.continueButton,
                    identifier: "auth.email",
                    // An iPhone's keyboard would cover the ways.
                    focuses: ways.isEmpty || FirstView.focusesEmail,
                    onSubmit: { Task { await viewModel.submitOtherEmail() } })
                    .disabled(viewModel.isBusy && viewModel.activity != .email)
                if !ways.isEmpty {
                    WayRows(viewModel: viewModel, ways: ways, lastUsed: viewModel.lastUsed)
                }
            }
            .padding(.top, style.isCircles ? 14 : 22)
        }
    }
}

// ConnectedView follows the way the person signed in before: the new one
// opens the same account from now on.
struct ConnectedView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let connected: ConnectedIdentity
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, connected: ConnectedIdentity) {
        self.viewModel = viewModel
        self.connected = connected
    }

    var body: some View {
        StepFrame(
            icon: .done,
            title: String(
                format: AuthScreenStrings.identityConnectedTitle,
                FirstView.shortName(AuthScreenMethod(connected.added))),
            sub: Text(AuthScreenStrings.identityConnectedSub),
            classicMark: .done,
            identifier: "auth.connected"
        ) {
            VStack(spacing: 8) {
                ForEach([connected.before, connected.added], id: \.self) { kind in
                    let way = AuthScreenMethod(kind)
                    IdentityRow(way: way, words: FirstView.shortName(way), ticked: true)
                }
            }
            .padding(.top, style.isCircles ? 16 : 22)
        } bottom: {
            MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.primary") {
                viewModel.finishConnected()
            }
            .padding(.top, style.isCircles ? 0 : 24)
        }
    }
}

#endif
