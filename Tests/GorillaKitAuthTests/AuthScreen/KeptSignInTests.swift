import XCTest
@testable import GorillaKitAuth
#if os(macOS) && canImport(SwiftUI)
import SwiftUI

// A menu bar app's window closes as the browser comes forward with a
// provider's page. What the sign-in then needs from the person waits
// for the next opening. The windows here are borderless, as such a
// window is, and close by themselves; the page is a stand-in.
@MainActor
final class KeptSignInTests: XCTestCase {
    private var service: String!
    private let principal = UUID()
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        service = uniqueKeychainService()
        GatedServer.reset()
        GatedServer.answer("/v1/sign_in_options", 200, ["methods": ["github", "x"], "google_client_ids": [String]()])
        for provider in ["github", "x"] {
            GatedServer.answer(
                "/v1/sign_in_providers/\(provider)/start", 200, ["authorize_url": "https://p.test/", "expires_in": 600])
        }
        GatedServer.answer("/v1/sessions/terms", 200, session)
        GatedServer.answer("/v1/sessions/password", 200, session)
        GatedServer.answer("/v1/sessions/revoke", 200, ["revoked_count": 1])
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        try? KeychainStorage(service: service, accessGroup: nil).deleteAll()
        GatedServer.reset()
    }

    // MARK: - The next opening

    func testReopeningShowsTheTermsStep() async throws {
        let page = Gate(), client = makeClient(page), first = Heard(), second = Heard()
        let vm = try await openAndLeave(client, page, first, answer: terms)
        XCTAssertTrue(client.keptWindow === vm)
        guard case .terms = vm.state else { return XCTFail("state is \(vm.state)") }

        // Reading the terms in the browser closes the window once more.
        let again = await open(client, second)
        XCTAssertNil(client.keptWindow, "it is on screen")
        XCTAssertFalse(vm.nobodyWatches)
        again.close()
        XCTAssertTrue(client.keptWindow === vm)
        XCTAssertFalse(second.presented)

        let third = Heard()
        _ = await open(client, third)
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        XCTAssertEqual(third.completed, [principal])
        XCTAssertFalse(third.presented)
        XCTAssertEqual(first.completed, [], "the window that is gone hears nothing")
        XCTAssertNil(client.keptWindow)
    }

    func testReopeningSaysWhatWentWrong() async throws {
        let page = Gate(), client = makeClient(page)
        let vm = try await openAndLeave(
            client, page, Heard(), answer: (401, ["code": "E_AUTH_PROVIDER_TICKET_INVALID"]))
        XCTAssertTrue(client.keptWindow === vm)
        _ = await open(client, Heard())
        XCTAssertNil(client.keptWindow)
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.error?.errorDescription, "Couldn\u{2019}t sign in with X. Try again.")
    }

    // The page is still up: the window shows the sign-in it belongs to,
    // and its X ends it.
    func testReopeningWhileThePageIsUp() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        let window = await open(client, Heard())
        let vm = try XCTUnwrap(WindowProbe.last)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.close()
        XCTAssertEqual(vm.activity, .provider(.x))
        _ = await open(client, heard)
        XCTAssertTrue(WindowProbe.last === vm)
        vm.cancel()
        page.open()
        await signingIn.value
        XCTAssertFalse(heard.presented)
        XCTAssertEqual(GatedServer.sent("/v1/sessions/provider"), [])
        XCTAssertNil(client.keptWindow)
    }

    func testTheOtherStepsWaitToo() async throws {
        for (answer, step) in [
            ((401, ["code": "E_AUTH_MFA_REQUIRED"]), "mfa"),
            ((403, ["code": "E_AUTH_PRINCIPAL_DELETION_PENDING"]), "restore"),
        ] as [((Int, [String: Any]), String)] {
            let page = Gate(), client = makeClient(page)
            let vm = try await openAndLeave(client, page, Heard(), answer: answer)
            XCTAssertEqual(vm.stepID, step)
            XCTAssertTrue(client.keptWindow === vm)
        }
    }

    // Signed in on the way to an agent's approval: the approval waits,
    // and when nobody comes the app is told of the session.
    func testAnAgentsApprovalWaits() async throws {
        serveAgent()
        let page = Gate(), client = makeClient(page), heard = Heard()
        let vm = try await openAndLeave(client, page, heard, answer: (200, session)) {
            $0.setAgentForTesting(offered: true, docURL: nil, code: "BCDFGHJK", signingIn: true)
        }
        XCTAssertEqual(vm.stepID, "agentApproval")
        XCTAssertTrue(client.keptWindow === vm)
        XCTAssertEqual(heard.completed, [])
        client.dropKept()
        XCTAssertEqual(heard.completed, [principal])
    }

    // MARK: - What lets it go

    func testNothingIsKeptOfASignInThatEnded() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        _ = try await openAndLeave(client, page, heard, answer: (200, session))
        XCTAssertEqual(heard.completed, [principal])
        XCTAssertNil(client.keptWindow)
    }

    func testWhatLetsItGo() async throws {
        let ways: [(String, (AuthClient) async throws -> Void)] = [
            ("a sign-out", { try await $0.signOut() }),
            ("another sign-in", { try await $0.signInWithPassword(email: "a@b.co", password: "p") }),
            ("its time", { _ in await self.until { false } }),
        ]
        for (name, way) in ways {
            let page = Gate(), client = makeClient(page)
            if name == "its time" { client.keptLifetime = .milliseconds(200) }
            let vm = try await openAndLeave(client, page, Heard(), answer: terms)
            try await way(client)
            XCTAssertNil(client.keptWindow, name)
            _ = await open(client, Heard())
            XCTAssertFalse(WindowProbe.last === vm, name)
            XCTAssertEqual(WindowProbe.last?.state, .entry, name)
            try await client.signOut()
        }
    }

    // The app closing the window, or the person, is no closing by itself.
    func testACancelledStepIsNotKept() async throws {
        for byApp in [true, false] {
            let page = Gate(), client = makeClient(page), heard = Heard()
            page.open()
            GatedServer.answer("/v1/sessions/provider", terms.0, terms.1)
            _ = await open(client, heard)
            let vm = try XCTUnwrap(WindowProbe.last)
            await vm.signInWithProvider(.x)
            XCTAssertEqual(vm.stepID, "terms")
            if byApp { heard.presented = false } else { vm.cancel() }
            await pause(0.4)
            XCTAssertFalse(heard.presented)
            XCTAssertNil(client.keptWindow)
        }
    }

    func testAnotherKindOfWindowDoesNotTakeIt() async throws {
        let page = Gate(), client = makeClient(page)
        let vm = try await openAndLeave(client, page, Heard(), answer: terms)
        func opened(_ mode: AuthScreenMode, _ code: String? = nil) -> AuthScreenViewModel {
            .forWindow(
                auth: client, mode: mode, methods: nil, methodOrder: nil, google: nil, agentCode: code,
                onAgentOutcome: nil, onComplete: { _ in }, onCancel: nil)
        }
        XCTAssertFalse(opened(.connectAgent) === vm)
        XCTAssertFalse(opened(.signIn, "BCDFGHJK") === vm)
        XCTAssertTrue(opened(.signUp) === vm)
    }

    // MARK: - Let go with its request still on its way

    // Whoever opens the window next must not meet the step of the person
    // before, nor be signed in as them. `then` happens while auth has the
    // ticket and has not answered.
    private func assertFinal(
        _ name: String, answer: (Int, [String: Any]), signedIn: UUID?, line: UInt = #line,
        then: (AuthClient) async throws -> Void
    ) async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        let ticket = GatedServer.hold("/v1/sessions/provider", answer.0, answer.1)
        let window = await open(client, heard)
        let vm = try XCTUnwrap(WindowProbe.last)
        vm.email = "first@example.com"
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.close()
        page.open()
        await ticket.asked()
        try await then(client)
        XCTAssertNil(client.keptWindow, name, line: line)
        XCTAssertNil(vm.activity, name, line: line)
        ticket.open()
        await signingIn.value
        assertFresh(vm, client, name, line: line)
        XCTAssertEqual(heard.completed, [], name, line: line)
        let session = await stored()
        XCTAssertEqual(client.session?.principalID, signedIn, name, line: line)
        XCTAssertEqual(session, signedIn, name, line: line)
    }

    private func assertFresh(_ vm: AuthScreenViewModel, _ client: AuthClient, _ name: String, line: UInt = #line) {
        XCTAssertNil(client.keptWindow, "\(name): kept again", line: line)
        XCTAssertEqual(vm.state, .entry, name, line: line)
        XCTAssertNil(vm.error, name, line: line)
        XCTAssertEqual(vm.email, "", name, line: line)
        XCTAssertFalse(vm.nobodyWatches, name, line: line)
        XCTAssertFalse(vm.stayForNextOpening(), name, line: line)
    }

    func testASignOutWithTheTicketUnderWayIsFinal() async throws {
        for answer in [terms, (200, session)] {
            try await assertFinal("sign-out", answer: answer, signedIn: nil) { try await $0.signOut() }
        }
    }

    func testAnotherSignInWithTheTicketUnderWayIsFinal() async throws {
        let other = UUID()
        GatedServer.answer("/v1/sessions/password", 200, session(of: other))
        for answer in [terms, (200, session)] {
            try await assertFinal("another sign-in", answer: answer, signedIn: other) {
                try await $0.signInWithPassword(email: "b@b.co", password: "p")
            }
        }
    }

    func testAnotherWindowsSignInWithTheTicketUnderWayIsFinal() async throws {
        let other = UUID()
        GatedServer.answer("/v1/sessions/password", 200, session(of: other))
        for answer in [terms, (200, session)] {
            try await assertFinal("another window", answer: answer, signedIn: other) { client in
                var completed: [UUID] = []
                let second = AuthScreenViewModel(auth: client, onComplete: { completed.append($0.principalID) })
                second.windowShown()
                second.email = "b@b.co"
                await second.submitPassword("p")
                XCTAssertEqual(completed, [other])
            }
        }
    }

    func testASignOutWhileAgreeIsSentIsFinal() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        let vm = try await openAndLeave(client, page, Heard(), answer: terms)
        let window = await open(client, heard)
        let agree = GatedServer.hold("/v1/sessions/terms", 200, session)
        vm.setTermsTicked(true)
        let agreeing = Task { await vm.agreeToTerms() }
        await agree.asked()
        window.close()
        XCTAssertTrue(client.keptWindow === vm)
        try await client.signOut()
        agree.open()
        await agreeing.value
        assertFresh(vm, client, "agreeing")
        XCTAssertNil(client.session)
        XCTAssertEqual(heard.completed, [])
        let left = await stored()
        XCTAssertNil(left)
    }

    // Its own session is no one else's: it is told, once.
    func testItsOwnSessionIsToldOnce() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        let vm = try await openAndLeave(client, page, heard, answer: (200, session))
        client.dropKept()
        XCTAssertEqual(vm.stepID, "done")
        XCTAssertEqual(heard.completed, [principal])
        XCTAssertEqual(client.session?.principalID, principal)
    }

    // B signed in while A's window waited at an agent's approval: the
    // app is not told that A's sign-in opened B's session.
    func testAnApprovalNeverReportsSomeoneElse() async throws {
        serveAgent()
        let page = Gate(), client = makeClient(page), heard = Heard()
        let vm = try await openAndLeave(client, page, heard, answer: (200, session)) {
            $0.setAgentForTesting(offered: true, docURL: nil, code: "BCDFGHJK", signingIn: true)
        }
        XCTAssertEqual(vm.stepID, "agentApproval")
        GatedServer.answer("/v1/sessions/password", 200, session(of: UUID()))
        try await client.signInWithPassword(email: "b@b.co", password: "p")
        XCTAssertNil(client.keptWindow)
        XCTAssertEqual(heard.completed, [])
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.agentCode.letters, "")
    }

    // A page nobody ever answers is taken away when the time is up.
    func testAPageThatNeverAnswersIsNotHeldForEver() async throws {
        let page = Gate(), client = makeClient(page)
        client.keptLifetime = .milliseconds(200)
        let window = await open(client, Heard())
        let vm = try XCTUnwrap(WindowProbe.last)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.close()
        await until { client.keptWindow == nil }
        XCTAssertNil(client.keptWindow)
        XCTAssertFalse(vm.waitsForProvider)
        page.open()
        await signingIn.value
        assertFresh(vm, client, "its time")
    }

    // MARK: - A window only put out of sight

    // Nothing says a menu bar window that is only ordered out has
    // closed. The card is still there when it comes back.
    func testAWindowPutOutOfSightKeepsItsCard() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        GatedServer.answer("/v1/sessions/provider", terms.0, terms.1)
        let window = await open(client, heard)
        let vm = try XCTUnwrap(WindowProbe.last)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.orderOut(nil)
        page.open()
        await signingIn.value
        XCTAssertEqual(vm.stepID, "terms")
        window.orderFront(nil)
        await pause(0.2)
        XCTAssertTrue(heard.presented)
        XCTAssertEqual(window.childWindows?.first?.isVisible, true)
    }

    // The app drops the view of a window it has put out of sight.
    func testAViewDroppedWithItsHiddenWindowKeepsTheSignIn() async throws {
        let page = Gate(), client = makeClient(page), heard = Heard()
        GatedServer.answer("/v1/sessions/provider", terms.0, terms.1)
        let window = await open(client, heard)
        let vm = try XCTUnwrap(WindowProbe.last)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.orderOut(nil)
        heard.there = false
        await pause(0.3)
        page.open()
        await signingIn.value
        XCTAssertTrue(client.keptWindow === vm)
    }

    // MARK: - AuthScreen in the app's own view

    private struct InPlace: View {
        @ObservedObject var heard: Heard
        let client: AuthClient

        var body: some View {
            NavigationStack(path: $heard.path) {
                Group {
                    if heard.there {
                        AuthScreen(auth: client, onComplete: { heard.completed.append($0.principalID) })
                    } else {
                        Text(verbatim: "gone")
                    }
                }
                .navigationDestination(for: Int.self) { _ in Text(verbatim: "over it") }
            }
        }
    }

    // Taken out of its window by the app, the page goes with it, whatever
    // the window; covered by another screen, it does not.
    func testAScreenTheAppRemovesEndsThePage() async throws {
        for style in [NSWindow.StyleMask([.titled, .closable]), [.borderless]] {
            let page = Gate(), client = makeClient(page), heard = Heard()
            _ = window(InPlace(heard: heard, client: client), style)
            await pause(0.4)
            let vm = try XCTUnwrap(WindowProbe.last)
            var ended = false
            let signingIn = Task {
                await vm.signInWithProvider(.x)
                ended = true
            }
            await page.asked()
            heard.path = [1]
            await pause(1.6)
            XCTAssertFalse(ended, "only covered")
            heard.path = []
            await pause(0.3)
            heard.there = false
            await until { ended }
            XCTAssertTrue(ended, "\(style)")
            await signingIn.value
            page.open()
            XCTAssertNil(vm.activity)
            XCTAssertNil(client.keptWindow)
            XCTAssertEqual(GatedServer.sent("/v1/sessions/provider"), [])
        }
    }

    // The popover it stands in closes by itself and the app lets go of
    // it: the next one shows the step.
    func testAScreenInAPopoverThatClosesKeepsItsStep() async throws {
        GatedServer.answer("/v1/sessions/provider", terms.0, terms.1)
        let page = Gate(), client = makeClient(page), heard = Heard()
        var popover: NSWindow? = window(InPlace(heard: heard, client: client), [.borderless])
        await pause(0.4)
        let vm = try XCTUnwrap(WindowProbe.last)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        popover?.orderOut(nil)
        heard.there = false
        await pause(1.4)
        popover = nil
        page.open()
        await signingIn.value
        XCTAssertTrue(client.keptWindow === vm)
        let next = Heard()
        _ = window(InPlace(heard: next, client: client), [.borderless])
        await until { client.keptWindow == nil }
        XCTAssertTrue(WindowProbe.last === vm)
        vm.setTermsTicked(true)
        await vm.agreeToTerms()
        XCTAssertEqual(next.completed, [principal])
        XCTAssertEqual(heard.completed, [])
    }

    private struct WithPopover: View {
        @ObservedObject var heard: Heard
        let client: AuthClient

        var body: some View {
            Color.clear.popover(isPresented: $heard.presented) {
                AuthScreen(auth: client, onComplete: { heard.completed.append($0.principalID) })
                    .frame(width: 600, height: 480)
            }
        }
    }

    // SwiftUI's own popover, which may keep its views once closed: at the
    // terms step, and with the page still up.
    func testARealPopoverThatClosesKeepsItsStep() async throws {
        GatedServer.answer("/v1/sessions/provider", terms.0, terms.1)
        for atTerms in [true, false] {
            let page = Gate(), client = makeClient(page), heard = Heard()
            heard.presented = false
            let before = WindowProbe.last
            _ = window(WithPopover(heard: heard, client: client), [.titled])
            await pause(0.2)
            heard.presented = true
            await until { WindowProbe.last !== before && WindowProbe.last?.place.window != nil }
            let vm = try XCTUnwrap(WindowProbe.last)
            XCTAssertFalse(vm === before)
            XCTAssertEqual(vm.place.window.map(WindowPlace.closingCounts), false)
            await pause(0.3)
            let signingIn = Task { await vm.signInWithProvider(.x) }
            await page.asked()
            if atTerms {
                page.open()
                await signingIn.value
            }
            heard.presented = false
            await until { client.keptWindow != nil }
            XCTAssertTrue(client.keptWindow === vm)
            // Longer than it takes to find out that a screen was removed.
            await pause(1.3)
            page.open()
            await signingIn.value
            XCTAssertTrue(client.keptWindow === vm)
            heard.presented = true
            await until { client.keptWindow == nil }
            XCTAssertNil(client.keptWindow)
            XCTAssertTrue(WindowProbe.last === vm)
            await pause(1.3)
            XCTAssertFalse(vm.nobodyWatches, "it is on screen")
            vm.setTermsTicked(true)
            await vm.agreeToTerms()
            XCTAssertEqual(heard.completed, [principal])
            heard.presented = false
            await pause(0.4)
            XCTAssertNil(client.keptWindow)
        }
    }

    // MARK: - Google's sheet

    func testASignOutDuringGooglesSheetStopsTheSignIn() async {
        let sheet = Gate(), client = makeClient(Gate())
        let vm = AuthScreenViewModel(auth: client, google: { _ in
            await sheet.pass()
            return GoogleCredential(idToken: "t")
        }, onComplete: { _ in XCTFail("signed in") })
        let signingIn = Task { await vm.signInWithGoogle() }
        await sheet.asked()
        try? await client.signOut()
        sheet.open()
        await signingIn.value
        XCTAssertNil(vm.error)
        XCTAssertNil(vm.activity)
        XCTAssertEqual(GatedServer.sent("/v1/sessions/google"), [])
    }

    // MARK: - Helpers

    private final class Heard: ObservableObject {
        @Published var presented = true
        @Published var there = true
        @Published var path: [Int] = []
        var completed: [UUID] = []
    }

    private struct App: View {
        @ObservedObject var heard: Heard
        let client: AuthClient

        var body: some View {
            if heard.there {
                Color.clear.gkSignIn(isPresented: $heard.presented, auth: client) {
                    heard.completed.append($0.principalID)
                }
            }
        }
    }

    private struct Web: WebSignInDriver {
        let gate: Gate

        func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
            let waiting = Task { await gate.pass() }
            await withTaskCancellationHandler { await waiting.value } onCancel: { gate.open() }
            try Task.checkCancellation()
            return URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=x")!
        }
    }

    private var session: [String: Any] { session(of: principal) }

    private func session(of who: UUID) -> [String: Any] {
        ["access_token": "a-\(who)", "refresh_token": "r-\(who)", "expires_in": 900, "principal_id": who.uuidString,
         "factor_id": who.uuidString]
    }

    private func stored() async -> UUID? {
        await TokenStore(keychain: KeychainStorage(service: service, accessGroup: nil)).load()?.principalID
    }

    private func serveAgent() {
        GatedServer.answer("/v1/agent/device/request", 200, [
            "name": "Helper", "agent_id": "helper", "agent_version": "1", "tools": [["pattern": "gkit.dives.read"]],
            "requested_at": "2026-12-23T10:00:00Z", "requested_ip": "203.0.113.9", "expires_in": 472,
        ])
        GatedServer.answer("/v1/factors", 200, ["methods": [Any]()])
    }

    private var terms: (Int, [String: Any]) {
        (401, ["code": "E_AUTH_TERMS_REQUIRED", "data": [
            "terms_ticket": "tt", "terms_version": "v1", "terms_url": "https://example.com/terms", "new_account": true,
            "expires_in": 900,
        ] as [String: Any]])
    }

    private func makeClient(_ page: Gate) -> AuthClient {
        let config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!, keychainService: service,
            signInReturnURL: URL(string: "divelab://sign-in"))
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [GatedServer.self]
        return AuthClient(
            config: config, urlSession: URLSession(configuration: session), appleDriver: FakeAppleDriver(),
            webDriver: Web(gate: page), keychain: KeychainStorage(service: service, accessGroup: nil),
            clock: { Date() })
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func until(_ holds: () -> Bool) async {
        for _ in 0..<60 where !holds() { await pause(0.05) }
    }

    private func window(_ view: some View, _ style: NSWindow.StyleMask) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 560), styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        windows.append(window)
        return window
    }

    // open is the app's window opening with the card up on it.
    private func open(_ client: AuthClient, _ heard: Heard) async -> NSWindow {
        let window = window(App(heard: heard, client: client), [.borderless])
        await until { window.childWindows?.isEmpty == false }
        await pause(0.3)
        XCTAssertTrue(window.childWindows?.first is CardPanel, "the card did not come up")
        return window
    }

    // openAndLeave signs in with X; the window closes by itself while
    // the page is up, and auth then gives `answer` for the ticket.
    private func openAndLeave(
        _ client: AuthClient, _ page: Gate, _ heard: Heard, answer: (Int, [String: Any]),
        before: (AuthScreenViewModel) -> Void = { _ in }
    ) async throws -> AuthScreenViewModel {
        GatedServer.answer("/v1/sessions/provider", answer.0, answer.1)
        let window = await open(client, heard)
        let vm = try XCTUnwrap(WindowProbe.last)
        before(vm)
        let signingIn = Task { await vm.signInWithProvider(.x) }
        await page.asked()
        window.close()
        XCTAssertTrue(client.keptWindow === vm)
        XCTAssertFalse(heard.presented)
        page.open()
        await signingIn.value
        return vm
    }
}

// WindowProbe finds the view model of the sign-in window shown last.
@MainActor
enum WindowProbe {
    static var last: AuthScreenViewModel? { AuthScreenViewModel.lastShownForTesting }
}
#endif
