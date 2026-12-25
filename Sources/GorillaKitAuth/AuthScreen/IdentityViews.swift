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
        return style.appName.isEmpty
            ? AuthScreenStrings.identityNewTitle
            : String(format: AuthScreenStrings.identityNewTitleNamed, style.appName)
    }

    // words name the way the other account is signed in to, the first one
    // this window can offer.
    private var words: String {
        let offered = viewModel.waysBack(prompt).first
        let elsewhere = prompt.identity.methods.compactMap(AuthScreenMethod.init(method:)).first { $0 != way }
        guard known, let before = offered ?? elsewhere else {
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
                Text(words)
                    .font(style.font(15))
                    .foregroundStyle(style.palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = viewModel.error?.errorDescription {
                    ErrorLine(message)
                }
            }
            .padding(.top, style.isCircles ? 16 : 20)
        } bottom: {
            VStack(spacing: 10) {
                let ways = viewModel.waysBack(prompt)
                if ways.isEmpty && known {
                    // An account is there, and this window cannot open it:
                    // a second one is still not what is offered first.
                    MainButton(
                        title: AuthScreenStrings.identityAnotherWay, identifier: "auth.identity.anotherWay"
                    ) { viewModel.signInAnotherWay() }
                } else if ways.isEmpty {
                    MainButton(
                        title: AuthScreenStrings.identityAnotherWay, secondary: true,
                        identifier: "auth.identity.anotherWay"
                    ) { viewModel.signInAnotherWay() }
                    MainButton(
                        title: AuthScreenStrings.createNewAccount,
                        busy: viewModel.activity == .createAccount, takesReturn: false, identifier: "auth.primary"
                    ) { create() }
                } else {
                    ForEach(ways, id: \.self) { before in
                        back(before, first: before == ways.first)
                    }
                }
                if known {
                    TextLink(AuthScreenStrings.identitySeparate, identifier: "auth.identity.separate") { create() }
                        .disabled(viewModel.isBusy)
                        .padding(.top, 8)
                }
                if let terms = viewModel.terms {
                    AgreesLine(terms: terms).padding(.top, 2)
                }
            }
            .padding(.top, style.isCircles ? 0 : 24)
        }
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
                way: before, title: FirstView.fullName(before), busy: busy(before),
                identifier: "auth.identity.\(before.rawValue)"
            ) { Task { await viewModel.signInBefore(with: before) } }
            .disabled(viewModel.isBusy)
        } else {
            LastUsedButton(
                way: before, title: FirstView.fullName(before), busy: busy(before), tagged: false,
                identifier: "auth.identity.\(before.rawValue)"
            ) { Task { await viewModel.signInBefore(with: before) } }
            .disabled(viewModel.isBusy)
        }
    }

    private func busy(_ before: AuthScreenMethod) -> Bool {
        switch viewModel.activity {
        case .apple: return before == .apple
        case .google: return before == .google
        case .passkey: return before == .passkey
        case .provider(let p): return before.provider == p
        default: return false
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
