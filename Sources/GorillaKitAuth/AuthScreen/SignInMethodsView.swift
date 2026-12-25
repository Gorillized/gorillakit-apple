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
    // The provider of this draw; the view model keeps the first one's.
    private let googleIDToken: SignInMethodsViewModel.GoogleIDTokenProvider?
    @State private var removing: SignInMethodsViewModel.Row?
    @State private var askingEmail = false
    @State private var emailDraft = ""
    @State private var codeDraft = ""

    public init(
        client: AuthClient,
        passkeyName: String? = nil,
        googleIDToken: SignInMethodsViewModel.GoogleIDTokenProvider? = nil
    ) {
        self.googleIDToken = googleIDToken
        _viewModel = StateObject(wrappedValue: SignInMethodsViewModel(
            client: client,
            passkeyName: passkeyName,
            googleIDToken: googleIDToken
        ))
    }

    // Test seam, as AuthScreen's.
    internal init(viewModel: SignInMethodsViewModel) {
        googleIDToken = nil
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
            MethodKindIcon(kind: row.kind)
                .frame(width: 22, height: 22)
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
                Button {
                    Task { await viewModel.addApple() }
                } label: {
                    menuLabel(AuthScreenStrings.methodApple, kind: "apple")
                }
            }
            if viewModel.canAddGoogle {
                Button {
                    let provider = googleIDToken
                    Task {
                        if let provider {
                            await viewModel.addGoogle(using: provider)
                        } else {
                            await viewModel.addGoogle()
                        }
                    }
                } label: {
                    menuLabel(AuthScreenStrings.methodGoogle, kind: "google")
                }
            }
            ForEach(viewModel.addableProviders, id: \.self) { provider in
                Button {
                    Task { await viewModel.addProvider(provider) }
                } label: {
                    menuLabel(provider.name, kind: provider.rawValue)
                }
            }
            if viewModel.canAddPasskey {
                Button {
                    Task { await viewModel.addPasskey() }
                } label: {
                    menuLabel(AuthScreenStrings.methodPasskey, kind: "passkey")
                }
            }
            if viewModel.canAddEmail {
                Button {
                    emailDraft = ""
                    askingEmail = true
                } label: {
                    menuLabel(AuthScreenStrings.methodsAddEmail, kind: "email")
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

    // menuLabel is a menu item: a menu draws an Image and no other view,
    // so the mark comes as one.
    private func menuLabel(_ title: String, kind: String) -> some View {
        Label {
            Text(title)
        } icon: {
            MethodKindIcon.menuImage(for: kind)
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

// MethodKindIcon is the sign-in window's own icon for a kind of way in,
// as the server names them.
struct MethodKindIcon: View {
    let kind: String

    var body: some View {
        switch kind {
        // Black or white, never a list's tint.
        case "apple": AppleMark().foregroundStyle(.primary)
        case "google": GoogleMark()
        case "passkey": GlyphIcon(.key)
        case "password": GlyphIcon(.lock)
        case "email": GlyphIcon(.mail)
        default:
            if let provider = SignInProvider(rawValue: kind) {
                ProviderMark(provider)
            } else {
                GlyphIcon(.symbol("person.crop.circle"))
            }
        }
    }

    // keepsItsColours is whether the mark has colours of its own; the
    // others take the text's.
    static func keepsItsColours(_ kind: String) -> Bool {
        kind == "google" || kind == "claude"
    }

    @MainActor private static var drawn: [String: CGImage] = [:]

    // menuImage is the icon as an image, drawn once per kind.
    @MainActor static func menuImage(for kind: String) -> Image {
        let scale: CGFloat = 3
        if drawn[kind] == nil {
            let renderer = ImageRenderer(content: MethodKindIcon(kind: kind)
                .foregroundStyle(.black)
                .frame(width: 22, height: 22))
            renderer.scale = scale
            drawn[kind] = renderer.cgImage
        }
        guard let image = drawn[kind] else { return Image(systemName: "person.crop.circle") }
        return Image(decorative: image, scale: scale)
            .renderingMode(keepsItsColours(kind) ? .original : .template)
    }
}

#endif
