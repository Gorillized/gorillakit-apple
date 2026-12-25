import Combine
import Foundation
import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

// The simple layout's own steps: the first screen that asks for an email
// alone, "Other ways", Google beside the code to a Gmail address, and
// "Find it".
@MainActor
final class SimpleWindowTests: XCTestCase {
    private let baseURL = URL(string: "https://auth.example.com")!
    private let principalID = UUID()
    private var keychainService = ""
    private let google = "/v1/sessions/google", apple = "/v1/sessions/apple"
    private let provider = "/v1/sessions/provider", link = "/v1/sessions/magic_link/redeem"
    private var defaults = UserDefaults.standard
    // The client of the window made last.
    private var client: AuthClient?

    override func setUp() async throws {
        keychainService = "gkit.simple." + UUID().uuidString
        defaults = UserDefaults(suiteName: keychainService)!
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        defaults.removePersistentDomain(forName: keychainService)
    }

    // serve: the paths in `unknown` have no account until create_account is
    // true, and those in `refused` answer with an error of auth's.
    private func serve(unknown: Set<String> = [], refused: [String: String] = [:]) {
        let session = sessionBody(principalID)
        let linked = Data(#"{"factor_id":"\#(UUID().uuidString)","kind":"google"}"#.utf8)
        let headers = ["Content-Type": "application/problem+json"]
        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            if let code = refused[path] {
                return .init(statusCode: 401, data: Data(#"{"code":"\#(code)"}"#.utf8), headers: headers)
            }
            if path == "/v1/sessions/magic_link/request" { return .init(statusCode: 202, data: Data()) }
            if path.hasSuffix("/start") {
                return .init(statusCode: 200, data: Data(
                    #"{"authorize_url":"https://provider.test/x","expires_in":600}"#.utf8))
            }
            if path.hasPrefix("/v1/factors/") { return .init(statusCode: 200, data: linked) }
            if unknown.contains(path), sent?["create_account"] as? Bool != true {
                let whose = path.hasSuffix("email_code")
                    ? "" : #","data":{"email":"pat@example.com","account_exists":false}"#
                return .init(
                    statusCode: 409, data: Data(#"{"code":"E_AUTH_NO_ACCOUNT"\#(whose)}"#.utf8), headers: headers)
            }
            return .init(statusCode: 200, data: session)
        }
    }

    private func makeWindow(
        methods: Set<FactorKind> = [.apple, .google, .passkey, .magicLink],
        order: [AuthScreenMethod] = [],
        google: GoogleSignInProvider? = { _ in GoogleCredential(idToken: "g") },
        apple: FakeAppleDriver = FakeAppleDriver(),
        web: FakeWebDriver = FakeWebDriver(back: "divelab://sign-in?gk_ticket=t&gk_provider=github"),
        layoutPatience: Duration = .seconds(2),
        onComplete: @escaping (Session) -> Void = { _ in }
    ) -> AuthScreenViewModel {
        let client = AuthClient(
            config: AuthConfig(
                baseURL: baseURL, keychainService: keychainService,
                signInReturnURL: URL(string: "divelab://sign-in")),
            urlSession: URLProtocolStub.makeSession(), appleDriver: apple, webDriver: web,
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        self.client = client
        let vm = AuthScreenViewModel(
            auth: client, mode: .signIn, methods: methods, google: google,
            uptime: { Date().timeIntervalSinceReferenceDate }, defaults: defaults,
            layoutPatience: layoutPatience, onComplete: onComplete, onCancel: {})
        vm.setOptionsForTesting(methods: methods, terms: nil)
        vm.setLookForTesting(nil, order: order)
        vm.mergesSignUp = true
        return vm
    }

    private func bodies(_ path: String) -> [[String: Any]] {
        URLProtocolStub.recordedRequests().filter { $0.url?.path == path }.compactMap {
            $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
    }

    private func code(_ vm: AuthScreenViewModel, line: UInt = #line) -> EmailCodeEntry? {
        guard case .emailCode(let entry) = vm.state else {
            XCTFail("state is \(vm.state)", line: line)
            return nil
        }
        return entry
    }

    private func assertSignedIn(_ vm: AuthScreenViewModel, line: UInt = #line) {
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)", line: line) }
    }

    // MARK: - Other ways

    func testOtherWaysAreTheRestInTheProjectsOrder() {
        let vm = makeWindow(order: [.passkey, .google, .apple, .magicLink, .agent])
        vm.setAgentForTesting(offered: true, docURL: nil)
        XCTAssertEqual(vm.otherWays, [.passkey, .google, .agent])

        // Without email every way is on the first screen.
        let plain = makeWindow(methods: [.apple, .google])
        XCTAssertEqual(plain.otherWays, [])
        XCTAssertEqual(plain.orderedWays, [.apple, .google])
        plain.showOtherWays()
        XCTAssertEqual(plain.stepID, "entry", "there is nothing behind it")

        XCTAssertEqual(makeWindow(methods: [.apple, .magicLink]).otherWays, [])
    }

    func testOtherWaysAndBackKeepWhatWasTyped() {
        let vm = makeWindow()
        vm.email = "pat@example.com"
        vm.showOtherWays()
        XCTAssertEqual(vm.stepID, "otherWays")
        XCTAssertFalse(vm.goesBack)
        XCTAssertEqual(vm.leave(in: .simple)?.kind, .back)
        vm.leaveStep(in: .simple)
        XCTAssertEqual(vm.stepID, "entry")
        XCTAssertTrue(vm.goesBack)
        XCTAssertEqual(vm.email, "pat@example.com")
    }

    func testAWayBehindOtherWaysSignsInAndIsRemembered() async {
        serve()
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        vm.showOtherWays()
        await vm.signInWithGoogle()
        assertSignedIn(vm)
        XCTAssertEqual(vm.lastUsed, .google)
        XCTAssertEqual(completed, 1)
    }

    func testAFailureIsSaidWhereTheButtonIs() async {
        serve(refused: [google: "E_AUTH_GOOGLE_TOKEN_INVALID"])
        let vm = makeWindow()
        vm.showOtherWays()
        await vm.signInWithGoogle()
        XCTAssertEqual(vm.stepID, "otherWays")
        XCTAssertEqual(vm.error, .googleTokenInvalid)
        vm.goBack()
        XCTAssertNil(vm.error)
    }

    func testBackFromTheAgentsCodeReturnsToOtherWays() {
        let vm = makeWindow()
        vm.setAgentForTesting(offered: true, docURL: nil)
        vm.showOtherWays()
        vm.press(.agent)
        XCTAssertEqual(vm.stepID, "agentCode")
        XCTAssertFalse(vm.goesBack)
        vm.goBack()
        XCTAssertEqual(vm.stepID, "otherWays")
        XCTAssertTrue(vm.goesBack)
    }

    // Back from "Other ways" is still choosing: what is held stays so.
    func testOtherWaysKeepTheHeldIdentity() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.signInAnotherWay()
        vm.showOtherWays()
        vm.goBack()
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
    }

    // MARK: - Google beside the code

    func testGoogleIsOfferedByTheAddresssDomainAlone() async {
        serve()
        for (address, offered) in [
            ("pat@gmail.com", true), ("Pat@GoogleMail.com", true), ("pat@example.com", false),
            ("pat@gmail.com.example.com", false), ("gmail.com@example.com", false), ("pat@notgmail.com", false),
        ] {
            let vm = makeWindow()
            vm.email = address
            await vm.submitEmail()
            XCTAssertEqual(code(vm)?.offersGoogle, offered, address)
        }
        XCTAssertEqual(bodies("/v1/sessions/magic_link/request").count, 6, "the code is sent all the same")
        XCTAssertTrue(bodies(google).isEmpty)

        // Not where the project or the window has no Google.
        for vm in [makeWindow(methods: [.apple, .magicLink]), makeWindow(google: nil)] {
            vm.email = "pat@gmail.com"
            await vm.submitEmail()
            XCTAssertEqual(code(vm)?.offersGoogle, false)
        }
    }

    func testGoogleInsteadOfTheCodeSignsInAndLeavesNoCodeStep() async {
        serve()
        var completed = 0
        let vm = makeWindow(onComplete: { _ in completed += 1 })
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        await vm.signInWithGoogleInstead()
        assertSignedIn(vm)
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(vm.lastUsed, .google, "not the code that was never typed")
        // The code step's clock is no longer running: nothing turns it to
        // "Code expired" over a finished sign-in.
        XCTAssertFalse(vm.expireCodeIfDue())
        assertSignedIn(vm)
    }

    func testClosingGoogleLeavesTheCodeStepWorking() async {
        serve()
        let vm = makeWindow(google: { _ in throw CancellationError() })
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        await vm.signInWithGoogleInstead()
        XCTAssertEqual(code(vm)?.phase, .entering)
        XCTAssertNil(vm.error)
        await vm.submitCode("482915")
        assertSignedIn(vm)
        XCTAssertEqual(vm.lastUsed, .magicLink)
    }

    func testGoogleFailingAfterAWrongCodeSaysGoogleFailed() async {
        serve(refused: ["/v1/sessions/email_code": "E_AUTH_EMAIL_CODE_INVALID", google: "E_AUTH_GOOGLE_TOKEN_INVALID"])
        let vm = makeWindow()
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        await vm.submitCode("111111")
        XCTAssertEqual(code(vm)?.phase, .wrong)
        await vm.signInWithGoogleInstead()
        XCTAssertEqual(code(vm)?.phase, .entering)
        XCTAssertEqual(vm.error, .googleTokenInvalid)
    }

    func testAGoogleAccountNobodySignedUpWithIsAskedAboutFromTheCodeStep() async {
        serve(unknown: [google])
        let vm = makeWindow()
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        await vm.signInWithGoogleInstead()
        XCTAssertEqual(vm.stepID, "identity")
        XCTAssertFalse(vm.goesBack, "the question is a step on")
        XCTAssertEqual(bodies(google).first?["create_account"] as? Bool, false)
        // Back is the first screen, not the old code.
        vm.goBack()
        XCTAssertEqual(vm.stepID, "entry")
    }

    // Apple's sign-in, held while the person finds their account, goes to
    // the account Google opens and is held no longer.
    func testGoogleInsteadConnectsWhatIsHeld() async {
        serve(unknown: [apple])
        let vm = makeWindow()
        await vm.signInWithApple()
        vm.findAccount()
        vm.email = "pat@gmail.com"
        await vm.submitOtherEmail()
        await vm.signInWithGoogleInstead()
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .google, added: .apple)))
        XCTAssertEqual(bodies("/v1/factors/apple").count, 1)
    }

    // MARK: - Find it

    private func finding(_ vm: AuthScreenViewModel, _ address: String) async {
        await vm.signInWithGoogle()
        vm.findAccount()
        XCTAssertEqual(vm.stepID, "findAccount")
        vm.email = address
        await vm.submitOtherEmail()
    }

    func testFindItEmailsACodeAndConnects() async {
        serve(unknown: [google])
        let vm = makeWindow()
        vm.email = "typed@example.com"
        await vm.signInWithGoogle()
        vm.findAccount()
        XCTAssertEqual(vm.email, "", "the other email is asked for")
        XCTAssertFalse(vm.goesBack)
        await vm.submitOtherEmail()
        XCTAssertEqual(vm.stepID, "findAccount", "nothing typed, nothing sent")
        vm.email = "pat@example"
        await vm.submitOtherEmail()
        XCTAssertEqual(vm.entryProblem, .invalidEmail)
        vm.email = "other@example.com"
        await vm.submitOtherEmail()
        XCTAssertEqual(code(vm)?.email, "other@example.com")
        XCTAssertEqual(bodies("/v1/sessions/magic_link/request").first?["kind"] as? String, "signin")
        await vm.submitCode("482915")
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .magicLink, added: .google)))
    }

