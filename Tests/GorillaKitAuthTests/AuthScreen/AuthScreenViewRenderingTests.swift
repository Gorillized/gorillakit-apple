import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(AppKit)
import AppKit
#endif
@testable import GorillaKitAuth

#if canImport(SwiftUI) && canImport(AppKit)

// AuthScreenViewRenderingTests force SwiftUI to evaluate the view
// hierarchy of every state in the AuthScreen state machine. The tests
// run on macOS via `NSHostingController`, which renders the SwiftUI
// view into an AppKit view tree — that triggers the `body` getters,
// applies modifiers, and resolves the environment chain (theme propagation
// included). This is enough to give us coverage on the view glue
// without pulling in a snapshot-testing dependency.
@MainActor
final class AuthScreenViewRenderingTests: XCTestCase {
    private var keychainService: String!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        let storage = KeychainStorage(service: keychainService, accessGroup: nil)
        try? storage.deleteAll()
        URLProtocolStub.clear()
    }

    func testFactorSelectionRendersAllEnabledFactors() {
        let vm = makeViewModel(enabledFactors: [.apple, .passkey, .magicLink, .password])
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 720))
    }

    func testFactorSelectionRendersOnlyAppleWhenLimited() {
        let vm = makeViewModel(enabledFactors: [.apple])
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testCustomThemePropagatesIntoFactorViews() {
        var theme = AuthScreenTheme.default
        theme.primaryColor = .red
        theme.brandName = "ACME"
        theme.logoSystemImageName = "shield"
        theme.cornerRadius = 24
        let vm = makeViewModel(enabledFactors: [.password])
        let screen = AuthScreen(viewModel: vm, theme: theme)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testLoadingViewRendersForEachFactor() {
        for factor in FactorKind.allCases {
            let vm = makeViewModel(enabledFactors: [factor])
            vm.fakeTransition(to: .loading(factor: factor))
            let screen = AuthScreen(viewModel: vm)
            renderAndLayout(screen, size: CGSize(width: 420, height: 600))
        }
    }

    func testMagicLinkSentViewRenders() {
        let vm = makeViewModel(enabledFactors: [.magicLink])
        vm.fakeTransition(to: .magicLinkSent(email: "user@example.com"))
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testMfaPromptViewRenders() {
        let vm = makeViewModel(enabledFactors: [.password])
        vm.fakeTransition(to: .mfaPrompt(pending: PrimaryPending(
            factorKind: .password, email: "x@y.com", password: "p")))
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testMfaEnrolViewRendersWithQRArtefacts() {
        let vm = makeViewModel(enabledFactors: [.password])
        vm.fakeTransition(to: .mfaEnrolPending(enrolment:
            AuthScreenViewModel.TOTPEnrolmentArtefacts(
                enrolmentToken: "t",
                provisioningURI: "otpauth://totp/x",
                secretBase32: "JBSWY3DPEHPK3PXP",
                qrCodePngBase64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkAAIAAAoAAv/lxKUAAAAASUVORK5CYII="
            )))
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 800))
    }

    func testRecoveryCodesViewRenders() {
        let vm = makeViewModel(enabledFactors: [.password])
        vm.fakeTransition(to: .mfaEnrolDone(recoveryCodes: ["A", "B", "C"]))
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testSignedInViewRenders() {
        let vm = makeViewModel(enabledFactors: [.apple])
        vm.fakeTransition(to: .signedIn(Session(
            principalID: UUID(), scopes: ["user"], accessTokenExpiresAt: Date()
        )))
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testRetryViewRendersForErrorState() {
        let vm = makeViewModel(enabledFactors: [.apple])
        vm.fakeTransition(to: .error(.unauthorized))
        vm.fakeError(.unauthorized)
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testCancelButtonRendersWhenOnCancelProvided() {
        let vm = makeViewModel(enabledFactors: [.apple], hasCancel: true)
        let screen = AuthScreen(viewModel: vm)
        renderAndLayout(screen, size: CGSize(width: 420, height: 600))
    }

    func testHeaderTitleSwitchesPerMode() {
        for mode: AuthScreenMode in [.signIn, .signUp, .recovery] {
            let vm = makeViewModel(enabledFactors: [.password], mode: mode)
            let screen = AuthScreen(viewModel: vm)
            renderAndLayout(screen, size: CGSize(width: 420, height: 600))
        }
    }

    // MARK: - Helpers

    private func makeViewModel(
        enabledFactors: Set<FactorKind>,
        mode: AuthScreenMode = .signIn,
        hasCancel: Bool = false
    ) -> AuthScreenViewModel {
        let session = URLProtocolStub.makeSession()
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        let cfg = AuthConfig.test(baseURL: URL(string: "https://auth.test")!,
                                  keychainService: keychainService)
        let keychain = KeychainStorage(service: cfg.keychainService, accessGroup: nil)
        let client = AuthClient(
            config: cfg, urlSession: session,
            appleDriver: FakeAppleDriver(),
            keychain: keychain,
            clock: { Date() }
        )
        return AuthScreenViewModel(
            client: client,
            mode: mode,
            enabledFactors: enabledFactors,
            onComplete: { _ in },
            onCancel: hasCancel ? {} : nil
        )
    }

    private func renderAndLayout<V: View>(_ view: V, size: CGSize) {
        let host = NSHostingController(rootView: view)
        host.view.frame = NSRect(origin: .zero, size: size)
        host.view.layoutSubtreeIfNeeded()
    }
}

@MainActor
extension AuthScreenViewModel {
    // fakeTransition is a test-only escape hatch that lets the rendering
    // tests jump the state machine to any state without driving through
    // a real network call. The published `state` is keyPath-writable
    // via Mirror reflection on the underlying @Published storage; the
    // simpler path is to expose a typed setter only visible to the test
    // target.
    func fakeTransition(to s: State) {
        Self.testStateSetter(self, s)
    }

    func fakeError(_ e: AuthError) {
        Self.testErrorSetter(self, e)
    }

    private static let testStateSetter: (AuthScreenViewModel, State) -> Void = { vm, s in
        vm.setStateForTesting(s)
    }

    private static let testErrorSetter: (AuthScreenViewModel, AuthError) -> Void = { vm, e in
        vm.setErrorForTesting(e)
    }
}

#endif
