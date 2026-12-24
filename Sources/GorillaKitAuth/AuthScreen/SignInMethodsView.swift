import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// SignInMethodsView lists the signed-in person's ways into their
// account and lets them add or remove one: Apple, Google (only when the
// app passes `googleIDToken`), an email address (confirmed with the
// emailed code) and a passkey. Removing asks first; removing the last
// way in is refused by the server and explained.
//
// It is a pair of list sections, for an account page's List or Form:
//
//     Form {
//         SignInMethodsView(client: client)
//     }
public struct SignInMethodsView: View {
    @StateObject private var viewModel: SignInMethodsViewModel
    @State private var removing: SignInMethodsViewModel.Row?
    @State private var askingEmail = false
    @State private var emailDraft = ""
    @State private var codeDraft = ""

    public init(
        client: AuthClient,
        passkeyName: String? = nil,
        googleIDToken: SignInMethodsViewModel.GoogleIDTokenProvider? = nil
    ) {
        _viewModel = StateObject(wrappedValue: SignInMethodsViewModel(
            client: client,
            passkeyName: passkeyName,
            googleIDToken: googleIDToken
        ))
    }

    // Test seam, as AuthScreen's.
    internal init(viewModel: SignInMethodsViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    public var body: some View {
        Group {
            if viewModel.state != .signedOut {
                sections
            }
        }
        .disabled(viewModel.state.isBusy)
        .task { await viewModel.load() }
        .alert(AuthScreenStrings.methodsEmailTitle, isPresented: $askingEmail) {
            TextField(AuthScreenStrings.emailPlaceholder, text: $emailDraft)
                .autocorrectionDisabled()
                #if os(iOS)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
            Button(AuthScreenStrings.methodsSendCode) {
                let email = emailDraft
                Task { await viewModel.requestEmailCode(email: email) }
            }
            Button(AuthScreenStrings.cancel, role: .cancel) {}
        } message: {
            Text(AuthScreenStrings.methodsEmailMessage)
        }
        .confirmationDialog(
            String(format: AuthScreenStrings.methodsRemoveTitle, removing?.title ?? ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { row in
            Button(AuthScreenStrings.methodsRemove, role: .destructive) {
                guard let id = row.factorID else { return }
                Task { await viewModel.remove(factorID: id) }
            }
            Button(AuthScreenStrings.cancel, role: .cancel) {}
        } message: { _ in
            Text(AuthScreenStrings.methodsRemoveMessage)
        }
        // The view model's error is the only one: the alert's button
        // dismisses it, and the binding never writes during an update.
        .alert(
            Self.errorTitle(viewModel.error, loading: viewModel.loadFailed),
            isPresented: Binding(get: { viewModel.error != nil }, set: { _ in })
        ) {
            Button(AuthScreenStrings.ok, role: .cancel) { viewModel.dismissError() }
        } message: {
            Text(Self.errorMessage(viewModel.error))
        }
        .onChange(of: viewModel.state) { _, state in
            if state.codeEmail == nil {
                codeDraft = ""
            }
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            if viewModel.state == .loading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("auth.methods.loading")
            }
            ForEach(viewModel.rows) { row in
                methodRow(row)
            }
            if viewModel.canAddAny && viewModel.state != .loading {
                addMenu
            }
        } header: {
            Text(AuthScreenStrings.methodsHeader)
                .textCase(nil)
        }
        if let email = viewModel.state.codeEmail {
            codeSection(email: email)
        }
    }

    @ViewBuilder
    private func methodRow(_ row: SignInMethodsViewModel.Row) -> some View {
        let label = Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                if let detail = row.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            if let provider = SignInProvider(rawValue: row.kind) {
                ProviderMark(provider)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: Self.symbol(for: row.kind))
            }
        }
        .accessibilityIdentifier("auth.methods.row.\(row.kind)")
        if row.factorID != nil {
            // Not role: .destructive, which removes the row at once,
            // before the person has confirmed.
            label
                .swipeActions {
                    Button(AuthScreenStrings.methodsRemove) { removing = row }
                        .tint(.red)
                }
                .contextMenu {
                    Button(AuthScreenStrings.methodsRemove, systemImage: "trash", role: .destructive) { removing = row }
                }
        } else if row.needsConfirming, let email = row.email {
            // An address not yet verified: send it a new code.
            Button {
                Task { await viewModel.requestEmailCode(email: email) }
            } label: {
                HStack {
                    label
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(AuthScreenStrings.methodsVerify)
                }
            }
            .accessibilityIdentifier("auth.methods.verify")
        } else {
            label
        }
    }

