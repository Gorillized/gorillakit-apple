import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

// GitHub, X, Claude and ChatGPT in the sign-in window, and the "No
// account yet" step, against a server that answers from a script and a
// stand-in for the web sheet.
@MainActor
final class ProviderWindowTests: XCTestCase {
    private var keychainService: String!
    private var defaultsName: String!
    private var defaults: UserDefaults!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
        defaultsName = "gk.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: defaultsName)
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        defaults.removePersistentDomain(forName: defaultsName)
        URLProtocolStub.clear()
    }

    // MARK: - Which are drawn

    func testTheyAreDrawnInAuthsOrderAndOnlyWithAReturnURL() async {
        let methods = #"["chatgpt","apple","x","magic_link","claude","github"]"#
        serve(options: methods)
        let vm = makeViewModel()
        await vm.loadOptions()
        XCTAssertEqual(vm.orderedWays, [.chatgpt, .apple, .x, .magicLink, .claude, .github])
        XCTAssertEqual(vm.orderedWays(for: .signUp), vm.orderedWays, "signing up offers them too")
        XCTAssertEqual(vm.rows, [.apple, .github, .x, .claude, .chatgpt], "the usual order")

        let without = makeViewModel(returnURL: nil)
        await without.loadOptions()
        XCTAssertFalse(without.hasProviders)
        XCTAssertEqual(without.orderedWays, [.apple, .magicLink])
        await without.signInWithProvider(.x)
        XCTAssertNil(without.error)
        XCTAssertNil(request("/v1/sign_in_providers/x/start"), "nothing starts without a way back")
    }

    // A project has them only when it is set up with each: when auth
    // cannot be reached they are not guessed at.
    func testTheyAreNotOfferedOnAGuess() async {
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        let vm = makeViewModel()
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.apple, .google, .passkey, .magicLink, .password])
    }

    func testTheirNamesAndIdentifiers() {
        XCTAssertEqual(
            SignInProvider.allCases.map { AuthScreenMethod(FactorKind($0)).rawValue }, ["github", "x", "claude", "chatgpt"])
        #if canImport(SwiftUI)
        let ways: [AuthScreenMethod] = [.github, .x, .claude, .chatgpt]
        XCTAssertEqual(ways.map(FirstView.shortName), ["GitHub", "X", "Claude", "ChatGPT"])
        XCTAssertEqual(ways.map(FirstView.fullName), [
            "Continue with GitHub", "Continue with X", "Continue with Claude", "Continue with ChatGPT"])
        XCTAssertEqual(FirstView.spokenName(.x), "Sign in with X")
        XCTAssertEqual(FirstView.identifier(.chatgpt), "auth.row.chatgpt")
        #endif
    }

    // MARK: - Signing in

    func testASignInOpensTheSessionAndIsLastUsed() async {
        serve()
        var completed: Session?
        let vm = makeViewModel(onComplete: { completed = $0 })
        await vm.signInWithProvider(.claude)
        XCTAssertEqual(completed?.principalID, principalID)
        XCTAssertNil(vm.activity)
        XCTAssertEqual(vm.lastUsed, .claude)
        XCTAssertTrue(vm.isLastUsed(.claude))
        XCTAssertFalse(vm.isLastUsed(.chatgpt))
    }

    func testCancellingLeavesTheFirstScreenWithNoError() async {
        serve()
        for web in [
            FakeWebDriver { _ in throw CancellationError() },
            FakeWebDriver(back: "divelab://sign-in?gk_signin_error=cancelled&gk_provider=github"),
        ] {
            let vm = makeViewModel(web: web)
            vm.email = "alex@example.com"
            await vm.signInWithProvider(.github)
            XCTAssertEqual(vm.state, .entry)
            XCTAssertNil(vm.error)
            XCTAssertNil(vm.activity)
            XCTAssertNil(vm.lastUsed)
            XCTAssertEqual(vm.email, "alex@example.com")
        }
        XCTAssertNil(request("/v1/sessions/provider"))
    }

    func testAFailureNamesTheProvider() async {
        // The provider's page; auth unable to reach the provider; a
        // ticket auth does not take.
        serve()
        var vm = makeViewModel(web: FakeWebDriver(back: "divelab://sign-in?gk_signin_error=failed&gk_provider=x"))
        await vm.signInWithProvider(.x)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with X. Try again.")
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.errorIsOfAButton, "classic says it over the buttons, not at the email field")

        serve(start: (503, "E_AUTH_PROVIDER_UNAVAILABLE"))
        vm = makeViewModel()
        await vm.signInWithProvider(.chatgpt)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with ChatGPT. Try again.")

        serve(start: (403, "E_AUTH_FACTOR_DISABLED"))
        vm = makeViewModel()
        await vm.signInWithProvider(.claude)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with Claude. Try again.")

        serve(session: [.refused(500, "E_INTERNAL")])
        vm = makeViewModel()
        await vm.signInWithProvider(.x)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with X. Try again.")

        serve(session: [.refused(401, "E_AUTH_PROVIDER_TICKET_INVALID")])
        vm = makeViewModel()
        await vm.signInWithProvider(.github)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with GitHub. Try again.")
        XCTAssertNil(vm.activity)
    }

    // Closing the window while the page is up takes the page away, and
    // nobody is signed in after it.
    func testClosingTheWindowTakesThePageAway() async {
        serve()
        let up = expectation(description: "the page is up")
        let gone = expectation(description: "the page went away")
        let web = FakeWebDriver { _ in
            up.fulfill()
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                gone.fulfill()
                throw error
            }
            return URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=x")!
        }
        var cancelled = false, completed = false
        let vm = makeViewModel(web: web, onComplete: { _ in completed = true }, onCancel: { cancelled = true })
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await fulfillment(of: [up], timeout: 5)
        XCTAssertEqual(vm.activity, .provider(.x))
        XCTAssertTrue(vm.waitsForProvider)
        vm.cancel()
        await fulfillment(of: [gone], timeout: 5)
        await signingIn.value
        XCTAssertTrue(cancelled)
        XCTAssertFalse(completed)
        XCTAssertNil(vm.error)
        XCTAssertNil(vm.activity)
        XCTAssertNil(request("/v1/sessions/provider"))
    }

    // MARK: - What can follow the page

    func testTheAuthenticatorCodeSendsTheSameTicketAgain() async throws {
        serve(session: [.refused(401, "E_AUTH_MFA_REQUIRED"), .refused(401, "E_AUTH_MFA_INVALID"), .ok])
        let web = FakeWebDriver(back: Self.back(.github))
        let vm = makeViewModel(web: web)
        await vm.signInWithProvider(.github)
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        await vm.submitMFA(code: "000000")
        XCTAssertEqual(vm.error, .mfaInvalid)
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(web.shown.count, 1, "the page was shown once")
        let sent = bodies("/v1/sessions/provider")
        XCTAssertEqual(sent.map { $0["mfa_code"] as? String }, [nil, "000000", "123456"])
        XCTAssertEqual(Set(sent.compactMap { $0["ticket"] as? String }), ["t"])
        XCTAssertEqual(Set(sent.compactMap { $0["verifier"] as? String }).count, 1)
        XCTAssertEqual(vm.lastUsed, .github)
    }

    // Ten minutes over the authenticator's code: the ticket is dead,
    // so the window starts again and says so.
    func testATicketThatDiedAtTheAuthenticatorStartsAgain() async {
        serve(session: [.refused(401, "E_AUTH_MFA_REQUIRED"), .refused(401, "E_AUTH_PROVIDER_TICKET_INVALID")])
        let vm = makeViewModel()
        await vm.signInWithProvider(.x)
        await vm.submitMFA(code: "123456")
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with X. Try again.")
    }

    func testRestoringAnAccountThenItsAuthenticator() async {
        serve(session: [
            .refused(403, "E_AUTH_PRINCIPAL_DELETION_PENDING"), .refused(401, "E_AUTH_MFA_REQUIRED"), .ok,
        ])
        let vm = makeViewModel()
        await vm.signInWithProvider(.chatgpt)
        guard case .restorePrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        await vm.restoreAccount()
        guard case .mfaPrompt = vm.state else { return XCTFail("state is \(vm.state)") }
        await vm.submitMFA(code: "123456")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(bodies("/v1/sessions/provider").map { $0["restore"] as? Bool }, [nil, true, true])
    }

    func testTheTermsStepFollowsAndTheTickOnSignUpIsSent() async {
        serve(session: [.terms])
        let vm = makeViewModel()
        await vm.signInWithProvider(.github)
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(prompt.newAccount)
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.lastUsed, .github, "the terms step ends the same sign-in")

        serve()
        let signUp = makeViewModel(mode: .signUp)
        signUp.setOptionsForTesting(
            methods: [.github], terms: ProjectTerms(version: "v7", termsURL: "https://example.com/terms"))
        signUp.agreesToTerms = true
        await signUp.signInWithProvider(.github)
        XCTAssertEqual(
            request("/v1/sessions/provider")?.value(forHTTPHeaderField: AuthClient.termsAgreedHeader), "v7")
    }

    func testAPendingAgentIsAskedAboutAfterTheReturn() async {
        serve(session: [.terms])
        var completed = false
        let vm = makeViewModel(onComplete: { _ in completed = true })
        vm.setAgentForTesting(offered: true, docURL: nil)
        vm.connectAgent()
        vm.agentCodeChanged(to: "BCDFGHJK")
        await vm.continueWithAgentCode()
        XCTAssertTrue(vm.signingInForAgent)
        await vm.signInWithProvider(.claude)
        guard case .terms = vm.state else { return XCTFail("state is \(vm.state)") }
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .agentApproval(let approval) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(approval.name, "Helper")
        XCTAssertFalse(completed)
    }

    // On the way to an agent the first screen has Back, not X: Back
    // while the page is up takes the page away and stays.
    func testBackWhileThePageIsUpLeavesThePage() async {
        serve()
        let up = expectation(description: "the page is up")
        let vm = makeViewModel(web: FakeWebDriver { _ in
            up.fulfill()
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        })
        vm.setAgentForTesting(offered: true, docURL: nil, code: "BCDFGHJK", signingIn: true)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await fulfillment(of: [up], timeout: 5)
        vm.backToAgentCode()
        await signingIn.value
        XCTAssertEqual(vm.state, .entry)
        XCTAssertTrue(vm.signingInForAgent)
        XCTAssertNil(vm.activity)
        vm.backToAgentCode()
        XCTAssertEqual(vm.state, .agentCode)
    }

    // MARK: - No account yet

    func testARightCodeWithNoAccountAsksThenMakesIt() async {
        serve(code: [.refused(409, "E_AUTH_NO_ACCOUNT"), .terms])
        let vm = await codeStep()
        await vm.submitCode("482915")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .noAccount)
        XCTAssertEqual(entry.email, "new@example.com")
        XCTAssertNil(vm.error)
        #if canImport(SwiftUI)
        XCTAssertEqual(vm.stepID, "noAccount")
        XCTAssertFalse(vm.goesBack)
        #endif
        // Nothing typed or pressed for the code step does anything here.
        XCTAssertNil(vm.codeChanged(to: "111111"))
        await vm.submitCode()
        XCTAssertEqual(bodies("/v1/sessions/email_code").count, 1)

        await vm.createAccount()
        guard case .terms(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(prompt.newAccount)
        let sent = bodies("/v1/sessions/email_code")
        XCTAssertEqual(sent.map { $0["code"] as? String }, ["482915", "482915"])
        XCTAssertEqual(sent.map { $0["create_account"] as? Bool }, [nil, true])
        XCTAssertEqual(sent.last?["email"] as? String, "new@example.com")
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.lastUsed, .magicLink)
    }

    func testAWrongCodeStillSaysOnlyThatItIsWrong() async {
        serve(code: [.refused(401, "E_AUTH_EMAIL_CODE_INVALID")])
        let vm = await codeStep()
        await vm.submitCode("000000")
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .wrong)
    }

    func testUseAnotherEmailGoesBackWithTheAddressKept() async {
        serve(code: [.refused(409, "E_AUTH_NO_ACCOUNT")])
        let vm = await codeStep()
        await vm.submitCode("482915")
        vm.goBack()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.email, "new@example.com")
    }

    // The code ran out of tries or time meanwhile: back to the code
    // step, and the new code it sends is a sign-up's, which makes the
    // account without asking again.
    func testACodeThatDiedMeanwhileIsReplacedByASignUpCode() async {
        serve(code: [.refused(409, "E_AUTH_NO_ACCOUNT"), .refused(401, "E_AUTH_EMAIL_CODE_INVALID")])
        let vm = await codeStep()
        await vm.submitCode("482915")
        await vm.createAccount()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .wrong)
        await vm.resendCode()
        XCTAssertEqual(
            bodies("/v1/sessions/magic_link/request").map { $0["kind"] as? String }, ["signin", "signup"])
    }

    func testAFailedRequestKeepsTheStep() async {
        serve(code: [.refused(409, "E_AUTH_NO_ACCOUNT"), .refused(500, "E_INTERNAL"), .ok])
        let vm = await codeStep()
        await vm.submitCode("482915")
        await vm.createAccount()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .noAccount)
        XCTAssertNotNil(vm.error)
        await vm.createAccount()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    // The email's link, opened in the app, is told the same, and the
    // same link makes the account.
    func testALinkWithNoAccountAsksThenMakesIt() async {
        serve(link: [.refused(409, "E_AUTH_NO_ACCOUNT"), .terms])
        let vm = await codeStep()
        await vm.didReceiveMagicLinkToken("link")
        guard case .emailCode(let entry) = vm.state, entry.phase == .noAccount else {
            return XCTFail("state is \(vm.state)")
        }
        await vm.createAccount()
        guard case .terms = vm.state else { return XCTFail("state is \(vm.state)") }
        let sent = bodies("/v1/sessions/magic_link/redeem")
        XCTAssertEqual(sent.map { $0["token"] as? String }, ["link", "link"])
        XCTAssertEqual(sent.map { $0["create_account"] as? Bool }, [nil, true])
        XCTAssertEqual(bodies("/v1/sessions/magic_link/request").count, 1, "no second email")
    }

    // A link that died on the step cannot be pressed again for ever:
    // the code step offers a new email, a sign-up's.
    func testALinkThatDiedMeanwhileOffersANewEmail() async {
        serve(link: [.refused(409, "E_AUTH_NO_ACCOUNT"), .refused(401, "E_AUTH_MAGIC_LINK_EXPIRED")])
        let vm = await codeStep()
        await vm.didReceiveMagicLinkToken("link")
        await vm.createAccount()
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.phase, .expired)
        await vm.resendCode()
        XCTAssertEqual(bodies("/v1/sessions/magic_link/request").last?["kind"] as? String, "signup")
    }

    #if canImport(SwiftUI)
    func testBackAndUseAnotherEmailAreToldApart() async {
        serve(code: [.refused(409, "E_AUTH_NO_ACCOUNT")])
        let vm = await codeStep()
        await vm.submitCode("482915")
        XCTAssertEqual(vm.leave(in: .circles)?.identifier, "auth.back")
        XCTAssertEqual(vm.leave(in: .classic)?.identifier, "auth.noAccount.anotherEmail", "classic draws only this one")
    }
    #endif

    // MARK: - The app takes the window away (Mac)

    #if os(macOS) && canImport(SwiftUI)
    private final class Flags: ObservableObject {
        @Published var presented = true
        @Published var there = true
    }

    private struct Screen: View {
        @ObservedObject var flags: Flags
        let vm: AuthScreenViewModel
        let link: WindowLink

        var body: some View {
            if flags.there {
                Color.clear.background {
                    MacCardPresenter(isPresented: $flags.presented, link: link) {
                        AuthScreen(viewModel: vm).linked(link).floatingCard()
                    }
                }
            }
        }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    // shown puts the window up, as an app does, over a window of its own.
    private func shown(
        _ vm: AuthScreenViewModel, style: NSWindow.StyleMask = [.titled, .closable]
    ) async -> (Flags, NSWindow) {
        let flags = Flags()
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: style,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(flags: flags, vm: vm, link: WindowLink()))
        window.orderFront(nil)
        for _ in 0..<40 where window.childWindows?.isEmpty != false { await pause(0.05) }
        await pause(0.2)
        XCTAssertTrue(window.childWindows?.first is CardPanel, "the card did not come up")
        return (flags, window)
    }

    func testThePageComesUpFromTheAppsWindowUnderTheCard() async {
        let vm = makeViewModel()
        let (flags, window) = await shown(vm)
        XCTAssertTrue(vm.place.window === window)
        XCTAssertFalse(vm.place.isGone)
        flags.presented = false
        await pause(0.6)
        XCTAssertTrue(vm.place.isGone)
        window.close()
    }

    func testTheAppTakingTheWindowAwayEndsThePage() async {
        let ways: [(String, (Flags, NSWindow) -> Void)] = [
            ("isPresented", { flags, _ in flags.presented = false }),
            ("the presenting view goes", { flags, _ in flags.there = false }),
            ("the app's window closes", { _, window in window.close() }),
        ]
        for (name, takeAway) in ways {
            serve()
            let up = expectation(description: "the page is up")
            let web = FakeWebDriver { _ in
                up.fulfill()
                try await Task.sleep(for: .seconds(30))
                return URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=x")!
            }
            var heard = 0
            let vm = makeViewModel(web: web, onComplete: { _ in heard += 1 })
            let (flags, window) = await shown(vm)
            let started = Date()
            let signingIn = Task { await vm.signInWithProvider(.x) }
            await fulfillment(of: [up], timeout: 5)
            takeAway(flags, window)
            await signingIn.value
            XCTAssertLessThan(Date().timeIntervalSince(started), 10, name)
            XCTAssertNil(vm.activity, name)
            XCTAssertNil(vm.error, name)
            XCTAssertEqual(heard, 0, name)
            XCTAssertNil(request("/v1/sessions/provider"), name)
            window.close()
        }
    }

    // A menu bar app's window closes as the browser comes forward: the
    // sign-in goes on and the app hears of it. With no page up its
    // closing is a cancel, and the app's own isPresented = false ends
    // the page there as anywhere.
    func testAWindowThatClosesItselfDoesNotEndThePage() async {
        for goesAway in [{ (f: Flags, w: NSWindow) in w.close() },
                         { (f: Flags, w: NSWindow) in w.orderOut(nil); f.there = false }] {
            serve()
            let up = expectation(description: "the page is up")
            let web = FakeWebDriver { _ in
                up.fulfill()
                try await Task.sleep(for: .seconds(1.5))
                return URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=x")!
            }
            var completed: Session?, cancelled = false
            let vm = makeViewModel(web: web, onComplete: { completed = $0 }, onCancel: { cancelled = true })
            let (flags, window) = await shown(vm, style: [.nonactivatingPanel, .borderless])
            let signingIn = Task { await vm.signInWithProvider(.x) }
            await fulfillment(of: [up], timeout: 5)
            goesAway(flags, window)
            await signingIn.value
            XCTAssertEqual(completed?.principalID, principalID)
            XCTAssertFalse(cancelled)
            window.close()
        }

        var cancelled = false
        let idle = makeViewModel(onCancel: { cancelled = true })
        let (_, window) = await shown(idle, style: [.nonactivatingPanel, .borderless])
        window.close()
        await pause(0.2)
        XCTAssertTrue(cancelled)

        let up = expectation(description: "the page is up")
        let vm = makeViewModel(web: FakeWebDriver { _ in
            up.fulfill()
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        })
        let (flags, menu) = await shown(vm, style: [.nonactivatingPanel, .borderless])
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await fulfillment(of: [up], timeout: 5)
        flags.presented = false
        await signingIn.value
        XCTAssertNil(vm.activity)
        XCTAssertNil(vm.error)
        menu.close()
    }

    // A window that is only out of sight is still there; closed, it is
    // not, unless it is one that closes itself when the browser comes.
    func testOnlyClosingAWindowCounts() {
        func made(_ style: NSWindow.StyleMask) -> NSWindow {
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: style, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderFront(nil)
            return window
        }
        for (style, counts) in [
            (NSWindow.StyleMask([.titled, .closable]), true), ([.borderless], false),
            ([.titled, .nonactivatingPanel], false),
        ] {
            let window = made(style), place = WindowPlace(window)
            place.stand()
            XCTAssertFalse(place.isGone)
            window.orderOut(nil)
            XCTAssertFalse(place.isGone, "out of sight")
            window.close()
            XCTAssertEqual(place.isGone, counts, "\(style)")
        }
    }

    // The step's own loop on a Mac: the app closes its window under a
    // direct call, with no sign-in window of gkit's to say so.
    func testTheStepEndsWhenTheAppsWindowCloses() async {
        final class Browser: WebSession {
            var begun = false, ended = 0
            func begin(from step: WebSignInStep) -> Bool {
                begun = true
                return true
            }
            func end() { ended += 1 }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let place = WindowPlace(window), browser = Browser()
        place.stand()
        let step = WebSignInStep(place: place, look: .milliseconds(50), makeSession: { _, _, _ in browser })
        var ended = false
        let running = Task {
            defer { ended = true }
            return try await step.run(url: URL(string: "https://provider.test")!, callbackScheme: "x")
        }
        await pause(0.6)
        XCTAssertTrue(browser.begun)
        XCTAssertFalse(ended, "the window is there")
        window.close()
        do {
            _ = try await running.value
            XCTFail("nothing was thrown")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(browser.ended, 1)
    }

    // No animation may ever end (it does not here): the closed card is
    // taken off its window all the same.
    func testAClosedCardLeavesItsWindow() async {
        let vm = makeViewModel()
        let (flags, window) = await shown(vm)
        for _ in 0..<2 {
            flags.presented = false
            for _ in 0..<100 where window.childWindows?.isEmpty == false { await pause(0.05) }
            XCTAssertEqual(window.childWindows?.count ?? 0, 0)
            flags.presented = true
            for _ in 0..<100 where window.childWindows?.isEmpty != false { await pause(0.05) }
            XCTAssertEqual(window.childWindows?.count, 1)
        }
        window.close()
    }

    // The page has come back and its ticket is on its way to auth: the
    // sign-in runs to its end, and the app hears of the session, also
    // on the way to an agent's approval nobody is there to answer.
    func testARedeemUnderWayFinishesWithoutTheWindow() async {
        for forAgent in [false, true] {
            let redeeming = expectation(description: "the ticket was sent")
            serve(onRedeem: {
                redeeming.fulfill()
                Thread.sleep(forTimeInterval: 0.8)
            })
            var completed: Session?
            let vm = makeViewModel(onComplete: { completed = $0 })
            if forAgent { vm.setAgentForTesting(offered: true, docURL: nil, code: "BCDFGHJK", signingIn: true) }
            let (flags, window) = await shown(vm)
            let signingIn = Task { await vm.signInWithProvider(.x) }
            await fulfillment(of: [redeeming], timeout: 5)
            flags.presented = false
            await signingIn.value
            XCTAssertEqual(completed?.principalID, principalID)
            guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
            XCTAssertNil(vm.activity)
            XCTAssertNil(request("/v1/agent/device/request"))
            window.close()
        }
    }
    #endif

    // MARK: - The marks

    #if canImport(SwiftUI)
    // Every mark fills its 24-point square to the edge or near it, and
    // stays inside it.
    func testTheMarksFillTheirSquare() throws {
        for provider in SignInProvider.allCases {
            let box = try XCTUnwrap(ProviderMark.outlines[provider]).boundingRect
            XCTAssertTrue(CGRect(x: -0.05, y: -0.05, width: 24.1, height: 24.1).contains(box), "\(provider): \(box)")
            XCTAssertGreaterThan(max(box.width, box.height), 20, "\(provider): \(box)")
        }
    }

    // An SVG arc, against circles whose size is known.
    func testArcsAreRead() {
        let circle = SVGPath.path("M0 5A5 5 0 0 1 10 5A5 5 0 0 1 0 5Z").boundingRect
        XCTAssertEqual(circle.minX, 0, accuracy: 0.01)
        XCTAssertEqual(circle.minY, 0, accuracy: 0.01)
        XCTAssertEqual(circle.width, 10, accuracy: 0.01)
        XCTAssertEqual(circle.height, 10, accuracy: 0.01)
        // The large arc of a quarter's chord goes the long way round;
        // the small one bulges the other way or stays inside.
        let large = SVGPath.path("M5 0a5 5 0 1 0 5 5").boundingRect
        XCTAssertEqual(large.width, 10, accuracy: 0.01)
        XCTAssertEqual(large.height, 10, accuracy: 0.01)
        let small = SVGPath.path("M5 0a5 5 0 0 1 5 5").boundingRect
        XCTAssertEqual(small, CGRect(x: 5, y: 0, width: 5, height: 5))
        // Radii too small to reach are grown.
        XCTAssertEqual(SVGPath.path("M0 0A1 1 0 0 1 10 0").boundingRect.height, 5, accuracy: 0.01)
    }
    #endif

    // MARK: - Helpers

    private enum Answer {
        case ok
        case terms
        case refused(Int, String)
    }

    private nonisolated static func back(_ provider: SignInProvider) -> String {
        "divelab://sign-in?gk_ticket=t&gk_provider=\(provider.rawValue)"
    }

    // serve answers as auth does. session, code: what the sign-in with
    // a ticket and with an emailed code answer, in turn; ok after that.
    private func serve(
        options: String = "[]", start: (Int, String)? = nil, session: [Answer] = [], code: [Answer] = [],
        link: [Answer] = [], onRedeem: @escaping @Sendable () -> Void = {}
    ) {
        let sessions = CallCounter(), codes = CallCounter(), links = CallCounter()
        let ok = Data(
            #"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)"}"#.utf8)
        @Sendable func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
            .init(statusCode: status, data: problemJSON(code: code),
                  headers: ["Content-Type": "application/problem+json"])
        }
        @Sendable func reply(_ answer: Answer) -> URLProtocolStub.StubbedResponse {
            switch answer {
            case .ok: return .init(statusCode: 200, data: ok)
            case .refused(let status, let code): return problem(status, code)
            case .terms:
                return .init(statusCode: 401, data: Data("""
                    {"code":"E_AUTH_TERMS_REQUIRED","title":"t","detail":"d",
                     "data":{"terms_ticket":"terms-1","terms_version":"v1","terms_url":"https://example.com/terms",
                             "new_account":true,"expires_in":900}}
                    """.utf8), headers: ["Content-Type": "application/problem+json"])
            }
        }
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/sign_in_options":
                return .init(statusCode: 200, data: Data(#"{"methods":\#(options),"google_client_ids":[]}"#.utf8))
            case "/v1/sessions/provider":
                onRedeem()
                let n = sessions.next()
                return reply(n <= session.count ? session[n - 1] : .ok)
            case "/v1/sessions/email_code":
                let n = codes.next()
                return reply(n <= code.count ? code[n - 1] : .ok)
            case "/v1/sessions/magic_link/redeem":
                let n = links.next()
                return reply(n <= link.count ? link[n - 1] : .ok)
            case "/v1/sessions/magic_link/request":
                return .init(statusCode: 202, data: Data())
            case "/v1/sessions/terms":
                return .init(statusCode: 200, data: ok)
            case "/v1/factors":
                return .init(statusCode: 200, data: Data(#"{"methods":[]}"#.utf8))
            case "/v1/agent/device/request":
                return .init(statusCode: 200, data: Data("""
                    {"name":"Helper","agent_id":"helper","agent_version":"1",
                     "tools":[{"pattern":"gkit.dives.read"}],
                     "requested_at":"2026-12-23T10:00:00Z","requested_ip":"203.0.113.9","expires_in":472}
                    """.utf8))
            default:
                guard path.hasSuffix("/start") else { return .init(statusCode: 500, data: Data()) }
                if let start { return problem(start.0, start.1) }
                return .init(statusCode: 200, data: Data(
                    #"{"authorize_url":"https://provider.test/\#(path.split(separator: "/")[2])","expires_in":600}"#.utf8))
            }
        }
    }

    private func makeViewModel(
        web: FakeWebDriver? = nil,
        returnURL: String? = "divelab://sign-in",
        mode: AuthScreenMode = .signIn,
        onComplete: @escaping (Session) -> Void = { _ in },
        onCancel: (() -> Void)? = nil
    ) -> AuthScreenViewModel {
        // By default the page comes back with a ticket for the provider
        // it was opened for.
        let web = web ?? FakeWebDriver { url in
            URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=" + url.lastPathComponent)!
        }
        let config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!, keychainService: keychainService,
            signInReturnURL: returnURL.flatMap { URL(string: $0) })
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            webDriver: web, keychain: KeychainStorage(service: keychainService, accessGroup: nil),
            clock: { Date() })
        return AuthScreenViewModel(
            auth: client, mode: mode, methods: nil, google: nil,
            uptime: { Date().timeIntervalSinceReferenceDate }, defaults: defaults,
            onComplete: onComplete, onCancel: onCancel)
    }

    // codeStep is the classic Sign in view after an address was sent.
    private func codeStep() async -> AuthScreenViewModel {
        let vm = makeViewModel()
        vm.setOptionsForTesting(methods: [.magicLink], terms: nil)
        vm.email = "new@example.com"
        await vm.submitEmail()
        guard case .emailCode = vm.state else {
            XCTFail("not on the code step: \(vm.state)")
            return vm
        }
        return vm
    }

    private func request(_ path: String) -> URLRequest? {
        URLProtocolStub.recordedRequests().first { $0.url?.path == path }
    }

    private func bodies(_ path: String) -> [[String: Any]] {
        URLProtocolStub.recordedRequests().filter { $0.url?.path == path }.compactMap {
            $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
    }
}
