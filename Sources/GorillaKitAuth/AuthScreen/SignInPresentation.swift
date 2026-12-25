import Foundation
#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// The one-line way to adopt the sign-in window.
//
//     @State private var signingIn = false
//
//     Button("Sign in") { signingIn = true }
//         .gkSignIn(isPresented: $signingIn, auth: auth, theme: theme) { session in
//             // signed in; the window has closed
//         }
//
// or, with the button included:
//
//     SignInButton(auth: auth, theme: theme) { session in … }

public extension View {
    // gkSignIn presents gkit's sign-in window while isPresented is
    // true. On an iPhone it is the system's sheet, which slides up from
    // the bottom and is as tall as its step; on an iPad and a Mac, a
    // card centred over the app, which is dimmed behind it (on a Mac the
    // card is a panel of its own over the app's window). It closes
    // itself when the person signs in (after onComplete), presses its X
    // (Escape on a Mac) or swipes the sheet down.
    // If the window cannot be shown (the presenting view is in no
    // window), isPresented is set back to false.
    //
    // A person who closes the window while a request is under way
    // does not stop it: if it opens the session, the session is stored
    // (auth.session publishes it) and onComplete is still called. A
    // provider's web page (GitHub, X, Claude, ChatGPT) is not a request
    // yet: however the window goes, by its X or by isPresented, the
    // page goes with it and nobody is signed in.
    //
    // methods, when given, are the ways to sign in to show; otherwise
    // the window asks auth what the project offers. methodOrder is
    // the same with an order: the ways to show, drawn in that order
    // (it wins over methods). google is the app's Google provider;
    // without one there is no Google button.
    func gkSignIn(
        isPresented: Binding<Bool>,
        auth: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onComplete: @escaping (Session) -> Void = { _ in }
    ) -> some View {
        modifier(SignInPresenter(
            isPresented: isPresented, auth: auth, mode: mode, theme: theme,
            methods: methods, methodOrder: methodOrder, google: google, onComplete: onComplete))
    }

    // gkConnectAgent presents the same window on its "Connect an
    // agent" step, for an account screen's own button: the person
    // types the code their AI agent shows, sees what it asks for, and
    // allows or denies it. Someone who is not signed in is taken
    // through the sign-in first.
    //
    // code, when given, is put in the field (a code from a link the
    // app was opened with). It is never sent on its own: the person
    // presses Continue, then Allow. onOutcome hears how it ended; the
    // window closes on "Done".
    func gkConnectAgent(
        isPresented: Binding<Bool>,
        auth: AuthClient,
        theme: AuthScreenTheme = .default,
        code: String? = nil,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onOutcome: @escaping (AgentConnectOutcome) -> Void = { _ in }
    ) -> some View {
        modifier(SignInPresenter(
            isPresented: isPresented, auth: auth, mode: .connectAgent, theme: theme,
            methods: methods, methodOrder: methodOrder, google: google, agentCode: code, onAgentOutcome: onOutcome,
            onComplete: { _ in }))
    }
}

struct SignInPresenter: ViewModifier {
    @Binding var isPresented: Bool
    let auth: AuthClient
    let mode: AuthScreenMode
    let theme: AuthScreenTheme
    let methods: Set<FactorKind>?
    var methodOrder: [AuthScreenMethod]?
    let google: GoogleSignInProvider?
    var agentCode: String?
    var onAgentOutcome: ((AgentConnectOutcome) -> Void)?
    let onComplete: (Session) -> Void
    // The window is not drawn inside the view that presents it, so
    // what that view's environment says of language, direction, light
    // or dark and text size is handed over.
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var link = WindowLink()

    private var screen: AuthScreen {
        AuthScreen(
            auth: auth,
            mode: mode,
            theme: theme,
            methods: methods,
            methodOrder: methodOrder,
            google: google,
            agentCode: agentCode,
            onAgentOutcome: onAgentOutcome,
            onComplete: { session in
                onComplete(session)
                isPresented = false
            },
            onCancel: { isPresented = false }
        )
        .linked(link)
    }

