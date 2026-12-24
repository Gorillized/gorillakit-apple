import XCTest
@testable import GorillaKitAuth

// A sign-out waits for the server after the person is signed out here,
// and someone may sign in meanwhile. These hold the server's answers
// back, each until its gate opens.
final class SignOutRaceTests: XCTestCase {
    private let a = UUID(), b = UUID()
    private var service: String!

    override func setUp() async throws {
        service = uniqueKeychainService()
        GatedServer.reset()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: service, accessGroup: nil).deleteAll()
        GatedServer.reset()
    }

    // MARK: - signOut

    func testSomeoneWhoSignsInDuringASlowRevokeStays() async throws {
        let client = makeClient()
        try await signIn(client, a, "A")
        let revoke = GatedServer.hold("/v1/sessions/revoke", 200, ["revoked_count": 1])
        let signingOut = Task { try await client.signOut() }
        await revoke.asked()
        // Signed out here before the server has answered.
        await assertHolds(client, nil)
        try await signIn(client, b, "B")
        await assertHolds(client, b, refresh: "ref-B")
        revoke.open()
        try await signingOut.value
        await assertHolds(client, b, refresh: "ref-B")
        XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke"), ["ref-A with acc-A"])
    }

    func testSomeoneWhoSignsInDuringTheSignOutsRefreshStays() async throws {
        let clock = TestClock(), client = makeClient(clock: clock)
        try await signIn(client, a, "A")
        clock.advance(by: 3600)
        let refresh = GatedServer.hold("/v1/sessions/refresh", 200, pair("A2"))
        GatedServer.answer("/v1/sessions/revoke", 200, ["revoked_count": 1])
        let signingOut = Task { try await client.signOut() }
        await refresh.asked()
        try await signIn(client, b, "B")
        refresh.open()
        try await signingOut.value
        await assertHolds(client, b, refresh: "ref-B")
        XCTAssertEqual(GatedServer.sent("/v1/sessions/refresh"), ["ref-A with nobody"])
        XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke"), ["ref-A2 with acc-A2"])
    }

    func testSomeoneWhoSignsInDuringARefusedRevokeStays() async throws {
        let client = makeClient()
        try await signIn(client, a, "A")
        let revoke = GatedServer.hold("/v1/sessions/revoke", 401, ["code": "E_UNAUTHORIZED"])
        GatedServer.answer("/v1/sessions/refresh", 200, pair("A2"))
        let signingOut = Task { try await client.signOut() }
        await revoke.asked()
        try await signIn(client, b, "B")
        GatedServer.answer("/v1/sessions/revoke", 200, ["revoked_count": 1])
        revoke.open()
        try await signingOut.value
        await assertHolds(client, b, refresh: "ref-B")
        XCTAssertEqual(GatedServer.sent("/v1/sessions/refresh"), ["ref-A with nobody"])
        XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke"), ["ref-A with acc-A", "ref-A2 with acc-A2"])
    }

    // A refresh of the old session was already under way: the sign-out
    // waits for it rather than sending the same refresh token again, its
    // answer is not saved, and nobody gets the old person's token.
    func testARefreshUnderWayDoesNotBringTheOldSessionBack() async throws {
        let clock = TestClock(), client = makeClient(clock: clock)
        try await signIn(client, a, "A")
        clock.advance(by: 3600)
        let refresh = GatedServer.hold("/v1/sessions/refresh", 200, pair("A2"))
        GatedServer.answer("/v1/sessions/revoke", 200, ["revoked_count": 1])
        let asking = Task { try await client.getToken() }
        await refresh.asked()
        let signingOut = Task { try await client.signOut() }
        while await client.storedPrincipalID() != nil { await Task.yield() }
        try await signIn(client, b, "B")
        refresh.open()
        try await signingOut.value
        let token = try await asking.value
        XCTAssertEqual(token, "acc-B")
        await assertHolds(client, b, refresh: "ref-B")
        XCTAssertEqual(GatedServer.sent("/v1/sessions/refresh").count, 1)
        XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke"), ["ref-A2 with acc-A2"])
    }

    // The sign-in was called after the sign-out and is still under way
    // as that ends.
    func testASlowSignInBegunDuringTheSignOutIsKept() async throws {
        let client = makeClient()
        try await signIn(client, a, "A")
        let revoke = GatedServer.hold("/v1/sessions/revoke", 200, ["revoked_count": 1])
        let signingOut = Task { try await client.signOut() }
        await revoke.asked()
        let password = GatedServer.hold("/v1/sessions/password", 200, session(b, "B"))
        let signingIn = Task { try await client.signInWithPassword(email: "b@b.co", password: "p") }
        await password.asked()
        revoke.open()
        try await signingOut.value
        password.open()
        try await signingIn.value
        await assertHolds(client, b, refresh: "ref-B")
    }

    // Called one after the other and neither waited for: the sign-in,
    // called last, is kept.
    @MainActor
    func testASignInCalledRightAfterAnUnawaitedSignOutIsKept() async throws {
        #if compiler(>=6.2)
        GatedServer.answer("/v1/sessions/revoke", 200, ["revoked_count": 1])
        for _ in 0..<100 {
            let client = makeClient()
            try await signIn(client, a, "A")
            GatedServer.answer("/v1/sessions/password", 200, session(b, "B"))
            let signingOut = Task { @MainActor in try await client.signOut() }
            let signingIn = Task { @MainActor in try await client.signInWithPassword(email: "b@b.co", password: "p") }
            try await signingOut.value
            try await signingIn.value
            await assertHolds(client, b, refresh: "ref-B")
        }
        #else
        throw XCTSkip("signOut starts on the caller's actor from Swift 6.2")
        #endif
    }

    func testAFailedRevokeStillSignsOutAndTakesTheSharedCopy() async throws {
        let shared = KeychainStorage(service: uniqueKeychainService(), accessGroup: nil)
        defer { try? shared.deleteAll() }
        func part(_ s: String) -> String {
            Data(s.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        }
        let old = TokenSnapshot(
            accessToken: part(#"{"alg":"none"}"#) + "." + part(#"{"sub":"x"}"#) + ".s",
            accessExpiresAt: TestClock().now().addingTimeInterval(900), refreshToken: "ref-shared",
            principalID: a, scopes: ["user"])
        try await TokenStore(keychain: shared).save(old)
        let client = makeClient(shared: shared)
        GatedServer.answer("/v1/sessions/revoke", 500, [:])
        try await client.signOut()
        await assertHolds(client, nil)
        XCTAssertNil(try shared.read(.session))
        XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke").first?.hasPrefix("ref-shared"), true)
    }

    // A sign-in let go while its session was being saved: what was there
    // before is there again, unless something newer has come.
    func testASaveCanBeTakenBack() async throws {
        let store = TokenStore(keychain: KeychainStorage(service: service, accessGroup: nil))
        let moments = SignInMoments()
        func snapshot(_ who: UUID, _ name: String) -> TokenSnapshot {
            TokenSnapshot(
                accessToken: name, accessExpiresAt: TestClock().now(), refreshToken: name, principalID: who, scopes: [])
        }
        func save(_ s: TokenSnapshot) async throws -> (revision: Int, earlier: (snapshot: TokenSnapshot?, began: Int)) {
            let saved = try await store.save(s, began: moments.next(), in: moments)
            return try XCTUnwrap(saved)
        }
        let first = snapshot(a, "A"), second = snapshot(b, "B")
        let nothing = try await save(first), overFirst = try await save(second)
        let late = await store.undo(first, to: nothing.earlier)
        XCTAssertNil(late, "B is newer")
        let undone = await store.undo(second, to: overFirst.earlier)
        XCTAssertEqual(undone, overFirst.revision + 1)
        var left = await store.load()
        XCTAssertEqual(left, first)
        _ = await store.undo(first, to: nothing.earlier)
        left = await store.load()
        XCTAssertNil(left)
    }

    // MARK: - deleteAccount

    func testSomeoneWhoSignsInDuringADeletionStays() async throws {
        let client = makeClient()
        try await signIn(client, a, "A")
        let gone: [String: Any] = ["deleted_at": "2026-12-24T10:00:00Z", "removed": true]
        let deletion = GatedServer.hold("/v1/principal", 200, gone)
        let deleting = Task { try await client.deleteAccount() }
        await deletion.asked()
        try await signIn(client, b, "B")
        deletion.open()
        let answer = try await deleting.value
        XCTAssertTrue(answer.removed)
        await assertHolds(client, b, refresh: "ref-B")
        // Alone, the deleted person is signed out.
        GatedServer.answer("/v1/principal", 200, gone)
        try await client.deleteAccount()
        await assertHolds(client, nil)
    }

    // The deletion is refused as unauthorised while someone else signs
    // in: it is not sent again as them.
    func testADeletionIsNeverSentAsSomeoneElse() async throws {
        let client = makeClient()
        try await signIn(client, a, "A")
        let deletion = GatedServer.hold("/v1/principal", 401, ["code": "E_UNAUTHORIZED"])
        let deleting = Task { try await client.deleteAccount() }
        await deletion.asked()
        try await signIn(client, b, "B")
        deletion.open()
        do {
            _ = try await deleting.value
            XCTFail("nothing was thrown")
        } catch {
            XCTAssertEqual(error as? AuthError, .noSession)
        }
        await assertHolds(client, b, refresh: "ref-B")
        XCTAssertEqual(GatedServer.sent("/v1/principal").count, 1)
    }

    // MARK: - A sign-out while a sheet is up

    func testASignOutDuringASheetStopsTheSignIn() async throws {
        let ways: [(String, String, @Sendable (AuthClient) async throws -> Void)] = [
            ("Apple", "/v1/sessions/apple", { try await $0.signInWithApple() }),
            ("a passkey", "/v1/sessions/webauthn", { try await $0.signInWithPasskey() }),
            ("a new passkey", "/v1/sessions/webauthn/signup/finish", { try await $0.signUpWithPasskey(name: "p") }),
            ("a provider", "/v1/sessions/provider", {
                try await $0.signInWithProvider(try await $0.authorizeWithProvider(.x)) }),
        ]
        for (name, path, signIn) in ways {
            GatedServer.reset()
            serveSheets(path)
            let sheet = Gate(), client = makeClient(sheet: sheet)
            let signingIn = Task { try await signIn(client) }
            await sheet.asked()
            try await client.signOut()
            sheet.open()
            do {
                try await signingIn.value
                XCTFail("\(name) signed in")
            } catch {
                XCTAssertTrue(
                    error is CancellationError || error as? AuthError == .providerSignInCancelled(.x), "\(name): \(error)")
            }
            XCTAssertEqual(GatedServer.sent(path), [], "\(name): nothing was asked of auth")
            await assertHolds(client, nil)
        }
    }

    // One called after the sign-out is kept, the sheet or the request
    // still open as the sign-out ends.
    func testAPasskeyBegunDuringTheSignOutIsKept() async throws {
        let ways: [(String, @Sendable (AuthClient) async throws -> Void)] = [
            ("/v1/sessions/webauthn", { try await $0.signInWithPasskey() }),
            ("/v1/sessions/webauthn/signup/finish", { try await $0.signUpWithPasskey(name: "p") }),
        ]
        for (path, signInWithPasskey) in ways {
            GatedServer.reset()
            serveSheets(path)
            let sheet = Gate(), client = makeClient(sheet: sheet)
            try await signIn(client, a, "A")
            let revoke = GatedServer.hold("/v1/sessions/revoke", 200, ["revoked_count": 1])
            let signingOut = Task { try await client.signOut() }
            await revoke.asked()
            let signingIn = Task { try await signInWithPasskey(client) }
            await sheet.asked()
            revoke.open()
            try await signingOut.value
            sheet.open()
            try await signingIn.value
            await assertHolds(client, b, refresh: "ref-B")
        }
    }

    // A sign-out once the passkey's request is sent: its late answer is
    // dropped and ended on the server.
    func testASignOutDropsAPasskeysLateAnswer() async throws {
        let ways: [(String, @Sendable (AuthClient) async throws -> Void)] = [
            ("/v1/sessions/webauthn", { try await $0.signInWithPasskey() }),
            ("/v1/sessions/webauthn/signup/finish", { try await $0.signUpWithPasskey(name: "p") }),
        ]
        for (path, signIn) in ways {
            GatedServer.reset()
            serveSheets(path)
            let late = GatedServer.hold(path, 200, session(b, "B"))
            let revoke = GatedServer.hold("/v1/sessions/revoke", 200, ["revoked_count": 1])
            let sheet = Gate(), client = makeClient(sheet: sheet)
            sheet.open()
            let signingIn = Task { try await signIn(client) }
            await late.asked()
            try await client.signOut()
            late.open()
            do {
                try await signingIn.value
                XCTFail("\(path) signed in")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(path): \(error)")
            }
            await revoke.asked()
            revoke.open()
            XCTAssertEqual(GatedServer.sent("/v1/sessions/revoke"), ["ref-B with acc-B"])
            await assertHolds(client, nil)
        }
    }

    // MARK: - Helpers

    private struct Sheets: AppleSignInDriver, PasskeyDriver, WebSignInDriver {
        let gate: Gate

        func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
            await gate.pass()
            return try await FakeAppleDriver().signIn(hashedNonce: hashedNonce)
        }

        func register(rpID: String, userID: Data, userName: String, challenge: Data) async throws -> PasskeyAttestationResult {
            await gate.pass()
            return try await FakePasskeyDriver().register(
                rpID: rpID, userID: userID, userName: userName, challenge: challenge)
        }

        func assert(rpID: String, challenge: Data, allowCredentials: [Data]) async throws -> PasskeyAssertionResult {
            await gate.pass()
            return try await FakePasskeyDriver().assert(
                rpID: rpID, challenge: challenge, allowCredentials: allowCredentials)
        }

        func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
            await gate.pass()
            return URL(string: "divelab://sign-in?gk_ticket=t&gk_provider=x")!
        }
    }

    private func makeClient(
        clock: TestClock = TestClock(), sheet: Gate = Gate(), shared: KeychainStorage? = nil
    ) -> AuthClient {
        var config = AuthConfig(
            baseURL: URL(string: "https://auth.test")!, webAuthnRPID: "example.com",
            keychainService: service, signInReturnURL: URL(string: "divelab://sign-in"))
        config.projectID = shared == nil ? nil : TokenClaims.defaultProject
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [GatedServer.self]
        let sheets = Sheets(gate: sheet)
        return AuthClient(
            config: config, urlSession: URLSession(configuration: session), appleDriver: sheets,
            passkeyDriver: sheets, webDriver: sheets,
            keychain: KeychainStorage(service: service, accessGroup: nil), sharedKeychain: shared,
            clock: { clock.now() })
    }

    private func pair(_ name: String) -> [String: Any] {
        ["access_token": "acc-\(name)", "refresh_token": "ref-\(name)", "expires_in": 900]
    }

    private func session(_ who: UUID, _ name: String) -> [String: Any] {
        pair(name).merging(["principal_id": who.uuidString, "factor_id": who.uuidString]) { $1 }
    }

    private func signIn(_ client: AuthClient, _ who: UUID, _ name: String) async throws {
        GatedServer.answer("/v1/sessions/password", 200, session(who, name))
        try await client.signInWithPassword(email: "a@b.co", password: "p")
    }

    private func serveSheets(_ path: String) {
        GatedServer.answer("/v1/factors/webauthn/assertion/begin", 200, [
            "options": ["publicKey": ["challenge": "Y2hhbGxlbmdl", "allowCredentials": [String]()]], "challenge_id": "c",
        ])
        GatedServer.answer("/v1/sessions/webauthn/signup/begin", 200, [
            "options": ["publicKey": [
                "challenge": "Y2hhbGxlbmdl", "user": ["id": "dXNlci1pZA", "name": "E", "displayName": "E"],
            ]],
        ])
        GatedServer.answer("/v1/sign_in_providers/x/start", 200, ["authorize_url": "https://p.test/", "expires_in": 600])
        GatedServer.answer(path, 200, session(b, "B"))
    }

    // assertHolds: who is signed in, as published and as stored.
    private func assertHolds(
        _ client: AuthClient, _ who: UUID?, refresh: String? = nil, line: UInt = #line
    ) async {
        let shown = await MainActor.run { client.session?.principalID }
        let stored = await TokenStore(keychain: KeychainStorage(service: service, accessGroup: nil)).load()
        XCTAssertEqual(shown, who, "published", line: line)
        XCTAssertEqual(stored?.principalID, who, "stored", line: line)
        XCTAssertEqual(stored?.refreshToken, refresh, line: line)
    }
}

