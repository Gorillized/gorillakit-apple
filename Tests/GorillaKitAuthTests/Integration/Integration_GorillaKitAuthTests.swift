// The harness is a process started from the test: a Mac only.
#if os(macOS)
import Foundation
import XCTest
@testable import GorillaKitAuth

// Integration test for the GorillaKitAuth SDK against a real
// gkit-auth + Postgres + middleware-loop running in-process via the
// Go testenv harness (src/auth/sdk/apple/integration/testenv).
//
// Skipped when TESTENV_BIN is unset (e.g., on CI runners without
// Docker) or when the harness fails to bring up. The Makefile target
// `swift-auth-integration` builds the harness and exports its path.
//
// Test prefix `Integration_` is matched by `swift test --filter
// Integration` and excluded by `swift test --skip Integration`.
final class Integration_GorillaKitAuthTests: XCTestCase {
    private var harness: IntegrationHarness?
    private var keychainService: String!

    override func setUp() async throws {
        guard let binPath = ProcessInfo.processInfo.environment["TESTENV_BIN"], !binPath.isEmpty else {
            throw XCTSkip("TESTENV_BIN unset; run via `make swift-auth-integration`")
        }
        keychainService = uniqueKeychainService()
        do {
            harness = try IntegrationHarness.start(binaryPath: binPath)
        } catch {
            throw XCTSkip("testenv bring-up failed: \(error)")
        }
    }

    override func tearDown() async throws {
        harness?.shutdown()
        harness = nil
        // Unset when setUp skipped the test before making it.
        guard let keychainService else { return }
        let storage = KeychainStorage(service: keychainService, accessGroup: nil)
        try? storage.deleteAll()
    }

    func testSignInRefreshAndProtectedEndpointLoop() async throws {
        guard let harness else {
            XCTFail("harness not initialised")
            return
        }
        let appleSub = "001234.\(UUID().uuidString)"
        let driver = MintingAppleDriver(
            mintURL: harness.bringUp.identityMintURL,
            sub: appleSub,
            email: "alice@example.test"
        )
        let baseURL = URL(string: harness.bringUp.baseURL)!
        let session = URLSession(configuration: AuthClient.makeDefaultConfiguration())
        let config = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        let keychain = KeychainStorage(service: config.keychainService, accessGroup: nil)
        let client = AuthClient(
            config: config,
            urlSession: session,
            appleDriver: driver,
            keychain: keychain,
            clock: { Date() }
        )

        // Sign in: gkit-auth verifies the (synthetic) Apple identity
        // token against the fake JWKS and issues an access + refresh
        // token.
        try await client.signInWithApple()
        let s = await MainActor.run { client.session }
        XCTAssertNotNil(s)

        // Use the access token against the middleware-protected
        // endpoint. The middleware reads gkit-auth's JWKS and verifies
        // the RS256 token — closing the loop end-to-end.
        let token = try await client.getToken()
        let protectedURL = URL(string: harness.bringUp.protectedURL)!
        var req = URLRequest(url: protectedURL)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as? HTTPURLResponse
        XCTAssertEqual(http?.statusCode, 200, "middleware rejected gkit-auth-issued token: \(String(data: data, encoding: .utf8) ?? "?")")

        // Sign out: revoke server-side and clear keychain.
        try await client.signOut()
        let s2 = await MainActor.run { client.session }
        XCTAssertNil(s2)
    }
}

// IntegrationHarness wraps the testenv binary as a child process,
// parses its single-line bring-up JSON, and tears it down on
// `shutdown()` by closing stdin (the harness blocks on stdin EOF).
final class IntegrationHarness {
    let process: Process
    let bringUp: BringUp
    let stdinPipe: Pipe

    private init(process: Process, bringUp: BringUp, stdinPipe: Pipe) {
        self.process = process
        self.bringUp = bringUp
        self.stdinPipe = stdinPipe
    }

    struct BringUp: Decodable {
        let baseURL: String
        let protectedURL: String
        let identityMintURL: String
        let appleAudience: String
    }

    static func start(binaryPath: String) throws -> IntegrationHarness {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        let stdoutPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardInput = stdinPipe
        process.standardError = FileHandle.standardError
        try process.run()

        // Read the first line of stdout — the bring-up JSON.
        let line = try readLine(from: stdoutPipe.fileHandleForReading, timeout: 90)
        let bringUp = try JSONDecoder().decode(BringUp.self, from: line)
        return IntegrationHarness(process: process, bringUp: bringUp, stdinPipe: stdinPipe)
    }

    func shutdown() {
        try? stdinPipe.fileHandleForWriting.close()
        // Give the harness up to 20s to drain Postgres + caddy + auth.
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        }
    }

    static func readLine(from handle: FileHandle, timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        var accumulated = Data()
        while Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty {
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            accumulated.append(chunk)
            if let newlineIdx = accumulated.firstIndex(of: 0x0A) {
                return accumulated.prefix(upTo: newlineIdx)
            }
        }
        throw NSError(domain: "Integration_GorillaKitAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "timed out waiting for testenv bring-up line"])
    }
}

// MintingAppleDriver POSTs the SDK's hashedNonce to the testenv's
// `/mint` endpoint to obtain a synthetic Apple identity token signed by
// the fake JWKS. The driver's `signIn` is what gkit-auth would receive
// from the real Apple Sign In flow — except the JWKS is ours.
final class MintingAppleDriver: AppleSignInDriver, @unchecked Sendable {
    let mintURL: String
    let sub: String
    let email: String?

    init(mintURL: String, sub: String, email: String?) {
        self.mintURL = mintURL
        self.sub = sub
        self.email = email
    }

    func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
        var req = URLRequest(url: URL(string: mintURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "hashedNonce": hashedNonce,
            "sub": sub,
            "email": email ?? ""
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "MintingAppleDriver", code: 1, userInfo: [NSLocalizedDescriptionKey: "mint failed"])
        }
        let resp = try JSONDecoder().decode([String: String].self, from: data)
        guard let identityToken = resp["identityToken"] else {
            throw NSError(domain: "MintingAppleDriver", code: 2, userInfo: [NSLocalizedDescriptionKey: "missing identityToken"])
        }
        return AppleIdentityResult(
            identityToken: identityToken,
            hashedNonce: hashedNonce,
            user: sub,
            email: email
        )
    }
}
#endif