    private func inherited<Window: View>(_ window: Window) -> some View {
        window
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        // The card is the window: a see-through panel over the app's
        // window (see MacCardPanel.swift), not a sheet.
        content.background {
            MacCardPresenter(isPresented: $isPresented, link: link) {
                inherited(screen.floatingCard())
            }
        }
        #else
        // An iPhone's window is a sheet; an iPad's is centred over the
        // dimmed app and fades in.
        let sheet = BottomSheet.fits
        content.background {
            DialogPresenter(isPresented: $isPresented, link: link, sheet: sheet) {
                inherited(sheet ? screen.inBottomSheet() : screen.overDimmedBackdrop())
            }
        }
        #endif
    }
}

#if canImport(UIKit)
// DialogPresenter shows a view over the app: over the whole screen with
// a clear background and a cross-fade, which SwiftUI's own sheet and
// cover do not offer (UIKit's `.overFullScreen` keeps the app visible
// behind the window's dimmed backdrop), or, with `sheet`, in the
// system's bottom sheet (see BottomSheet).
struct DialogPresenter<Dialog: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var link: WindowLink?
    var sheet = false
    @ViewBuilder let dialog: () -> Dialog

    @MainActor
    final class Coordinator {
        var host: DialogHost<Dialog>?
        var link: WindowLink?
        var sheet: BottomSheet?
        let loop = PresentLoop()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.link = link
        if isPresented {
            if let host = coordinator.host {
                host.rootView = dialog()
                return
            }
            let host = DialogHost(rootView: dialog())
            if sheet {
                let bottom = BottomSheet(link: link)
                bottom.hold(host)
                coordinator.sheet = bottom
            } else {
                host.modalPresentationStyle = .overFullScreen
                host.modalTransitionStyle = .crossDissolve
                host.view.backgroundColor = .clear
            }
            // The app's tint, as the presenting view has it.
            host.view.tintColor = anchor.view.tintColor
            coordinator.host = host
            let binding = $isPresented
            // Dismissed from outside (the app dismissed what is under
            // it, or another window closing took it along): the
            // binding follows, so the app's button works again.
            host.onGone = { [weak coordinator, weak host] in
                guard let coordinator, coordinator.host === host else { return }
                coordinator.loop.cancel()
                coordinator.host = nil
                // The person swiped the sheet down: that is its X.
                if coordinator.sheet?.swiped == true { coordinator.link?.cancel?() }
                coordinator.sheet = nil
                coordinator.link?.gone?()
                binding.wrappedValue = false
            }
            // `present` is dropped without a word while the app is in
            // the middle of a presentation of its own (it closes a
            // sheet and opens this in the same turn), so the loop
            // tries, looks whether the window is up, and tries again;
            // if it never comes up, isPresented goes back to false.
            coordinator.loop.start(
                shown: { [weak host] in host?.presentingViewController != nil },
                show: { [weak anchor, weak host, weak coordinator] in
                    guard let host, coordinator?.host === host,
                          let presenter = anchor.flatMap(DialogPresenter.presenter(for:)) else { return }
                    presenter.present(host, animated: true)
                },
                failed: { [weak coordinator, weak host] in
                    if coordinator?.host === host { coordinator?.host = nil }
                    binding.wrappedValue = false
                })
        } else if let host = coordinator.host {
            coordinator.loop.cancel()
            coordinator.host = nil
            coordinator.sheet = nil
            host.onGone = nil
            link?.gone?()
            DialogPresenter.dismiss(host)
        }
    }

    static func dismantleUIViewController(_ anchor: UIViewController, coordinator: Coordinator) {
        coordinator.loop.cancel()
        if let host = coordinator.host {
            host.onGone = nil
            coordinator.link?.gone?()
            host.presentingViewController?.dismiss(animated: false)
        }
        coordinator.host = nil
    }

    // presenter is the view controller to present from: the topmost
    // one presented in the anchor's window. Nil while there is none to
    // present from now: the anchor is in no window, or the top one is
    // on its way in or out.
    static func presenter(for anchor: UIViewController) -> UIViewController? {
        anchor.view.window?.rootViewController.flatMap(DialogPresenting.top(from:))
    }

    // dismiss closes the window. It asks the view controller that
    // presented the window: asked itself, a window with something
    // presented over it (Google's or a passkey's sheet) would close
    // that and stay.
    // Under a finger already pulling the sheet down, UIKit drops a
    // dismissal: it waits, and closes the sheet if it was let go.
    static func dismiss(_ host: UIViewController) {
        if host.isBeingDismissed, let pull = host.transitionCoordinator {
            pull.animate(alongsideTransition: nil) { [weak host] context in
                guard context.isCancelled else { return }
                // Once the let-go sheet has settled.
                Task { @MainActor in host?.presentingViewController?.dismiss(animated: true) }
            }
            return
        }
        host.presentingViewController?.dismiss(animated: true)
    }
}

