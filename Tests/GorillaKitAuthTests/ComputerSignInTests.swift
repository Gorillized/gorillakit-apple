import LocalAuthentication
import XCTest
@testable import GorillaKitAuth

// Signing a computer in with its QR code: what counts as a code, the
// two requests, and the phone's screen model.
@MainActor
final class ComputerSignInTests: XCTestCase {
    private var service = ""
    private let code = "2zcdSmpfL8u9SHLxtATEiw"
    private var link: String { "https://auth.test/ui/qr#" + code }

    override func setUp() async throws {
        service = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: service, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    private final class Owner: OwnerCheck {
        var answer: OwnerAnswer = .yes
        var asked = 0
        var confirmation: OwnerConfirmation? { .faceID }
        var during: (() -> Void)?
        func confirm(reason: String) async -> OwnerAnswer {
            asked += 1
            during?()
            return answer
        }
    }

    private func client() async throws -> AuthClient {
        let keychain = KeychainStorage(service: service, accessGroup: nil)
        try await TokenStore(keychain: keychain).save(TokenSnapshot(
            accessToken: "a", accessExpiresAt: Date().addingTimeInterval(900), refreshToken: "r",
            principalID: UUID(), scopes: ["user"]))
        return AuthClient(
            config: .test(baseURL: URL(string: "https://auth.test")!, keychainService: service),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            passkeyDriver: FakePasskeyDriver(), keychain: keychain, clock: { Date() })
    }

    private nonisolated static func problem(_ status: Int, _ code: String) -> URLProtocolStub.StubbedResponse {
        .init(statusCode: status, data: problemJSON(code: code), headers: ["Content-Type": "application/problem+json"])
    }

    // serve answers the lookup, the answer and the list of methods.
    private func serve(answer: @escaping @Sendable () -> URLProtocolStub.StubbedResponse = {
        .init(statusCode: 200, data: Data(#"{"allowed":true}"#.utf8))
    }) {
        URLProtocolStub.reset { request in
            switch request.url?.path {
            case "/v1/qr_sign_in/request":
                return .init(statusCode: 200, data: Data("""
                {"browser":"Chrome on Mac","requested_ip":"203.0.113.7","same_network":true,
                 "requested_at":"2026-12-25T10:00:00Z","expires_in":120}
                """.utf8))
            case "/v1/qr_sign_in/approve":
                return answer()
            case "/v1/factors":
                return .init(statusCode: 200, data: Data(#"{"methods":[{"kind":"email","email":"pat@example.com"}]}"#.utf8))
            default:
                return .init(statusCode: 404, data: Data())
            }
        }
    }

    private func answers() -> [Bool] {
        URLProtocolStub.recordedRequests().filter { $0.url?.path == "/v1/qr_sign_in/approve" }.compactMap { request in
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            XCTAssertEqual(body?["code"] as? String, code)
            return body?["allow"] as? Bool
        }
    }

    func testOnlyAComputersAddressIsACode() {
        XCTAssertEqual(AuthClient.qrSignInCode(scanned: link), code)
        XCTAssertEqual(AuthClient.qrSignInCode(scanned: " https://a.example/auth/ui/qr?project=1#\(code)\n"), code)
        for other in [
            "", code, "https://auth.test/ui/qr", "https://auth.test/ui/qr#short", "https://auth.test/other#" + code,
            "https://auth.test/ui/qr#" + code + "%20x", "divelab://ui/qr#" + code, "WIFI:S:home;;",
            "https://auth.test/ui/qr#" + String(repeating: "a", count: 129),
        ] {
            XCTAssertNil(AuthClient.qrSignInCode(scanned: other), other)
        }
    }

    func testApproving() async throws {
        serve()
        let owner = Owner()
        let model = ComputerSignInModel(auth: try await client(), owner: owner)
        await model.scanned("https://example.com")
        XCTAssertEqual(model.phase, .scanning(notACode: true))
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)
        await model.scanned(link)
        guard case .asking(let computer) = model.phase else { return XCTFail("\(model.phase)") }
        XCTAssertEqual(computer.browser, "Chrome on Mac")
        XCTAssertTrue(computer.sameNetwork)
        // Looking a code up answers nothing by itself.
        XCTAssertEqual(answers(), [])
        await model.allow()
        XCTAssertEqual(model.phase, .done(computer))
        XCTAssertEqual(owner.asked, 1)
        XCTAssertEqual(answers(), [true])
        // Closing the screen after that takes nothing back.
        model.leave()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(answers(), [true])
        XCTAssertEqual(model.email, "pat@example.com")
    }

    func testNothingIsAllowedWithoutTheOwner() async throws {
        serve()
        let owner = Owner()
        let model = ComputerSignInModel(auth: try await client(), owner: owner)
        await model.scanned(link)
        owner.answer = .cancelled
        await model.allow()
        XCTAssertNil(model.problem)
        owner.answer = .failed
        await model.allow()
        XCTAssertEqual(model.problem, AuthScreenStrings.computerNotConfirmed)
        // Closed while Face ID was on screen.
        owner.answer = .yes
        owner.during = { model.leave() }
        await model.allow()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(answers(), [false])
    }

    func testDenyingAndClosingBothSayNo() async throws {
        serve()
        let auth = try await client()
        let denied = ComputerSignInModel(auth: auth, owner: Owner())
        await denied.scanned(link)
        let closes = await denied.deny()
        XCTAssertTrue(closes)
        denied.leave()
        let closed = ComputerSignInModel(auth: auth, owner: Owner())
        await closed.scanned(link)
        closed.leave()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(answers(), [false, false])
    }

    // The answer to Approve is lost: the computer may be signed in, and
    // nothing says it is not.
    func testAnApprovalWhoseAnswerIsLost() async throws {
        serve { .init(statusCode: 503, data: Data()) }
        let model = ComputerSignInModel(auth: try await client(), owner: Owner())
        await model.scanned(link)
        await model.allow()
        XCTAssertTrue(model.unsure)
        // Approving again finds out.
        serve()
        await model.allow()
        guard case .done = model.phase else { return XCTFail("\(model.phase)") }

        // And a no that comes too late is told.
        serve { .init(statusCode: 503, data: Data()) }
        let late = ComputerSignInModel(auth: try await client(), owner: Owner())
        await late.scanned(link)
        await late.allow()
        serve { Self.problem(404, "E_AUTH_QR_CODE_INVALID") }
        var closes = await late.deny()
        XCTAssertFalse(closes)
        XCTAssertEqual(late.phase, .unsure)

        // Out of reach altogether: the person is told, on a sheet that
        // closes, and is not held on the question.
        serve { .init(statusCode: 503, data: Data()) }
        let offline = ComputerSignInModel(auth: try await client(), owner: Owner())
        await offline.scanned(link)
        await offline.allow()
        closes = await offline.deny()
        XCTAssertFalse(closes)
        XCTAssertEqual(offline.phase, .unsure)
        XCTAssertNil(offline.answering)
    }

    func testClosedDuringTheLookUp() async throws {
        serve()
        let model = ComputerSignInModel(auth: try await client(), owner: Owner())
        async let look: Void = model.scanned(link)
        while model.phase != .looking { await Task.yield() }
        model.leave()
        await look
        XCTAssertEqual(model.phase, .looking)
        try await Task.sleep(for: .milliseconds(100))
        // The second no is the one sent once the code was this person's.
        XCTAssertEqual(answers(), [false, false])
    }

    func testTwoTapsAreOneAnswer() async throws {
        serve()
        let owner = Owner()
        let model = ComputerSignInModel(auth: try await client(), owner: owner)
        await model.scanned(link)
        async let one: Void = model.allow()
        async let two: Void = model.allow()
        _ = await (one, two)
        XCTAssertEqual(owner.asked, 1)
        XCTAssertEqual(answers(), [true])
    }

    func testOnlyTheOwnerIsAYes() {
        for code in [LAError.userCancel, .appCancel, .systemCancel] {
            XCTAssertEqual(DeviceOwnerCheck.answer(to: LAError(code)), .cancelled)
        }
        for code in [LAError.authenticationFailed, .biometryLockout, .biometryNotEnrolled, .userFallback, .passcodeNotSet, .invalidContext] {
            XCTAssertEqual(DeviceOwnerCheck.answer(to: LAError(code)), .failed)
        }
        XCTAssertEqual(DeviceOwnerCheck.answer(to: URLError(.unknown)), .failed)
    }

    func testTheReaderSaysACodeOnce() {
        var reader = CodeReader()
        XCTAssertTrue(reader.takes("a"))
        XCTAssertFalse(reader.takes("a"))
        XCTAssertTrue(reader.takes("b"))
        reader.reading = false
        XCTAssertFalse(reader.takes("c"))
        reader.reading = true
        XCTAssertTrue(reader.takes("b"))
    }

    func testWhenItAsked() {
        let now = Date()
        XCTAssertEqual(ComputerSignInModel.asked(now.addingTimeInterval(-59), now: now), AuthScreenStrings.computerAskedNow)
        XCTAssertNotEqual(ComputerSignInModel.asked(now.addingTimeInterval(-61), now: now), AuthScreenStrings.computerAskedNow)
    }

    func testWhatTheServerRefuses() async throws {
        for (code, message) in [
            ("E_AUTH_QR_CODE_INVALID", AuthScreenStrings.computerExpired),
            ("E_AUTH_QR_SECOND_FACTOR_NEEDED", AuthScreenStrings.computerSecondFactor),
            ("E_AUTH_QR_TERMS_NOT_AGREED", AuthScreenStrings.computerTerms),
        ] {
            serve { Self.problem(403, code) }
            let model = ComputerSignInModel(auth: try await client(), owner: Owner())
            await model.scanned(link)
            await model.allow()
            XCTAssertEqual(model.phase, .failed(message))
            model.scanAgain()
            XCTAssertEqual(model.phase, .scanning(notACode: false))
        }
        // A server in trouble leaves the question open.
        serve { .init(statusCode: 503, data: Data()) }
        let model = ComputerSignInModel(auth: try await client(), owner: Owner())
        await model.scanned(link)
        await model.allow()
        guard case .asking = model.phase else { return XCTFail("\(model.phase)") }
        XCTAssertNotNil(model.problem)
    }

    func testAProjectWithoutIt() async throws {
        URLProtocolStub.reset { _ in .init(statusCode: 404, data: Data()) }
        do {
            _ = try await client().lookUpQRSignIn(code: code)
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? AuthError, .qrSignInUnavailable)
        }
    }
}
