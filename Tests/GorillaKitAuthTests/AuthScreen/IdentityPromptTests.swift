import Foundation
import XCTest
@testable import GorillaKitAuth

// The step that asks before an account is made for an Apple or Google
// account nobody signed up with, and what follows either answer.
@MainActor
final class IdentityPromptTests: XCTestCase {
    private let baseURL = URL(string: "https://auth.example.com")!
    private let principalID = UUID()
    private var keychainService = ""
    private var client: AuthClient?

    override func setUp() async throws {
        keychainService = "gkit.identity." + UUID().uuidString
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
    }

    // serve: the ways in `unknown` have no account until create_account is
    // true; `link` is the status of POST /v1/factors/*.
    private func serve(unknown: Set<String>, exists: Bool = false, methods: [String] = [], link: Int = 200, create: String? = nil,
        codeUnknown: Bool = false
    ) {
        let session = Data(
            #"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)"}"#.utf8)
        let names = methods.map { "\"\($0)\"" }.joined(separator: ",")
        let asks = Data("""
        {"code":"E_AUTH_NO_ACCOUNT","data":{"email":"pat@example.com","account_exists":\(exists),"methods":[\(names)]}}
        """.utf8)
        let linked = Data(#"{"factor_id":"\#(UUID().uuidString)","kind":"google"}"#.utf8)
        let headers = ["Content-Type": "application/problem+json"]
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if path == "/v1/sessions/magic_link/request" { return .init(statusCode: 202, data: Data()) }
            if path.hasPrefix("/v1/factors/") {
                return link == 200
                    ? .init(statusCode: 200, data: linked)
                    : .init(statusCode: link, data: Data(#"{"code":"E_AUTH_IDENTITY_TAKEN"}"#.utf8), headers: headers)
            }
            if codeUnknown, path == "/v1/sessions/email_code", sent?["create_account"] as? Bool != true {
                return .init(statusCode: 409, data: Data(#"{"code":"E_AUTH_NO_ACCOUNT"}"#.utf8), headers: headers)
            }
            if unknown.contains(path), sent?["create_account"] as? Bool == false {
                return .init(statusCode: 409, data: asks, headers: headers)
            }
            if let create, sent?["create_account"] as? Bool == true {
                return .init(statusCode: 401, data: Data(#"{"code":"\#(create)"}"#.utf8), headers: headers)
            }
            return .init(statusCode: 200, data: session)
        }
    }

    private func makeWindow(
        terms: ProjectTerms? = nil, mode: AuthScreenMode = .signIn,
        methods: Set<FactorKind> = [.apple, .google, .magicLink], clock: TestClock? = nil,
        onCancel: (() -> Void)? = nil, onComplete: @escaping (Session) -> Void = { _ in }
    ) -> AuthScreenViewModel {
        let client = AuthClient(
            config: .test(baseURL: baseURL, keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        let vm = AuthScreenViewModel(
            auth: client, mode: mode, methods: methods,
            google: { _ in GoogleCredential(idToken: "g") },
            uptime: { (clock?.now() ?? Date()).timeIntervalSinceReferenceDate },
            onComplete: onComplete, onCancel: onCancel)
        vm.setOptionsForTesting(methods: methods, terms: terms)
        self.client = client
        return vm
    }

    private func bodies(_ path: String) -> [[String: Any]] {
        URLProtocolStub.recordedRequests().filter { $0.url?.path == path }.compactMap {
            $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
    }

    private let google = "/v1/sessions/google", apple = "/v1/sessions/apple"

    private func prompt(_ vm: AuthScreenViewModel, line: UInt = #line) -> IdentityPrompt? {
        guard case .identityPrompt(let prompt) = vm.state else {
            XCTFail("state is \(vm.state)", line: line)
            return nil
        }
        return prompt
    }

    func testANewGoogleAccountIsAskedAboutThenMade() async {
        serve(unknown: [google])
        var completed = 0
        let vm = makeWindow(
            terms: ProjectTerms(version: "2026-12", termsURL: "https://a.example/t", privacyURL: nil),
            onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        let asked = prompt(vm)
        XCTAssertEqual(asked?.identity.email, "pat@example.com")
        XCTAssertEqual(asked.map(vm.waysBack), [])
        XCTAssertNil(vm.error)
        XCTAssertEqual(completed, 0)

        await vm.createAccountForIdentity()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(vm.lastUsed, .google)
        let sent = bodies(google)
        XCTAssertEqual(sent.map { $0["create_account"] as? Bool }, [false, true])
        XCTAssertEqual(sent[0]["nonce"] as? String, sent[1]["nonce"] as? String)
        let agreed = URLProtocolStub.recordedRequests().last?.value(forHTTPHeaderField: "Gk-Terms-Agreed")
        XCTAssertEqual(agreed, "2026-12")
        XCTAssertTrue(bodies("/v1/factors/google").isEmpty)
    }

    func testANewAppleAccountIsMadeWithTheSameToken() async {
        serve(unknown: [apple])
        let vm = makeWindow()
        await vm.signInWithApple()
        XCTAssertNotNil(prompt(vm))
        await vm.createAccountForIdentity()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        let sent = bodies(apple)
        XCTAssertEqual(sent.map { $0["create_account"] as? Bool }, [false, true])
        XCTAssertEqual(sent[0]["nonce"] as? String, sent[1]["nonce"] as? String)
    }

    func testAnExplicitSignUpIsNotAsked() async {
        serve(unknown: [google])
        let vm = makeWindow(mode: .signUp)
        await vm.signInWithGoogle()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(bodies(google).first?["create_account"] as? Bool, true)
    }

    func testSigningInTheOldWayConnectsTheNewOne() async {
        serve(unknown: [google], exists: true, methods: ["apple", "magic_link", "github"])
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        // GitHub is not one this window offers.
        XCTAssertEqual(prompt(vm).map(vm.waysBack), [.apple, .magicLink])

        await vm.signInBefore(with: .apple)
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
        XCTAssertEqual(bodies("/v1/factors/google").first?["id_token"] as? String, "g")
        XCTAssertEqual(completed, 0, "the app hears of it when the window is done")
        vm.finishConnected()
        XCTAssertEqual(completed, 1)
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
    }

    func testClosingTheConnectedStepIsSignedInAsWell() async {
        serve(unknown: [google], exists: true, methods: ["apple"])
        var completed = 0, cancelled = 0
        let vm = makeWindow(onCancel: { cancelled += 1 }, onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .apple)
        vm.cancel()
        XCTAssertEqual([completed, cancelled], [1, 0])
    }

    func testTheEmailedCodeGoesToTheKnownAddressAndConnects() async {
        serve(unknown: [google], exists: true, methods: ["magic_link"])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .magicLink)
        guard case .emailCode(let entry) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(entry.email, "pat@example.com")
        XCTAssertEqual(bodies("/v1/sessions/magic_link/request").first?["kind"] as? String, "signin")
        await vm.submitCode("482915")
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .magicLink, added: .google)))
    }

    func testAnotherWayFromTheFirstScreenConnectsAnAppleAccount() async {
        serve(unknown: [apple])
        let vm = makeWindow()
        await vm.signInWithApple()
        let nonce = bodies(apple).first?["nonce"] as? String
        vm.signInAnotherWay()
        XCTAssertEqual(vm.state, .entry)
        await vm.signInWithGoogle()
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .google, added: .apple)))
        XCTAssertEqual(bodies("/v1/factors/apple").first?["nonce"] as? String, nonce)
    }

    func testBackForgetsTheIdentity() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.goBack()
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(bodies("/v1/factors/google").isEmpty)
    }

    func testAFailureToConnectStillSignsIn() async {
        serve(unknown: [google], exists: true, methods: ["apple"], link: 409)
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .apple)
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertNil(vm.error)
        XCTAssertEqual(completed, 1)
    }

    func testASecondUnknownIdentityTakesTheFirstOnesPlace() async {
        serve(unknown: [google, apple])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        await vm.signInWithApple()
        XCTAssertEqual(prompt(vm)?.pending.factorKind, .apple)
        await vm.createAccountForIdentity()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertTrue(bodies("/v1/factors/google").isEmpty)
    }

    // MARK: - What was held is linked to no other account

    private func assertNothingLinked(line: UInt = #line) {
        XCTAssertTrue(bodies("/v1/factors/google").isEmpty, "Google was linked", line: line)
    }

    func testBackFromTheCodeForgetsTheIdentity() async {
        serve(unknown: [google], exists: true, methods: ["magic_link"])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .magicLink)
        vm.goBack()
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testTheSignUpViewForgetsTheIdentity() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        vm.show(.signUp)
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testANewEmailAccountGetsNoIdentity() async {
        serve(unknown: [google, "/v1/sessions/email_code"], codeUnknown: true)
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        vm.email = "new@example.com"
        await vm.submitEmail()
        await vm.submitCode("482915")
        guard case .emailCode(let entry) = vm.state, entry.phase == .noAccount else {
            return XCTFail("state is \(vm.state)")
        }
        await vm.createAccount()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testASignOutForgetsTheIdentity() async throws {
        serve(unknown: [])
        let vm = makeWindow()
        try await XCTUnwrap(client).signInWithGoogle(idToken: "other", nonce: "n")
        serve(unknown: [google])
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        try? await client?.signOut()
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testAfterTenMinutesNothingIsLinked() async {
        serve(unknown: [google])
        let clock = TestClock()
        let vm = makeWindow(clock: clock)
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        clock.advance(by: 10 * 60)
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testAFailureToCreateKeepsTheOtherWaysOut() async {
        serve(unknown: [google], create: "E_INTERNAL")
        let vm = makeWindow()
        await vm.signInWithGoogle()
        await vm.createAccountForIdentity()
        XCTAssertNotNil(prompt(vm))
        XCTAssertNotNil(vm.error)
        vm.signInAnotherWay()
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
    }

    func testAnExpiredIdentityGoesBackToTheFirstScreen() async {
        serve(unknown: [google], create: "E_AUTH_GOOGLE_TOKEN_INVALID")
        let vm = makeWindow()
        await vm.signInWithGoogle()
        await vm.createAccountForIdentity()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.error, .googleTokenInvalid)
    }

    // MARK: - The app hears of the session once

    func testTheAppHearsWhenTheWindowIsTakenAway() async {
        for leave in [{ (vm: AuthScreenViewModel) in vm.windowGone() }, { $0.screenDisappeared() }] {
            serve(unknown: [google], exists: true, methods: ["apple"])
            var completed = 0
            let vm = makeWindow(onComplete: { _ in completed += 1 })
            await vm.signInWithGoogle()
            await vm.signInBefore(with: .apple)
            leave(vm)
            XCTAssertEqual(completed, 1)
        }
    }

    func testAViewTakenAwayBeforeTheEndIsNotWaitedFor() async {
        serve(unknown: [google], exists: true, methods: ["apple"])
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        vm.screenDisappeared()
        await vm.signInBefore(with: .apple)
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(completed, 1)
    }

    func testAClosedWindowForgetsTheIdentity() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.windowGone()
        XCTAssertEqual(vm.state, .entry)
        vm.windowShown()
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        assertNothingLinked()
    }

    func testAnOldViewThatGoesLateSaysNothing() async {
        serve(unknown: [google], exists: true, methods: ["apple"])
        let vm = makeWindow()
        let old = UUID(), new = UUID()
        vm.screenAppeared(old)
        vm.screenAppeared(new)
        vm.screenDisappeared(old)
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .apple)
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
    }

    func testCloseThenDoneTellsTheAppOnce() async {
        serve(unknown: [google], exists: true, methods: ["apple"])
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        await vm.signInWithGoogle()
        await vm.signInBefore(with: .apple)
        vm.cancel()
        vm.finishConnected()
        XCTAssertEqual(completed, 1)
    }

    // MARK: - The ways back

    func testThePasswordIsAWayBackAndTheSameProviderIsNot() async {
        serve(unknown: [google], exists: true, methods: ["google", "password"])
        let vm = makeWindow(methods: [.apple, .google, .password])
        await vm.signInWithGoogle()
        XCTAssertEqual(prompt(vm).map(vm.waysBack), [.password])
        await vm.signInBefore(with: .password)
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.entryStep, .password)
        XCTAssertEqual(vm.email, "pat@example.com")
    }

    // An app that calls the client itself makes the account at once, as
    // it always did.
    func testTheClientAloneDoesNotAsk() async throws {
        serve(unknown: [google])
        let client = AuthClient(
            config: .test(baseURL: baseURL, keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        try await client.signInWithGoogle(idToken: "g", nonce: "n")
        XCTAssertNil(bodies(google).first?["create_account"])
    }
}
