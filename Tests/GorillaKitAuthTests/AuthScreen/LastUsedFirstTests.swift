import Foundation
import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

// The way last used on this device stands on top of the simple layout's
// first screen: that it is kept, and what then stands where.
@MainActor
final class LastUsedFirstTests: XCTestCase {
    private var keychainService = ""
    private var defaults = UserDefaults.standard
    private let passkeys = FakePasskeyDriver()
    private var offered = ["apple", "google", "passkey", "magic_link"]

    override func setUp() async throws {
        keychainService = "gkit.lastused." + UUID().uuidString
        defaults = UserDefaults(suiteName: keychainService)!
        serve()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        defaults.removePersistentDomain(forName: keychainService)
    }

    // serve: `refusal` answers the passkey's first request for a session.
    private func serve(refusal: String? = nil) {
        let id = UUID().uuidString, offered = self.offered
        let session = Data(
            #"{"kind":"signin","access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(id)","factor_id":"\#(id)"}"#.utf8)
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if path == "/v1/sign_in_options" {
                return .init(statusCode: 200, data: try! JSONSerialization.data(
                    withJSONObject: ["methods": offered, "google_client_ids": [String]()]))
            }
            if path.hasSuffix("/begin") {
                return .init(statusCode: 200, data: Data(
                    #"{"options":{"publicKey":{"challenge":"Y2g","user":{"id":"dQ","name":"p","displayName":"p"}}}}"#.utf8))
            }
            if path == "/v1/sessions/magic_link/request" { return .init(statusCode: 202, data: Data()) }
            if path == "/v1/sessions/webauthn", let refusal, sent?["mfa_code"] == nil {
                return .init(
                    statusCode: 401, data: Data(refusal.utf8), headers: ["Content-Type": "application/problem+json"])
            }
            return .init(statusCode: 200, data: session)
        }
    }

    private func makeClient() -> AuthClient {
        AuthClient(
            config: AuthConfig(
                baseURL: URL(string: "https://auth.example.com")!, webAuthnRPID: "example.com",
                keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(), passkeyDriver: passkeys,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
    }

    // open is the window as an app opens it: it asks auth for the ways.
    private func open(
        _ client: AuthClient, mode: AuthScreenMode = .signIn, google: Bool = true
    ) async -> AuthScreenViewModel {
        let vm = AuthScreenViewModel(
            auth: client, mode: mode, methods: nil,
            google: google ? { _ in GoogleCredential(idToken: "g") } : nil,
            uptime: { Date().timeIntervalSinceReferenceDate }, defaults: defaults,
            onComplete: { _ in }, onCancel: {})
        vm.mergesSignUp = mode == .signIn
        vm.windowShown()
        await vm.loadOptions()
        return vm
    }

    private func assertSignedIn(_ vm: AuthScreenViewModel, line: UInt = #line) {
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)", line: line) }
    }

    private func signOut(_ client: AuthClient) async throws {
        try await client.signOut()
        XCTAssertNil(client.session)
    }

    // MARK: - It is kept

    // The first report of 0.11.0: a passkey, signed out, opened again.
    func testAPasskeyUsedBehindOtherWaysStandsOnTopAfterSigningOut() async throws {
        let client = makeClient()
        let first = await open(client)
        XCTAssertNil(first.wayOnTop, "a new device")
        first.showOtherWays()
        XCTAssertEqual(first.otherWays, [.google, .passkey])
        await first.signInWithPasskey()
        assertSignedIn(first)
        try await signOut(client)

        // The app still running, and started again.
        for client in [client, makeClient()] {
            let again = await open(client)
            XCTAssertEqual(again.stepID, "entry")
            XCTAssertEqual(again.wayOnTop, .passkey)
            XCTAssertEqual(again.otherWays, [.google], "it stands in one place")
            XCTAssertTrue(again.appleStandsFirst)
            XCTAssertEqual(again.email, "")
            await again.signInWithPasskey()
            assertSignedIn(again)
            try await signOut(client)
        }
    }

    func testAPasskeyIsKeptWhateverTheSignInAskedForOnTheWay() async throws {
        let terms = #"{"code":"E_AUTH_TERMS_REQUIRED","data":{"terms_ticket":"tk","terms_version":"v1","new_account":true,"expires_in":900}}"#
        for refusal in [#"{"code":"E_AUTH_MFA_REQUIRED"}"#, terms] {
            defaults.removePersistentDomain(forName: keychainService)
            serve(refusal: refusal)
            let client = makeClient()
            let vm = await open(client)
            await vm.signInWithPasskey()
            if case .mfaPrompt = vm.state {
                await vm.submitMFA(code: "123456")
            } else {
                XCTAssertEqual(vm.stepID, "terms")
                vm.setTermsTicked(true)
                await vm.agreeToTerms()
            }
            assertSignedIn(vm)
            try await signOut(client)
            let again = await open(client)
            XCTAssertEqual(again.wayOnTop, .passkey, refusal)
        }
    }

    func testANewAccountMadeWithAPasskeyIsKept() async throws {
        let client = makeClient()
        let vm = await open(client, mode: .signUp)
        await vm.signInWithPasskey()
        assertSignedIn(vm)
        XCTAssertEqual(passkeys.registerCalls, 1)
        try await signOut(client)
        let again = await open(client)
        XCTAssertEqual(again.wayOnTop, .passkey)
    }

    // A passkey added on the account page signed nobody in: "Last used"
    // would not be true of it.
    func testAPasskeyAddedToTheAccountIsNotLastUsed() async throws {
        let client = makeClient()
        let vm = await open(client)
        await vm.signInWithApple()
        assertSignedIn(vm)
        try await client.enrollPasskey(displayName: "pat")
        XCTAssertEqual(passkeys.registerCalls, 1)
        try await signOut(client)
        let again = await open(client)
        XCTAssertEqual(again.wayOnTop, .apple)
    }

    // A phone that scanned the QR code holds the passkey, not this device:
    // what was last used here before stays.
    func testAnotherDevicesPasskeyIsNotLastUsedHere() async throws {
        for refusal in [nil, #"{"code":"E_AUTH_MFA_REQUIRED"}"#] {
            for before in [nil, AuthScreenMethod.apple] {
                defaults.removePersistentDomain(forName: keychainService)
                serve(refusal: refusal)
                let client = makeClient()
                if before == .apple {
                    let vm = await open(client)
                    await vm.signInWithApple()
                    assertSignedIn(vm)
                    try await signOut(client)
                }
                passkeys.assertResult = Self.assertion(fromAnotherDevice: true)
                let vm = await open(client)
                await vm.signInWithPasskey(fromAnotherDevice: true)
                if case .mfaPrompt = vm.state { await vm.submitMFA(code: "123456") }
                assertSignedIn(vm)
                try await signOut(client)
                let again = await open(client)
                XCTAssertEqual(again.wayOnTop, before)
                XCTAssertEqual(again.lastUsed, before)

                // Its own passkey afterwards is.
                passkeys.assertResult = Self.assertion(fromAnotherDevice: false)
                await again.signInWithPasskey()
                if case .mfaPrompt = again.state { await again.submitMFA(code: "123456") }
                XCTAssertEqual(again.lastUsed, .passkey)
                try await signOut(client)
            }
        }
    }

    private static func assertion(fromAnotherDevice: Bool) -> PasskeyAssertionResult {
        PasskeyAssertionResult(
            credentialID: "c", authenticatorData: "a", clientDataJSON: "j", signature: "s", userHandle: nil,
            rawJSON: Data(#"{"id":"c"}"#.utf8), fromAnotherDevice: fromAnotherDevice)
    }

    // MARK: - What stands where

    // "Switch account" comes back to the first screen in the same window,
    // after a sign-in that changed what was last used. One mark, not two
    // (a way on top and the email's) and not none.
    func testSwitchAccountShowsTheWayUsedSince() async throws {
        for (before, now) in [(AuthScreenMethod.passkey, AuthScreenMethod.magicLink), (.magicLink, .passkey)] {
            let client = makeClient()
            let vm = await open(client)
            vm.setLastUsedForTesting(before)
            if now == .passkey {
                await vm.signInWithPasskey()
            } else {
                vm.email = "pat@example.com"
                await vm.submitEmail()
                await vm.submitCode("123456")
            }
            assertSignedIn(vm)
            XCTAssertEqual(vm.lastUsed, now)
            vm.setStateForTesting(.agentApproval(AgentApproval(
                name: "Claude", agentID: "a", agentVersion: "1", tools: [], requestedAt: Date())))
            vm.askSwitchAccount()
            await vm.switchAccountForAgent()
            XCTAssertEqual(vm.state, .entry)
            XCTAssertEqual(vm.wayOnTop, now == .passkey ? .passkey : nil)
            XCTAssertEqual(vm.emailWasLast, now == .magicLink)
        }
    }

    func testThePasskeyNoteIsSaidInOnePlace() async {
        let vm = await open(makeClient())
        for way in [nil, AuthScreenMethod.apple, .passkey] {
            vm.setLastUsedForTesting(way)
            XCTAssertNil(vm.passkeyNotePlace)
        }
        vm.setNoPasskeyHereForTesting()
        XCTAssertEqual(vm.passkeyNotePlace, .onTop)
        vm.setLastUsedForTesting(.apple)
        XCTAssertEqual(vm.passkeyNotePlace, .underEmail)
        vm.setLastUsedForTesting(nil)
        XCTAssertEqual(vm.passkeyNotePlace, .underEmail)
    }

    func testAppleOnTopIsNotUnderTheFieldToo() async {
        let vm = await open(makeClient())
        vm.setLastUsedForTesting(.apple)
        XCTAssertEqual(vm.wayOnTop, .apple)
        XCTAssertFalse(vm.appleStandsFirst)
        XCTAssertEqual(vm.otherWays, [.google, .passkey])
    }

    func testOtherWaysGoesWhenNothingIsLeftBehindIt() async {
        offered = ["apple", "passkey", "magic_link"]
        serve()
        let vm = await open(makeClient())
        XCTAssertEqual(vm.otherWays, [.passkey])
        vm.setLastUsedForTesting(.passkey)
        XCTAssertEqual(vm.otherWays, [])
        vm.showOtherWays()
        XCTAssertEqual(vm.stepID, "entry")
    }

    func testTheEmailAndTheAgentAreNeverOnTop() async {
        offered.append("agent")
        serve()
        let vm = await open(makeClient())
        for way in [AuthScreenMethod.magicLink, .password, .agent] {
            vm.setLastUsedForTesting(way)
            XCTAssertNil(vm.wayOnTop)
        }
        XCTAssertEqual(vm.email, "")
        XCTAssertEqual(vm.otherWays, [.google, .passkey, .agent])
    }

    // Only what the project offers and the app can do.
    func testAWayNoLongerOfferedDoesNotStandOnTop() async {
        let client = makeClient()
        let without = await open(client, google: false)
        without.setLastUsedForTesting(.google)
        XCTAssertNil(without.wayOnTop, "the app has no Google")
        without.setLastUsedForTesting(.github)
        XCTAssertNil(without.wayOnTop, "the project has no GitHub")

        offered = ["apple", "google", "magic_link"]
        serve()
        let vm = await open(client)
        vm.setLastUsedForTesting(.passkey)
        XCTAssertNil(vm.wayOnTop)
        XCTAssertTrue(vm.appleStandsFirst)
    }

    func testWithoutEmailItLeadsTheList() async {
        offered = ["apple", "google", "passkey"]
        serve()
        let vm = await open(makeClient())
        XCTAssertEqual(vm.waysOnCard, [.apple, .google, .passkey])
        vm.setLastUsedForTesting(.passkey)
        XCTAssertEqual(vm.wayOnTop, .passkey)
        XCTAssertEqual(vm.waysOnCard, [.apple, .google])
    }

    // A sign-in records its way before the window closes: nothing moves
    // under the person meanwhile. The next opening shows it.
    func testNothingMovesUntilTheWindowOpensAgain() async {
        let vm = await open(makeClient())
        await vm.signInWithPasskey()
        XCTAssertEqual(vm.lastUsed, .passkey)
        XCTAssertNil(vm.wayOnTop)
        XCTAssertEqual(vm.otherWays, [.google, .passkey])
        vm.setStateForTesting(.entry)
        vm.windowShown()
        XCTAssertEqual(vm.wayOnTop, .passkey)
    }

    #if canImport(SwiftUI)
    // A quiet "Continue" is still what Return presses.
    func testAnOutlinedButtonTakesReturn() {
        XCTAssertTrue(MainButton(title: "Continue", outlined: true, identifier: "x") {}.pressesOnReturn)
    }
    #if os(macOS)
    // "Continue" has the app's accent when it leads, and none of it under a
    // way on top, on the card and on the glass. Google's own button there
    // has no accent, so every red point is Continue's.
    func testContinueIsQuietOnlyUnderAWayOnTop() async throws {
        for glass in [false, true] {
            for way in [nil, AuthScreenMethod.google] {
                let vm = await open(makeClient())
                vm.setLastUsedForTesting(way)
                vm.email = "pat@example.com"
                var theme = AuthScreenTheme(accent: Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 1))
                theme.layout = .simple
                let host = NSHostingView(rootView: SimpleFirstView(viewModel: vm)
                    .environment(\.authScreenTheme, theme)
                    .environment(\.authScreenOnGlass, glass)
                    .environment(\.colorScheme, .light)
                    .frame(width: 400, height: 600))
                host.frame = NSRect(x: 0, y: 0, width: 400, height: 600)
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                var red = 0
                for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                    for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if c.alphaComponent > 0.9, c.redComponent > 0.8, c.greenComponent < 0.25, c.blueComponent < 0.25 { red += 1 }
                    }
                }
                if way == nil {
                    XCTAssertGreaterThan(red, 500, "glass \(glass)")
                } else {
                    XCTAssertLessThan(red, 50, "glass \(glass)")
                }
            }
        }
    }
    #endif
    #endif
}
