import XCTest
@testable import GorillaKitAuth

// Stampede serialisation: N concurrent getToken() callers within the
// refresh window must produce exactly one /v1/sessions/refresh call.
//
// The dispatcher records every observed request path and synchronises
// the in-flight refresh with a CountDownLatch so all N callers are
// guaranteed to be parked on the same Task before the dispatcher
// returns the response.
final class RefreshStampedeTests: XCTestCase {
    private var keychainService: String!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        let s = KeychainStorage(service: keychainService, accessGroup: nil)
        try? s.deleteAll()
        URLProtocolStub.clear()
    }

    func testConcurrentGetTokenCallsCoalesceToOneRefresh() async throws {
        let baseURL = URL(string: "https://auth.test")!
        let principalID = UUID()
        let signInResp = PostSessionAppleResponse(
            accessToken: "access-old",
            expiresIn: 10,    // <60s leeway
            principalId: principalID,
            refreshToken: "refresh-old"
        )
        let refreshResp = PostSessionRefreshResponse(
            accessToken: "access-new",
            expiresIn: 900,
            refreshToken: "refresh-new"
        )
        let refreshCalls = AtomicInt()

        URLProtocolStub.reset { request in
            let path = request.url?.path ?? ""
            if path == "/v1/sessions/apple" {
                return .init(statusCode: 200, data: encodeJSON(signInResp))
            }
            if path == "/v1/sessions/refresh" {
                refreshCalls.increment()
                // Sleep briefly so racing callers all park on the same
                // in-flight Task before the response lands.
                Thread.sleep(forTimeInterval: 0.05)
                return .init(statusCode: 200, data: encodeJSON(refreshResp))
            }
            return .init(statusCode: 500, data: Data())
        }
        let session = URLProtocolStub.makeSession()
        let config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        let keychain = KeychainStorage(service: keychainService, accessGroup: nil)
        let driver = FakeAppleDriver()
        let client = AuthClient(
            config: config,
            urlSession: session,
            appleDriver: driver,
            keychain: keychain,
            clock: { Date() }
        )
        try await client.signInWithApple()

        // Fire 16 concurrent getToken() callers.
        let n = 16
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<n {
                group.addTask {
                    try await client.getToken()
                }
            }
            var tokens: [String] = []
            for try await t in group {
                tokens.append(t)
            }
            XCTAssertEqual(tokens.count, n)
            XCTAssertTrue(tokens.allSatisfy { $0 == "access-new" })
        }
        XCTAssertEqual(refreshCalls.value, 1, "expected exactly one /v1/sessions/refresh call under N concurrent getToken callers; got \(refreshCalls.value)")
    }
}
