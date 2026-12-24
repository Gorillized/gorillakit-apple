import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(AppKit)
import AppKit
#endif
@testable import GorillaKitAuth

// What a review and a live run of the sign-in window found: every step
// can be left, the one screen of the circles layout also signs up,
// onCancel never follows onComplete, a window that cannot be shown
// gives the button back, a code being checked keeps the keyboard, and
// a keychain that fails is not called the network. And the "Powered by
// gkit" line.
@MainActor
final class SignInWindowFixTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    // MARK: - A way back or out of every step

    #if canImport(SwiftUI) && DEBUG
    // Every step the window has, in both layouts, has a way back or
    // out: a leave of its own (X, Back, a link) or a main button that
    // leaves ("Done", "Start again"). "Code expired" in classic had
    // none.
    func testEveryStepOfBothLayoutsCanBeLeft() {
        for layout in AuthScreenLayout.allCases {
            let theme = AuthScreenGallery.previewTheme(layout)
            for item in AuthScreenGallery.items {
                let vm = AuthScreenGallery.model(item, theme: theme)
                // The window is presented: its presenter can close it.
                vm.hostClose = {}
                let leave = vm.leave(in: layout)
                XCTAssertTrue(
                    leave != nil || vm.leavesByMainButton, "\(item.name) cannot be left (\(layout))")
                // Classic draws a back or a text leave as a link: it
                // needs its words.
                if layout == .classic, let leave, leave.kind != .close {
                    XCTAssertNotNil(leave.classic, "\(item.name) has no link to leave by in classic")
                }
                if let leave {
                    XCTAssertFalse(leave.title.isEmpty, item.name)
                    XCTAssertFalse(leave.identifier.isEmpty, item.name)
                }
            }
        }
    }

    // The expired code is left the way the live one is.
    func testAnExpiredCodeCanBeLeftInClassic() throws {
        let theme = AuthScreenGallery.previewTheme(.classic)
        let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "code-expired" })
        let vm = AuthScreenGallery.model(item, theme: theme)
        let leave = try XCTUnwrap(vm.leave(in: .classic))
        XCTAssertEqual(leave.classic, .beside(AuthScreenStrings.change))
        leave.action()
        XCTAssertEqual(vm.state, .entry)
    }

    // Escape (and VoiceOver's escape) is the step's leave; where the
    // main button leaves, it is that.
    func testEscapeLeavesTheStep() throws {
        let theme = AuthScreenGallery.previewTheme(.circles)
        let password = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "password" })
        let vm = AuthScreenGallery.model(password, theme: theme)
        XCTAssertEqual(vm.entryStep, .password)
        vm.leaveStep(in: .circles)
        XCTAssertEqual(vm.entryStep, .first)

        let done = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "agent-done-denied" })
        let ended = AuthScreenGallery.model(done, theme: theme, closable: false)
        ended.leaveStep(in: .circles)
        XCTAssertNotEqual(ended.state, .agentDone(.denied), "Escape on the outcome is Done")

        // Nothing leaves while the window is busy.
        let busy = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "code-checking" })
        let checking = AuthScreenGallery.model(busy, theme: theme)
        let before = checking.state
        checking.leaveStep(in: .circles)
        XCTAssertEqual(checking.state, before)
    }

    // A window the app embedded without onCancel draws no X: there is
    // nothing it could do.
    func testAWindowThatCannotCloseDrawsNoX() throws {
        let theme = AuthScreenGallery.previewTheme(.circles)
        let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "sign-in" })
        let vm = AuthScreenGallery.model(item, theme: theme, closable: false)
        XCTAssertFalse(vm.closes)
        XCTAssertNil(vm.leave(in: .circles))
        vm.hostClose = {}
        XCTAssertTrue(vm.closes)
        XCTAssertEqual(vm.leave(in: .circles)?.kind, .close)
    }
    #endif

    // MARK: - mode: .signUp in the circles layout

    // The circles layout has one screen for signing in and signing up.
    // A window opened with mode .signUp shows that screen: every way
    // including Agent, the password step, and a passkey that signs in
    // and never makes an account.
    func testSignUpModeInCirclesIsTheOneMergedScreen() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sign_in_options" {
                return .init(statusCode: 200, data: Data(
                    #"{"methods":["apple","passkey","password","magic_link","agent"],"google_client_ids":[]}"#.utf8))
            }
            if request.url?.path.hasSuffix("/begin") == true {
                return .init(statusCode: 200, data: Data(
                    #"{"options":{"publicKey":{"challenge":"Y2hhbGxlbmdlLWJ5dGVz"}}}"#.utf8))
            }
            return .init(statusCode: 200, data: self.sessionOK())
        }
        let driver = FakePasskeyDriver()
        let vm = makeViewModel(mode: .signUp, passkey: driver)
        XCTAssertEqual(vm.view, .signUp, "classic opens on Sign up")
        vm.mergesSignUp = true
        await vm.loadOptions()
        XCTAssertEqual(vm.view, .signIn)
        XCTAssertEqual(vm.orderedWays, [.apple, .passkey, .password, .agent])
        XCTAssertTrue(vm.showsAgentRow)
        // The Sign up view cannot be shown while merged.
        vm.show(.signUp)
        XCTAssertEqual(vm.view, .signIn)

        await vm.signInWithPasskey()
        XCTAssertEqual(driver.registerCalls, 0, "a passkey on the one screen never makes an account")
        let paths = URLProtocolStub.recordedRequests().compactMap { $0.url?.path }
        XCTAssertFalse(paths.contains { $0.contains("signup") }, "\(paths)")
        XCTAssertTrue(paths.contains { $0.contains("webauthn") }, "\(paths)")

        // Back in classic the app's mode is there again.
        let classic = makeViewModel(mode: .signUp)
        classic.mergesSignUp = true
        classic.mergesSignUp = false
        XCTAssertEqual(classic.view, .signUp)
    }

    // MARK: - onCancel never follows onComplete

    // "Done" on "You're signed in" comes after the app has heard
    // onComplete: it must not hear onCancel as well. Done closes the
    // window only where its presenter can, and is not drawn otherwise.
    func testDoneOnSignedInNeverCallsOnCancel() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.sessionOK()) }
        var completed = 0, cancelled = 0, closed = 0
        let vm = makeViewModel(onComplete: { _ in completed += 1 }, onCancel: { cancelled += 1 })
        vm.setOptionsForTesting(methods: [.apple], terms: nil)
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(completed, 1)

        XCTAssertFalse(vm.canCloseSignedIn, "with no presenter to close it, Done is not drawn")
        XCTAssertFalse(vm.leavesByMainButton)
        XCTAssertNil(vm.leave(in: .circles), "nor an X")
        vm.closeSignedIn()
        vm.leaveStep(in: .circles)
        XCTAssertEqual(cancelled, 0)
        XCTAssertEqual(completed, 1)

        vm.hostClose = { closed += 1 }
        XCTAssertTrue(vm.canCloseSignedIn)
        vm.closeSignedIn()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(cancelled, 0, "the app heard onComplete: it never hears onCancel")
        XCTAssertEqual(completed, 1)
    }

    // The X before signing in is still the app's onCancel; with none,
    // the presenter's own way.
    func testTheXIsOnCancelElseThePresentersOwn() {
        var cancelled = 0, closed = 0
        let vm = makeViewModel(onCancel: { cancelled += 1 })
        vm.hostClose = { closed += 1 }
        vm.cancel()
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(closed, 0)

        let bare = makeViewModel()
        bare.hostClose = { closed += 1 }
        bare.cancel()
        XCTAssertEqual(closed, 1)
    }

    // MARK: - A window that cannot be shown

    // The presenter tries until the window is up.
    func testThePresenterTriesAgainUntilTheWindowIsUp() {
        let loop = PresentLoop()
        loop.wait = 0.01
        var shown = false, attempts = 0, failed = false
        // The first two tries are dropped, as UIKit drops a `present`
        // in the middle of another transition.
        loop.start(
            shown: { shown },
            show: {
                attempts += 1
                if attempts == 3 { shown = true }
            },
            failed: { failed = true })
        spin(0.4)
        XCTAssertTrue(shown)
        XCTAssertEqual(attempts, 3, "no more tries once it is up")
        XCTAssertFalse(failed)
    }

    // A window that never comes up (the presenting view is in no
    // window) gives up, once, so isPresented goes back to false and
    // the app's button works again.
    func testAPresenterThatNeverSucceedsGivesUpOnce() {
        let loop = PresentLoop()
        loop.wait = 0.005
        loop.limit = 4
        var attempts = 0, failures = 0
        loop.start(shown: { false }, show: { attempts += 1 }, failed: { failures += 1 })
        spin(0.4)
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(loop.tries, 4)
    }

    // Closing the window while it is still trying stops the tries and
    // is not a failure.
    func testCancellingThePresenterStopsItQuietly() {
        let loop = PresentLoop()
        loop.wait = 0.02
        var attempts = 0, failures = 0
        loop.start(shown: { false }, show: { attempts += 1 }, failed: { failures += 1 })
        spin(0.03)
        loop.cancel()
        let soFar = attempts
        spin(0.2)
        XCTAssertEqual(attempts, soFar)
        XCTAssertEqual(failures, 0)
    }

    #if os(macOS) && canImport(SwiftUI)
    // On a Mac the window is a see-through panel over the app's
    // window: as large as it, and never smaller than the card needs to
    // turn over and to carry the line under it.
    func testTheMacPanelCoversTheAppsWindowAndLeavesTheCardRoom() {
        let big = MacCardCoordinator.frame(over: NSRect(x: 100, y: 100, width: 1000, height: 700))
        XCTAssertEqual(big, NSRect(x: 100, y: 100, width: 1000, height: 700))
        let small = MacCardCoordinator.frame(over: NSRect(x: 100, y: 100, width: 300, height: 200))
        XCTAssertEqual(small.size, MacCardCoordinator.leastSize)
        XCTAssertEqual(small.midX, 250)
        XCTAssertEqual(small.midY, 200)
        XCTAssertGreaterThanOrEqual(MacCardCoordinator.leastSize.width, WindowCard.width(.circles, in: 2000) + 100)
        // Under the 300-point card there is room for the credit line.
        XCTAssertGreaterThanOrEqual((MacCardCoordinator.leastSize.height - 300) / 2, 60)
    }

    // The panel opens over the app's window, see-through and without a
    // frame or shadow of its own, dims the window behind it, and is
    // gone again when closed.
    func testTheMacPanelOpensOverTheWindowAndCloses() throws {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView(frame: .zero)
        parent.contentView?.addSubview(anchor)
        let coordinator = MacCardCoordinator()
        var gaveUp = false
        coordinator.onGaveUp = { gaveUp = true }
        coordinator.show(AnyView(Text("card")), from: anchor)
        spin(0.2)
        let panel = try XCTUnwrap(coordinator.panel)
        XCTAssertTrue(parent.childWindows?.contains(panel) ?? false)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow, "no second shape around the card")
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertEqual(panel.frame.size, parent.frame.size)
        XCTAssertTrue(parent.contentView?.subviews.contains { $0 is ShadeView } ?? false)
        XCTAssertFalse(gaveUp)

        coordinator.close(animated: false)
        XCTAssertNil(coordinator.panel)
        XCTAssertFalse(parent.childWindows?.contains(panel) ?? false)
        XCTAssertFalse(parent.contentView?.subviews.contains { $0 is ShadeView } ?? true)
        parent.close()
    }

    // A view in no window cannot show the panel: it gives up.
    func testTheMacPanelGivesUpWithoutAWindow() {
        let coordinator = MacCardCoordinator()
        coordinator.loop.wait = 0.005
        coordinator.loop.limit = 3
        var gaveUp = 0
        coordinator.onGaveUp = { gaveUp += 1 }
        coordinator.show(AnyView(Text("card")), from: NSView(frame: .zero))
        spin(0.3)
        XCTAssertNil(coordinator.panel)
        XCTAssertEqual(gaveUp, 1)
    }
    #endif

    // MARK: - A code being checked

    #if canImport(SwiftUI) && DEBUG
    // While a code is checked the field stays live, so the keyboard
    // stays up, and what is typed meanwhile is dropped.
    func testTypingWhileACodeIsCheckedChangesNothing() throws {
        let theme = AuthScreenGallery.previewTheme(.circles)
        let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "code-checking" })
        let vm = AuthScreenGallery.model(item, theme: theme)
        XCTAssertEqual(vm.activity, .code)
        let before = vm.code
        XCTAssertNil(vm.codeChanged(to: before + "9"))
        XCTAssertNil(vm.codeChanged(to: ""))
        XCTAssertEqual(vm.code, before)

        let agent = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "agent-code-typed" })
        let agentModel = AuthScreenGallery.model(agent, theme: theme)
        let typed = agentModel.agentCode
        agentModel.setActivityForTesting(.agent)
        agentModel.agentCodeChanged(to: "ZZZZZZZZ")
        XCTAssertEqual(agentModel.agentCode, typed)
    }
    #endif

    // MARK: - What went wrong

    // A keychain that would not save is not "the network".
    func testAKeychainFailureIsNotCalledTheNetwork() {
        let keychain = AuthScreenViewModel.reading(KeychainStorage.KeychainError.unhandled(-34018))
        XCTAssertEqual(keychain, AuthError.keychain(status: -34018))
        XCTAssertNotEqual(keychain.errorDescription, AuthError.network(code: -1009).errorDescription)

        XCTAssertEqual(AuthScreenViewModel.reading(URLError(.notConnectedToInternet)), .network(code: -1009))
        XCTAssertEqual(AuthScreenViewModel.reading(AuthError.rateLimited(retryAfter: 3)), .rateLimited(retryAfter: 3))
        struct Odd: Error {}
        let odd = AuthScreenViewModel.reading(Odd())
        XCTAssertEqual(odd, .unexpectedStatus(status: 0, code: nil))
        XCTAssertNotEqual(odd.errorDescription, AuthError.network(code: -1009).errorDescription)
    }

    // MARK: - "Powered by gkit"

    #if canImport(SwiftUI)
    // The line is shown unless the project turned it off; what the app
    // says wins either way.
    func testTheCreditFollowsTheProjectUnlessTheAppSays() throws {
        XCTAssertTrue(AuthScreenTheme().creditShown, "shown by default")
        XCTAssertTrue(AuthScreenTheme().resolving(nil).creditShown)
        XCTAssertTrue(AuthScreenTheme().resolving(SignInLook()).creditShown)
        XCTAssertTrue(AuthScreenTheme().resolving(SignInLook(hideCredit: false)).creditShown)
        XCTAssertFalse(AuthScreenTheme().resolving(SignInLook(hideCredit: true)).creditShown)
        // The app's word wins over the project's.
        XCTAssertTrue(AuthScreenTheme(showsCredit: true).resolving(SignInLook(hideCredit: true)).creditShown)
        XCTAssertFalse(AuthScreenTheme(showsCredit: false).resolving(SignInLook()).creditShown)
        XCTAssertFalse(AuthScreenTheme(showsCredit: false).resolving(nil).creditShown)
    }

    // `look.hide_credit` is optional, and one of the wrong type is
    // read as absent, with the rest of the look kept.
    func testHideCreditIsDecodedAndOptional() throws {
        func look(_ json: String) throws -> SignInLook? {
            try JSONDecoder().decode(SignInLookEnvelope.self, from: Data(json.utf8)).look
        }
        XCTAssertEqual(try look(#"{"look":{"hide_credit":true}}"#)?.hideCredit, true)
        XCTAssertEqual(try look(#"{"look":{"hide_credit":false}}"#)?.hideCredit, false)
        XCTAssertNil(try look(#"{"look":{"layout":"classic"}}"#)?.hideCredit)
        XCTAssertNil(try look(#"{"methods":[]}"#))
        let odd = try XCTUnwrap(try look(#"{"look":{"hide_credit":"yes","app_name":"DiveLab"}}"#))
        XCTAssertNil(odd.hideCredit)
        XCTAssertEqual(odd.appName, "DiveLab")
        XCTAssertTrue(AuthScreenTheme().resolving(odd).creditShown)
    }

    // Only the first screen carries the line: the one screen of
    // circles, and classic's Sign in and Sign up views.
    func testTheCreditIsOnlyOnTheFirstScreen() {
        let theme = AuthScreenTheme()
        XCTAssertTrue(AuthScreen.showsCredit(step: "entry", layout: .circles, theme: theme))
        XCTAssertTrue(AuthScreen.showsCredit(step: "entry", layout: .classic, theme: theme))
        for step in ["password", "code", "noAccount", "terms", "mfa", "restore", "enrolStart", "enrol", "codes", "done",
                     "agentCode", "agentApproval", "agentDone"] {
            for layout in AuthScreenLayout.allCases {
                XCTAssertFalse(AuthScreen.showsCredit(step: step, layout: layout, theme: theme), step)
            }
        }
        XCTAssertFalse(
            AuthScreen.showsCredit(step: "entry", layout: .circles, theme: AuthScreenTheme(showsCredit: false)))
    }

    #if DEBUG
    // Every step of the gallery names itself one of the steps above,
    // and only the first screens are the credit's.
    func testOnlyTheGallerysFirstScreensCarryTheCredit() {
        for layout in AuthScreenLayout.allCases {
            let theme = AuthScreenGallery.previewTheme(layout)
            let carrying = AuthScreenGallery.items.filter {
                AuthScreen.showsCredit(
                    step: AuthScreenGallery.model($0, theme: theme).stepID, layout: layout, theme: theme)
            }.map(\.name)
            for name in carrying {
                XCTAssertTrue(
                    name.hasPrefix("sign-in") || name.hasPrefix("sign-up") || name.hasPrefix("email"),
                    "\(name) is not a first screen (\(layout))")
            }
            XCTAssertTrue(carrying.contains("sign-in"))
        }
    }
    #endif

    // The mark is the seven dots: four solid, three faint.
    func testTheMarkHasSevenDots() {
        XCTAssertEqual(GkitMark.solid.count, 4)
        XCTAssertEqual(GkitMark.faint.count, 3)
        let path = GkitMark.Dots(centres: GkitMark.solid + GkitMark.faint)
            .path(in: CGRect(x: 0, y: 0, width: 28, height: 26))
        // Every dot is inside the mark's box.
        XCTAssertTrue(CGRect(x: -0.01, y: -0.01, width: 28.02, height: 26.02).contains(path.boundingRect))
        XCTAssertEqual(AuthScreenStrings.creditLabel, "Powered by gkit")
    }

    // An app's own wording written for more places than the window
    // fills is drawn without the raw %4$@.
    func testAnOverridesExtraPlacesAreNotPrintedRaw() {
        XCTAssertEqual(RichText.plain("%1$@ asked %2$@ from %3$@.", ["Claude", "just now", "1.2.3.4"]),
                       "Claude asked just now from 1.2.3.4.")
        XCTAssertEqual(RichText.plain("%2$@: %1$@", ["a", "b"]), "b: a", "a translation may move them")
        XCTAssertEqual(RichText.plain("%1$@ (%4$@, %5$@) %2$@", ["a", "b", "c"]), "a (, ) b")
        XCTAssertEqual(RichText.plain("100% of %1$@", ["it"]), "100% of it")
    }
    #endif

    #if canImport(UIKit) && canImport(SwiftUI)
    // The UIKit host dims the app only where it is presented over it;
    // pushed or embedded it stands on a ground of its own.
    func testTheUIKitHostReadsHowItIsShown() {
        typealias Host = AuthScreenUIHostController
        XCTAssertEqual(Host.setting(presented: true, hasParent: false, style: .overFullScreen), .overApp)
        XCTAssertEqual(Host.setting(presented: true, hasParent: false, style: .pageSheet), .sheet)
        XCTAssertEqual(Host.setting(presented: true, hasParent: true, style: .overFullScreen), .embedded)
        XCTAssertEqual(Host.setting(presented: false, hasParent: true, style: .overFullScreen), .embedded)
        XCTAssertEqual(Host.setting(presented: false, hasParent: false, style: .overFullScreen), .embedded)
    }
    #endif

    // MARK: - Helpers

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func makeViewModel(
        mode: AuthScreenMode = .signIn,
        passkey: PasskeyDriver? = nil,
        onComplete: @escaping (Session) -> Void = { _ in },
        onCancel: (() -> Void)? = nil
    ) -> AuthScreenViewModel {
        let config = AuthConfig(baseURL: baseURL, webAuthnRPID: "example.com", keychainService: keychainService)
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            passkeyDriver: passkey ?? FakePasskeyDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        return AuthScreenViewModel(
            auth: client, mode: mode, methods: nil, google: nil,
            uptime: { Date().timeIntervalSinceReferenceDate },
            defaults: UserDefaults(suiteName: "gk.tests." + keychainService) ?? .standard,
            onComplete: onComplete, onCancel: onCancel)
    }

    private nonisolated func sessionOK() -> Data {
        Data(#"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)","factor_id":"\#(principalID.uuidString)"}"#.utf8)
    }
}