    private var addMenu: some View {
        Menu {
            if viewModel.canAddApple {
                Button(AuthScreenStrings.methodApple, systemImage: Self.symbol(for: "apple")) {
                    Task { await viewModel.addApple() }
                }
            }
            if viewModel.canAddGoogle {
                Button(AuthScreenStrings.methodGoogle, systemImage: Self.symbol(for: "google")) {
                    Task { await viewModel.addGoogle() }
                }
            }
            ForEach(viewModel.addableProviders, id: \.self) { provider in
                Button(provider.name) {
                    Task { await viewModel.addProvider(provider) }
                }
            }
            if viewModel.canAddPasskey {
                Button(AuthScreenStrings.methodPasskey, systemImage: Self.symbol(for: "passkey")) {
                    Task { await viewModel.addPasskey() }
                }
            }
            if viewModel.canAddEmail {
                Button(AuthScreenStrings.methodsAddEmail, systemImage: Self.symbol(for: "email")) {
                    emailDraft = ""
                    askingEmail = true
                }
            }
        } label: {
            HStack {
                Label(AuthScreenStrings.methodsAdd, systemImage: "plus")
                if viewModel.state.isBusy {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .accessibilityIdentifier("auth.methods.add")
        #if os(iOS) || os(macOS)
        .background(WindowReader(place: viewModel.place).frame(width: 0, height: 0))
        #endif
    }

    private func codeSection(email: String) -> some View {
        Section {
            TextField(AuthScreenStrings.methodsCodePlaceholder, text: $codeDraft)
                .monospacedDigit()
                #if os(iOS)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                #endif
                .accessibilityIdentifier("auth.methods.code")
            Button(AuthScreenStrings.methodsConfirm) {
                let code = codeDraft
                Task { await viewModel.confirmEmailCode(code) }
            }
            .disabled(codeDraft.allSatisfy(\.isWhitespace))
            Button(AuthScreenStrings.cancel, role: .cancel) {
                codeDraft = ""
                viewModel.cancelEmailCode()
            }
        } header: {
            Text(AuthScreenStrings.methodsCodeHeader)
                .textCase(nil)
        } footer: {
            Text(String(format: AuthScreenStrings.methodsCodeFooter, email))
        }
    }

    // MARK: - Display

    nonisolated static func symbol(for kind: String) -> String {
        switch kind {
        case "apple": return "apple.logo"
        case "google": return "g.circle"
        case "passkey": return "person.badge.key"
        case "password": return "key"
        case "email": return "envelope"
        default: return "person.crop.circle"
        }
    }

    // The last-method refusal gets its own words: what happened and
    // what to do. A failure to load the list says so. Other errors use
    // the error's own description.
    nonisolated static func errorTitle(_ error: AuthError?, loading: Bool = false) -> String {
        if case .lastSignInMethod = error {
            return AuthScreenStrings.methodsLastTitle
        }
        return loading ? AuthScreenStrings.methodsLoadErrorTitle : AuthScreenStrings.methodsErrorTitle
    }

    nonisolated static func errorMessage(_ error: AuthError?) -> String {
        guard let error else { return "" }
        if case .lastSignInMethod = error {
            return AuthScreenStrings.methodsLastMessage
        }
        return error.localizedDescription
    }
}

#endif