    // The one just refused is not offered again beside the code.
    func testGoogleIsNotOfferedToWhoeverCameFromIt() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await finding(vm, "other@gmail.com")
        XCTAssertEqual(code(vm)?.offersGoogle, false)
    }

    func testBackWhileFindingGoesAStepAtATimeAndKeepsTheIdentity() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await finding(vm, "tpyo@example.com")
        vm.goBack()
        XCTAssertEqual(vm.stepID, "findAccount")
        XCTAssertTrue(vm.goesBack)
        XCTAssertEqual(vm.email, "tpyo@example.com", "to correct")
        vm.goBack()
        XCTAssertEqual(vm.stepID, "identity")
        vm.findAccount()
        vm.email = "typo@example.com"
        await vm.submitOtherEmail()
        await vm.submitCode("482915")
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .magicLink, added: .google)))
    }

    func testBackFromTheQuestionItselfGivesTheIdentityUp() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.findAccount()
        vm.goBack()
        vm.goBack()
        XCTAssertEqual(vm.stepID, "entry")
        await vm.signInWithApple()
        assertSignedIn(vm)
        XCTAssertTrue(bodies("/v1/factors/google").isEmpty)
    }

    // The other email has no account either: the window says so and lets
    // the person try another. It never makes one there.
    func testAnEmailWithoutAnAccountIsNotGivenOneWhileFinding() async {
        serve(unknown: [google, "/v1/sessions/email_code"])
        let vm = makeWindow()
        await finding(vm, "new@example.com")
        await vm.submitCode("482915")
        XCTAssertEqual(vm.stepID, "noAccount")
        XCTAssertEqual(code(vm)?.findsAccount, true)
        await vm.createAccount()
        XCTAssertEqual(vm.stepID, "noAccount")
        XCTAssertEqual(bodies("/v1/sessions/email_code").count, 1, "nothing asked for an account")
        vm.goBack()
        XCTAssertEqual(vm.stepID, "findAccount")

        serve()
        vm.email = "right@example.com"
        await vm.submitOtherEmail()
        await vm.submitCode("482915")
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .magicLink, added: .google)))
    }

    // Outside "Find it" the same answer still offers to make one.
    func testANewEmailFromTheFirstScreenCanStillHaveAnAccount() async {
        serve(unknown: ["/v1/sessions/email_code"])
        let vm = makeWindow()
        vm.email = "new@example.com"
        await vm.submitEmail()
        await vm.submitCode("482915")
        XCTAssertEqual(code(vm)?.findsAccount, false)
        await vm.createAccount()
        assertSignedIn(vm)
    }

    func testTheOtherWaysUnderFindItConnectToo() async {
        serve(unknown: [google])
        let vm = makeWindow(order: [.google, .passkey, .apple, .magicLink, .agent])
        vm.setAgentForTesting(offered: true, docURL: nil)
        await vm.signInWithGoogle()
        vm.findAccount()
        guard case .identityPrompt(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.waysToFind(prompt), [.passkey, .apple], "not the one just used, nor the agent")
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
    }

    func testAPasswordProjectAsksForThePasswordAndConnects() async {
        serve(unknown: [google])
        let vm = makeWindow(methods: [.google, .password])
        await finding(vm, "other@example.com")
        XCTAssertEqual(vm.stepID, "password")
        vm.goBack()
        XCTAssertEqual(vm.stepID, "findAccount")
        await vm.submitOtherEmail()
        await vm.submitPassword("secret")
        XCTAssertNil(vm.error)
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .password, added: .google)))
    }

    func testWithoutEmailThereIsNothingToFindBy() async {
        serve(unknown: [google])
        let vm = makeWindow(methods: [.apple, .google])
        await vm.signInWithGoogle()
        guard case .identityPrompt(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertFalse(vm.canFindAccount(prompt))
        vm.findAccount()
        XCTAssertEqual(vm.stepID, "identity")
    }

    func testClosingTheWindowWhileFindingForgetsIt() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await finding(vm, "other@example.com")
        vm.windowGone()
        vm.goBack()
        XCTAssertEqual(vm.stepID, "entry", "nothing is left to go back to")
    }

    // MARK: - Back

    // Back while a provider's page is up takes the page away and stays on
    // the step its button is on, with what is held.
    func testBackWhileAProvidersPageIsUpStaysOnTheStep() async {
        for step in ["otherWays", "findAccount", "identity"] {
            serve(unknown: [google])
            let up = expectation(description: "the page is up")
            let gone = expectation(description: "the page went away")
            let vm = makeWindow(
                methods: [.apple, .google, .github, .magicLink],
                web: FakeWebDriver { _ in
                    up.fulfill()
                    do {
                        try await Task.sleep(for: .seconds(30))
                    } catch {
                        gone.fulfill()
                        throw error
                    }
                    throw URLError(.timedOut)
                })
            switch step {
            case "otherWays": vm.showOtherWays()
            case "findAccount":
                await vm.signInWithGoogle()
                vm.findAccount()
            default:
                vm.setStateForTesting(.identityPrompt(IdentityPrompt(
                    pending: PrimaryPending(factorKind: .google, email: ""),
                    identity: IdentityWithoutAccount(
                        email: "pat@example.com", accountExists: true, methods: ["github"]))))
            }
            let signingIn = Task {
                if step == "identity" { await vm.signInBefore(with: .github) } else { await vm.signInWithProvider(.github) }
            }
            await fulfillment(of: [up], timeout: 5)
            XCTAssertTrue(vm.waitsForProvider, step)
            vm.goBack()
            await fulfillment(of: [gone], timeout: 5)
            // Without the fix the page would stay up; do not wait for it.
            if vm.waitsForProvider { vm.cancelProviderStep() }
            await signingIn.value
            XCTAssertNil(vm.activity, step)
            XCTAssertNil(vm.error, step)
            XCTAssertEqual(vm.stepID, step)
            if step == "findAccount" {
                await vm.signInWithApple()
                XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
            }
        }
    }

    // Back from the authenticator returns to "Find your account" with what
    // is held, whichever way led there, and by the button the step draws.
    func testBackFromTheAuthenticatorReturnsToFindItAndKeepsTheIdentity() async {
        for byCode in [true, false] {
            serve(unknown: [google], refused: [
                "/v1/sessions/email_code": "E_AUTH_MFA_REQUIRED", provider: "E_AUTH_MFA_REQUIRED",
            ])
            let vm = makeWindow(methods: [.apple, .google, .github, .magicLink])
            await vm.signInWithGoogle()
            vm.findAccount()
            if byCode {
                vm.email = "other@example.com"
                await vm.submitOtherEmail()
                await vm.submitCode("482915")
            } else {
                await vm.signInWithProvider(.github)
            }
            XCTAssertEqual(vm.stepID, "mfa", "by code: \(byCode)")
            vm.leave(in: .simple)?.action()
            XCTAssertEqual(vm.stepID, "findAccount", "by code: \(byCode)")
            await vm.signInWithApple()
            XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .apple, added: .google)))
        }
    }

    func testBackFromTheAuthenticatorOtherwiseIsTheFirstScreen() async {
        serve(refused: [google: "E_AUTH_MFA_REQUIRED"])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        XCTAssertEqual(vm.stepID, "mfa")
        vm.leave(in: .simple)?.action()
        XCTAssertEqual(vm.stepID, "entry")
    }

    // "No passkey on this device" is about the step it was asked on.
    func testThePasskeyNoteDoesNotOutliveItsStep() async {
        serve(unknown: [google])
        let vm = makeWindow()
        await vm.signInWithGoogle()
        vm.findAccount()
        vm.setNoPasskeyHereForTesting()
        vm.goBack()
        XCTAssertFalse(vm.noPasskeyHere)
        vm.setNoPasskeyHereForTesting()
        vm.findAccount()
        XCTAssertFalse(vm.noPasskeyHere)
    }

    // MARK: - The emailed link

    // GoogleSheet is Google's sheet, up until it is answered.
    @MainActor
    private final class GoogleSheet {
        private var answer: CheckedContinuation<GoogleCredential, Error>?
        var isUp: Bool { answer != nil }
        func show() async throws -> GoogleCredential {
            try await withCheckedThrowingContinuation { answer = $0 }
        }
        func finish(_ result: Result<GoogleCredential, Error>) {
            answer?.resume(with: result)
            answer = nil
        }
    }

    private func until(_ holds: () -> Bool) async {
        for _ in 0..<100 where !holds() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // openLinkOverGoogle opens the emailed link while Google's sheet is up
    // from the code step, then ends the sheet.
    private func openLinkOverGoogle(_ end: Result<GoogleCredential, Error>) async -> AuthScreenViewModel {
        let sheet = GoogleSheet()
        let vm = makeWindow(google: { _ in try await sheet.show() })
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        let signingIn = Task { await vm.signInWithGoogleInstead() }
        await until { sheet.isUp }
        await vm.didReceiveMagicLinkToken("t")
        XCTAssertTrue(bodies(link).isEmpty, "it waits for the sheet")
        sheet.finish(end)
        await signingIn.value
        return vm
    }

    func testALinkOpenedOverGooglesSheetSignsInOnceItIsClosed() async {
        serve()
        let vm = await openLinkOverGoogle(.failure(CancellationError()))
        await until { if case .signedIn = vm.state { return true } else { return false } }
        assertSignedIn(vm)
        XCTAssertEqual(bodies(link).count, 1)
        XCTAssertEqual(vm.lastUsed, .magicLink)
    }

    func testALinkOpenedOverGooglesSheetIsNotNeededWhereGoogleSignedIn() async {
        serve()
        let vm = await openLinkOverGoogle(.success(GoogleCredential(idToken: "g")))
        assertSignedIn(vm)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(bodies(link).isEmpty)
        XCTAssertEqual(vm.lastUsed, .google)
    }

    // Google led to the question, so the link's turn has passed: whose it
    // is nobody knows, and it must not become the account to connect to.
    func testALinkOpenedOverGooglesSheetIsDroppedWhereGoogleHasNoAccount() async {
        serve(unknown: [google])
        let vm = await openLinkOverGoogle(.success(GoogleCredential(idToken: "g")))
        XCTAssertEqual(vm.stepID, "identity")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(vm.stepID, "identity")
        XCTAssertTrue(bodies(link).isEmpty)
        await vm.signInBefore(with: .magicLink)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(bodies(link).isEmpty, "nor later")
        assertNothingConnected()
    }

    func testAWaitingLinkGoesWithItsWindowUnlessTheSignInIsKept() async {
        for kept in [false, true] {
            serve()
            let sheet = GoogleSheet()
            let vm = makeWindow(google: { _ in try await sheet.show() })
            vm.email = "pat@gmail.com"
            await vm.submitEmail()
            let signingIn = Task { await vm.signInWithGoogleInstead() }
            await until { sheet.isUp }
            await vm.didReceiveMagicLinkToken("t")
            if kept { XCTAssertTrue(vm.stayForNextOpening()) }
            vm.windowGone()
            sheet.finish(.failure(CancellationError()))
            await signingIn.value
            if kept {
                await until { if case .signedIn = vm.state { return true } else { return false } }
                assertSignedIn(vm)
            } else {
                try? await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(bodies(link).count, kept ? 1 : 0, "kept: \(kept)")
        }
    }

    private func assertNothingConnected(line: UInt = #line) {
        let sent = URLProtocolStub.recordedRequests().compactMap { $0.url?.path }
        XCTAssertEqual(sent.filter { $0.hasPrefix("/v1/factors/") }, [], line: line)
    }

    // A link says nothing of whose it is, so it signs in and connects
    // nothing, by whichever way the code step was reached.
    func testALinkNeverConnectsWhatIsHeld() async {
        for way in [google, apple] {
            for finds in [true, false] {
                serve(unknown: [way])
                let vm = makeWindow()
                if way == google { await vm.signInWithGoogle() } else { await vm.signInWithApple() }
                XCTAssertEqual(vm.stepID, "identity")
                if finds { vm.findAccount() } else { vm.signInAnotherWay() }
                vm.email = "other@example.com"
                if finds { await vm.submitOtherEmail() } else { await vm.submitEmail() }
                XCTAssertNotNil(code(vm))
                await vm.didReceiveMagicLinkToken("t")
                assertSignedIn(vm)
                XCTAssertEqual(bodies(link).count, 1)
                assertNothingConnected()
            }
        }
    }

    // Nor by way of the authenticator, and Back from there is the first
    // screen, with nothing held, for a provider's account too.
    func testALinkThatAsksForMoreLeavesTheQuestionBehind() async {
        for way in [google, provider] {
            serve(unknown: [way], refused: [link: "E_AUTH_MFA_REQUIRED"])
            let vm = makeWindow(methods: [.apple, .google, .github, .magicLink])
            if way == google { await vm.signInWithGoogle() } else { await vm.signInWithProvider(.github) }
            vm.findAccount()
            vm.email = "other@example.com"
            await vm.submitOtherEmail()
            await vm.didReceiveMagicLinkToken("t")
            XCTAssertEqual(vm.stepID, "mfa", way)
            vm.leave(in: .simple)?.action()
            XCTAssertEqual(vm.stepID, "entry", way)
            await vm.signInWithApple()
            assertSignedIn(vm)
            assertNothingConnected()
        }
    }

    // A link that opened nothing took nothing: the code still connects.
    func testACodeConnectsAfterALinkThatWasRefused() async {
        serve(unknown: [google], refused: [link: "E_AUTH_MAGIC_LINK_EXPIRED"])
        let vm = makeWindow()
        await finding(vm, "other@example.com")
        await vm.didReceiveMagicLinkToken("t")
        XCTAssertEqual(vm.error, .magicLinkExpired)
        XCTAssertEqual(code(vm)?.findsAccount, true)
        await vm.submitCode("482915")
        XCTAssertEqual(vm.state, .connected(ConnectedIdentity(before: .magicLink, added: .google)))
    }

    // Closing the window gives up what is held, whatever the link's answer
    // and though the same window is shown again before it comes.
    func testARefusedLinkGivesNothingBackToAClosedWindow() async {
        let closes: [@MainActor (AuthScreenViewModel) -> Void] = [{ $0.windowGone() }, { $0.cancel() }]
        for close in closes {
            for shownAgain in [false, true] {
                let sent = expectation(description: "the link was sent"), answer = DispatchSemaphore(value: 0)
                let session = sessionBody(principalID)
                let googlePath = google, linkPath = link
                URLProtocolStub.reset { request in
                    let headers = ["Content-Type": "application/problem+json"]
                    switch request.url?.path ?? "" {
                    case googlePath:
                        return .init(statusCode: 409, data: Data(
                            #"{"code":"E_AUTH_NO_ACCOUNT","data":{"email":"pat@example.com","account_exists":false}}"#.utf8),
                            headers: headers)
                    case linkPath:
                        sent.fulfill()
                        _ = answer.wait(timeout: .now() + 5)
                        return .init(statusCode: 401, data: Data(
                            #"{"code":"E_AUTH_MAGIC_LINK_EXPIRED"}"#.utf8), headers: headers)
                    case "/v1/sessions/magic_link/request": return .init(statusCode: 202, data: Data())
                    default: return .init(statusCode: 200, data: session)
                    }
                }
                let vm = makeWindow()
                await finding(vm, "other@example.com")
                let opening = Task { await vm.didReceiveMagicLinkToken("t") }
                await fulfillment(of: [sent], timeout: 5)
                close(vm)
                if shownAgain { vm.windowShown() }
                answer.signal()
                await opening.value
                await vm.submitCode("482915")
                assertSignedIn(vm)
                XCTAssertEqual(bodies("/v1/sessions/email_code").count, 1)
                assertNothingConnected()
            }
        }
    }

    // On "There's no account for ..." a dead link leaves the person finding
    // their account: Google, which they came from, is not offered.
    func testAnExpiredLinkWhereThereIsNoAccountStillFindsIt() async {
        serve(unknown: [google, "/v1/sessions/email_code"], refused: [link: "E_AUTH_MAGIC_LINK_EXPIRED"])
        let vm = makeWindow()
        await finding(vm, "other@gmail.com")
        await vm.submitCode("482915")
        XCTAssertEqual(code(vm)?.phase, .noAccount)
        await vm.didReceiveMagicLinkToken("t")
        XCTAssertEqual(code(vm)?.phase, .expired)
        XCTAssertEqual(code(vm)?.findsAccount, true)
        XCTAssertEqual(code(vm)?.offersGoogle, false)
        vm.goBack()
        XCTAssertEqual(vm.stepID, "findAccount")
    }

    // The app signs someone in as the code's session opens: what is held
    // is not connected to that account.
    func testWhatIsHeldIsNotConnectedToASessionTheAppOpened() async throws {
        let mine = sessionBody(principalID), other = UUID()
        let others = sessionBody(other)
        serve(unknown: [google])
        let vm = makeWindow()
        await finding(vm, "other@example.com")
        URLProtocolStub.reset { request in
            let sent = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            return .init(statusCode: 200, data: sent.contains("app@example.com") ? others : mine)
        }
        let client = try XCTUnwrap(self.client)
        // As the code's session is published, the main thread is held until
        // the app's is kept, so that it is published before the window
        // goes on.
        var app: Task<Bool, Error>?
        let watching = client.$session.sink { session in
            guard session != nil, app == nil else { return }
            app = Task.detached {
                try await client.signInWithEmailCode(email: "app@example.com", code: "111111")
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        defer { watching.cancel() }
        await vm.submitCode("482915")
        _ = try await app?.value
        XCTAssertEqual(client.session?.principalID, other)
        assertNothingConnected()
        XCTAssertEqual(vm.error, .noSession)
    }

    private func sessionBody(_ principal: UUID) -> Data {
        Data(#"{"kind":"signin","access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principal.uuidString)","factor_id":"\#(principal.uuidString)"}"#.utf8)
    }

    // What fails on "Find your account" stays there, and Back goes out:
    // to the question, then to the first screen.
    func testBackAfterAFailureOnFindItDoesNotGoRound() async {
        for failure in ["email", "provider", "apple"] {
            serve(unknown: [google], refused: ["/v1/sessions/magic_link/request": "E_INTERNAL"])
            let closed = FakeAppleDriver()
            closed.override = { _ in throw AuthError.appleSignInCancelled }
            let vm = makeWindow(methods: [.apple, .google, .github, .magicLink], apple: closed,
                web: FakeWebDriver { _ in throw URLError(.notConnectedToInternet) })
            await vm.signInWithGoogle()
            vm.findAccount()
            switch failure {
            case "email":
                vm.email = "other@example.com"
                await vm.submitOtherEmail()
            case "provider": await vm.signInWithProvider(.github)
            default: await vm.signInWithApple()
            }
            XCTAssertEqual(vm.stepID, "findAccount", failure)
            XCTAssertEqual(vm.error == nil, failure == "apple", failure)
            vm.goBack()
            XCTAssertEqual(vm.stepID, "identity", failure)
            vm.goBack()
            XCTAssertEqual(vm.stepID, "entry", failure)
        }
    }

    // MARK: - The code's button

    // A whole code goes by itself, so there is no button until one is
    // needed: after a request that failed, or the refused code again.
    func testTheCodesButtonComesOnlyWhereTheCodeDidNotGoByItself() async {
        serve(refused: ["/v1/sessions/email_code": "E_AUTH_EMAIL_CODE_INVALID"])
        let vm = makeWindow()
        vm.email = "pat@example.com"
        await vm.submitEmail()
        vm.codeChanged(to: "48291")
        XCTAssertFalse(vm.codeNeedsButton)
        let sending = vm.codeChanged(to: "482915")
        XCTAssertFalse(vm.codeNeedsButton, "about to be sent")
        await sending?.value
        XCTAssertFalse(vm.codeNeedsButton, "refused, and the field is empty")
        XCTAssertNil(vm.codeChanged(to: "482915"))
        XCTAssertTrue(vm.codeNeedsButton, "the same code is not sent twice by typing")

        URLProtocolStub.reset { _ in .init(statusCode: 500, data: Data()) }
        await vm.codeChanged(to: "111111")?.value
        XCTAssertNotNil(vm.error)
        XCTAssertTrue(vm.codeNeedsButton)
    }

    // MARK: - The layout before auth has answered

    private func options(_ look: String) {
        let answer = Data(#"{"methods":["magic_link","apple"],"google_client_ids":[]\#(look)}"#.utf8)
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: answer) }
    }

    func testTheProjectsLastLayoutDrawsAtTheNextOpening() async {
        options(#","look":{"layout":"circles"}"#)
        let first = makeWindow()
        first.waitForLayout()
        XCTAssertTrue(first.isLoading(first.resolving(.default)), "the layout is not known yet")
        XCTAssertFalse(
            first.isLoading(first.resolving(AuthScreenTheme(layout: .classic))), "the app's own needs no wait")
        await first.loadOptions()
        XCTAssertFalse(first.isLoading(first.resolving(.default)))
        XCTAssertEqual(first.resolving(.default).layout, .circles)

        let second = makeWindow()
        second.waitForLayout()
        XCTAssertFalse(second.isLoading(second.resolving(.default)))
        XCTAssertEqual(second.resolving(.default).layout, .circles, "before auth has answered")
        XCTAssertEqual(second.resolving(AuthScreenTheme(layout: .classic)).layout, .classic)
        // The project went back to the default.
        options("")
        await second.loadOptions()
        XCTAssertEqual(second.resolving(.default).layout, .simple)
        XCTAssertEqual(makeWindow().resolving(.default).layout, .simple)
    }

    func testTheWaitForTheLayoutIsShort() async {
        URLProtocolStub.reset { _ in
            Thread.sleep(forTimeInterval: 1)
            return .init(statusCode: 500, data: Data())
        }
        let vm = makeWindow(layoutPatience: .milliseconds(50))
        vm.waitForLayout()
        let loading = Task { await vm.loadOptions() }
        let began = Date()
        await until { !vm.awaitsLayout }
        XCTAssertFalse(vm.awaitsLayout)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.9)
        await loading.value
    }

    // MARK: - What only simple has

    func testAppleAndOtherWaysOnTheFirstScreen() {
        let both = makeWindow()
        XCTAssertTrue(both.appleStandsFirst)
        XCTAssertEqual(both.otherWays.isEmpty, false)
        let noApple = makeWindow(methods: [.google, .magicLink])
        XCTAssertFalse(noApple.appleStandsFirst)
        XCTAssertEqual(noApple.otherWays, [.google])
        XCTAssertFalse(makeWindow(methods: [.apple, .google]).appleStandsFirst, "a row among the others")
    }

    func testGoogleUnderTheCodeAndFindItAreOnlyInSimple() async {
        serve(unknown: [apple])
        let vm = makeWindow()
        vm.email = "pat@gmail.com"
        await vm.submitEmail()
        guard let entry = code(vm) else { return }
        XCTAssertEqual(AuthScreenLayout.allCases.filter { vm.offersGoogle(entry, in: $0) }, [.simple])
        vm.goBack()
        await vm.signInWithApple()
        guard case .identityPrompt(let prompt) = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(AuthScreenLayout.allCases.filter { vm.offersFinding(prompt, in: $0) }, [.simple])
    }

    // MARK: - The look

    #if canImport(SwiftUI)
    // Google's button has the fills its guidelines allow and no other;
    // Apple's is black on white. No palette changes either.
    func testGooglesAndApplesButtonsKeepTheirMakersColours() {
        let pink = AuthScreenPalette.hex(0xFF00AA)
        let odd = AuthScreenPalette(
            sheet: pink, ink: pink, muted: pink, hairline: pink, faint: pink, action: pink, actionText: pink,
            error: pink, fill: pink)
        XCTAssertEqual(WayButton.colours(.google, dark: false, palette: odd).fill, .white)
        XCTAssertNotNil(WayButton.colours(.google, dark: false, palette: odd).outline)
        XCTAssertEqual(WayButton.colours(.google, dark: true, palette: odd).fill, AuthScreenPalette.hex(0x131314))
        for dark in [false, true] {
            let apple = WayButton.colours(.apple, dark: dark, palette: odd)
            XCTAssertEqual(apple.fill, AuthScreenPalette.hex(0xFFFFFF))
            XCTAssertEqual(apple.ink, AuthScreenPalette.hex(0x000000))
            XCTAssertEqual(WayButton.colours(.github, dark: dark, palette: odd).fill, pink)
        }
    }

    // In a list of ways the shape and the place are one view's, and all are
    // painted as Google's is, but Apple's: its logo and title are pure black
    // on plain white, on every ground.
    func testTheWaysInAListLookAlike() {
        let white = AuthScreenPalette.hex(0xFFFFFF), black = AuthScreenPalette.hex(0x000000)
        for (dark, lineless) in [(false, false), (true, false), (false, true), (true, true)] {
            let palette = dark ? AuthScreenPalette.standardDark : .standardLight
            func row(_ way: AuthScreenMethod) -> MethodCircle.Colours {
                WayButton.colours(way, dark: dark, palette: palette, listed: true, lineless: lineless)
            }
            for way in AuthScreenMethod.allCases where way != .apple {
                XCTAssertEqual(row(way), row(.google))
            }
            XCTAssertEqual(row(.apple).fill, white)
            XCTAssertEqual(row(.apple).ink, black)
            if !dark { XCTAssertEqual(row(.apple).outline, row(.google).outline) }
        }
    }

    // On the iPhone's glass no button has a line, and the words are white
    // on a light veil in dark. An opaque card keeps the line.
    func testNoButtonHasALineOnTheGlass() {
        for dark in [false, true] {
            let palette = dark ? AuthScreenPalette.standardDark : .standardLight
            for way in AuthScreenMethod.allCases {
                for listed in [false, true] {
                    XCTAssertNil(WayButton.colours(
                        way, dark: dark, palette: palette, listed: listed, lineless: true).outline)
                }
            }
            XCTAssertNotNil(WayButton.colours(.github, dark: dark, palette: palette, listed: true).outline)
        }
        let row = WayButton.colours(.github, dark: true, palette: .standardDark, listed: true, lineless: true)
        XCTAssertEqual(row.fill, .white.opacity(0.16))
        XCTAssertEqual(row.ink, .white)
        XCTAssertNotEqual(
            WindowStyle.glassFill(dark: true, underField: true), WindowStyle.glassFill(dark: true),
            "Continue is not a second field")
    }

    func testCirclesKeepsItsGlass() {
        XCTAssertEqual(AuthScreen.glassTint(dark: true, layout: .circles), 0.7)
        XCTAssertGreaterThan(AuthScreen.glassTint(dark: true, layout: .simple), 0.7)
        XCTAssertEqual(
            AuthScreen.glassTint(dark: false, layout: .simple), AuthScreen.glassTint(dark: false, layout: .circles))
    }

    func testTheLineComesBackForThoseWhoNeedIt() {
        XCTAssertTrue(WindowStyle.lineless(onGlass: true, reduceTransparency: false, moreContrast: false))
        XCTAssertFalse(WindowStyle.lineless(onGlass: true, reduceTransparency: true, moreContrast: false))
        XCTAssertFalse(WindowStyle.lineless(onGlass: true, reduceTransparency: false, moreContrast: true))
        XCTAssertFalse(WindowStyle.lineless(onGlass: false, reduceTransparency: false, moreContrast: false))
    }

    // Creating an account agrees to the terms: a Return meant for the code
    // or the field never does it.
    func testReturnDoesNotPressCreateAccount() {
        let button = NoAccountView.createButton(busy: false) {}
        XCTAssertFalse(button.pressesOnReturn)
        XCTAssertEqual(button.title, "Create account")
    }

    func testOnlySimplesCardFitsItsStep() {
        XCTAssertTrue(AuthScreen.fitsStep("noAccount", in: .simple))
        XCTAssertFalse(AuthScreen.fitsStep("entry", in: .simple), "it must not grow as the ways arrive")
        XCTAssertFalse(AuthScreen.fitsStep("noAccount", in: .circles))
    }

    func testSimpleIsTheSmallCard() {
        XCTAssertTrue(AuthScreenLayout.simple.smallCard)
        XCTAssertEqual(WindowCard.width(.simple, in: 900), WindowCard.width(.circles, in: 900))
        XCTAssertEqual(
            WindowCard.minHeight(.simple, compact: false, width: 476),
            WindowCard.minHeight(.circles, compact: false, width: 476))
    }
    #endif

    // Every string of the window is in the catalog, so it can be
    // translated.
    func testTheNewWordsAreInTheCatalog() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GorillaKitAuth/AuthScreen")
        let catalog = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sources.appendingPathComponent("Localization/strings.xcstrings"))) as? [String: Any]
        let keys = try XCTUnwrap(catalog?["strings"] as? [String: Any]).keys
        let words = try String(contentsOf: sources.appendingPathComponent("AuthScreenStrings.swift"), encoding: .utf8)
        let used = words.matches(of: #/"(auth\.(?:simple|identity|code)\.[A-Za-z.]+)"/#).map { String($0.1) }
        XCTAssertGreaterThan(used.count, 30)
        XCTAssertEqual(used.filter { !keys.contains($0) }, [])
    }
}