// DialogHost is the window's view controller. It says when it went
// away without the presenter closing it.
final class DialogHost<Dialog: View>: UIHostingController<Dialog> {
    var onGone: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covered by a sheet over it, it is still presented; gone, it
        // is being dismissed or has no presenter left.
        if isBeingDismissed || presentingViewController == nil {
            let gone = onGone
            onGone = nil
            gone?()
        }
    }
}

// DialogPresenting finds where to present from.
enum DialogPresenting {
    @MainActor
    static func top(from root: UIViewController) -> UIViewController? {
        var top = root
        while let next = top.presentedViewController {
            if next.isBeingDismissed { return nil }
            top = next
        }
        if top.isBeingPresented || top.transitionCoordinator != nil { return nil }
        return top
    }
}
#endif

// SignInButton is a button that opens the sign-in window. It takes the
// app's own button style; its label is "Sign in" unless another is
// given.
public struct SignInButton<Label: View>: View {
    private let auth: AuthClient
    private let mode: AuthScreenMode
    private let theme: AuthScreenTheme
    private let methods: Set<FactorKind>?
    private let methodOrder: [AuthScreenMethod]?
    private let google: GoogleSignInProvider?
    private let onComplete: (Session) -> Void
    private let label: Label
    @State private var presented = false

    public init(
        auth: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onComplete: @escaping (Session) -> Void = { _ in },
        @ViewBuilder label: () -> Label
    ) {
        self.auth = auth
        self.mode = mode
        self.theme = theme
        self.methods = methods
        self.methodOrder = methodOrder
        self.google = google
        self.onComplete = onComplete
        self.label = label()
    }

    public var body: some View {
        Button(action: { presented = true }) { label }
            .tapFeedback(on: presented)
            .gkSignIn(
                isPresented: $presented, auth: auth, mode: mode, theme: theme,
                methods: methods, methodOrder: methodOrder, google: google, onComplete: onComplete)
    }
}

public extension SignInButton where Label == Text {
    // A button that says "Sign in" (or "Sign up" in that mode), in the
    // window's own words.
    init(
        auth: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onComplete: @escaping (Session) -> Void = { _ in }
    ) {
        self.init(
            auth: auth, mode: mode, theme: theme, methods: methods, methodOrder: methodOrder, google: google, onComplete: onComplete
        ) {
            Text(mode == .signUp ? AuthScreenStrings.signUpTitle : AuthScreenStrings.signInTitle)
        }
    }
}

// ConnectAgentButton is a button that opens the window on "Connect an
// agent" (see gkConnectAgent). It takes the app's own button style.
public struct ConnectAgentButton<Label: View>: View {
    private let auth: AuthClient
    private let theme: AuthScreenTheme
    private let methods: Set<FactorKind>?
    private let methodOrder: [AuthScreenMethod]?
    private let google: GoogleSignInProvider?
    private let onOutcome: (AgentConnectOutcome) -> Void
    private let label: Label
    @State private var presented = false

    public init(
        auth: AuthClient,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onOutcome: @escaping (AgentConnectOutcome) -> Void = { _ in },
        @ViewBuilder label: () -> Label
    ) {
        self.auth = auth
        self.theme = theme
        self.methods = methods
        self.methodOrder = methodOrder
        self.google = google
        self.onOutcome = onOutcome
        self.label = label()
    }

    public var body: some View {
        Button(action: { presented = true }) { label }
            .tapFeedback(on: presented)
            .gkConnectAgent(
                isPresented: $presented, auth: auth, theme: theme,
                methods: methods, methodOrder: methodOrder, google: google, onOutcome: onOutcome)
    }
}

public extension ConnectAgentButton where Label == Text {
    // A button that says "Connect an AI agent", in the window's own
    // words.
    init(
        auth: AuthClient,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        onOutcome: @escaping (AgentConnectOutcome) -> Void = { _ in }
    ) {
        self.init(auth: auth, theme: theme, methods: methods, methodOrder: methodOrder, google: google, onOutcome: onOutcome) {
            Text(AuthScreenStrings.connectAgentButton)
        }
    }
}

#endif