// Gate is passed once it is open, and says when someone stands at it.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false, isAsked = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var asking: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        await withCheckedContinuation { continuation in
            let (go, heard): (Bool, [CheckedContinuation<Void, Never>]) = lock.withLock {
                isAsked = true
                defer { asking = [] }
                if !isOpen { waiting.append(continuation) }
                return (isOpen, asking)
            }
            heard.forEach { $0.resume() }
            if go { continuation.resume() }
        }
    }

    func asked() async {
        await withCheckedContinuation { continuation in
            let already = lock.withLock {
                if !isAsked { asking.append(continuation) }
                return isAsked
            }
            if already { continuation.resume() }
        }
    }

    func open() {
        let go = lock.withLock {
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        go.forEach { $0.resume() }
    }
}

// GatedServer answers by path; an answer can be held behind a gate
// while others go through.
final class GatedServer: URLProtocol, @unchecked Sendable {
    private struct Answer {
        let status: Int, body: Data, gate: Gate?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var log: [(path: String, what: String)] = []

    static func reset() {
        lock.withLock { answers = [:]; log = [] }
    }

    static func answer(_ path: String, _ status: Int, _ body: [String: Any], gate: Gate? = nil) {
        let data = try! JSONSerialization.data(withJSONObject: body)
        lock.withLock { answers[path] = Answer(status: status, body: data, gate: gate) }
    }

    static func hold(_ path: String, _ status: Int, _ body: [String: Any]) -> Gate {
        let gate = Gate()
        answer(path, status, body, gate: gate)
        return gate
    }

    // sent is what came to `path`: the refresh token in the body, with
    // the access token beside it.
    static func sent(_ path: String) -> [String] {
        lock.withLock { log.filter { $0.path == path }.map(\.what) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        let path = request.url?.path ?? ""
        let answer = GatedServer.lock.withLock {
            GatedServer.log.append((path, "\(body?["refresh_token"] ?? "-") with \(bearer ?? "nobody")"))
            return GatedServer.answers[path] ?? Answer(status: 500, body: Data(), gate: nil)
        }
        Task {
            await answer.gate?.pass()
            let type = answer.status < 300 ? "application/json" : "application/problem+json"
            client?.urlProtocol(self, didReceive: HTTPURLResponse(
                url: request.url!, statusCode: answer.status, httpVersion: nil,
                headerFields: ["Content-Type": type])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: answer.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
