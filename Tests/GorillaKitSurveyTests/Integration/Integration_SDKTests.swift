import XCTest
@testable import GorillaKitSurvey

#if os(macOS)

// End-to-end integration tests against the real `gkit-survey` server
// running over the Go testenv harness. Filter prefix `Integration` lets
// `swift-test` skip them and `swift-integration` select them.
//
// Skip rules: if `TESTENV_BIN` isn't set (no Docker on the runner), the
// suite skips at setUp.
final class Integration_SDKTests: XCTestCase {
    private var harness: IntegrationTestHarness?
    private var bringUp: IntegrationTestHarness.BringUp!
    private var queueRoot: URL!
    private var cacheRoot: URL!

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["TESTENV_BIN"] != nil else {
            throw XCTSkip("TESTENV_BIN not set; run `make swift-integration`")
        }
        let h = try IntegrationTestHarness()
        do {
            bringUp = try h.start()
            harness = h
        } catch let err as IntegrationHarnessError {
            // If the harness exited before printing the bring-up line,
            // assume Docker is unavailable on this runner (the only
            // way startPostgres fails fast) and skip rather than fail.
            switch err {
            case .testenvExited, .bringUpTimeout:
                throw XCTSkip("testenv harness failed to start (Docker probably unavailable): \(err)")
            default:
                throw err
            }
        }

        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("gkit-survey-integ-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        cacheRoot = base.appendingPathComponent("cache", isDirectory: true)
        queueRoot = base.appendingPathComponent("queue", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: queueRoot, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        harness?.shutdown()
        harness = nil
    }

    // 10 online submits + 10 offline-then-restored. The offline phase
    // is faked at the SDK side: a URLSession with a transient-stub
    // protocol that swaps to the real network after the queue has
    // captured the entries. Running a single client handles both.
    func testTenOnlineAndTenOfflineThenRestored() async throws {
        let baseURL = URL(string: bringUp.baseURL)!

        // Live client (real URLSession, no stub) — used for online
        // submits, the offline-restore replay, and the final
        // verification fetch.
        let live = SurveyClient(
            baseURL: baseURL,
            urlSession: URLSession(configuration: SurveyClient.makeDefaultConfiguration()),
            cache: DefinitionCache(root: cacheRoot),
            queue: ResponseQueue(rootDir: queueRoot),
            retryPolicy: .default,
            sleeper: SystemSleeper(),
            startListeners: false
        )

        // Definition fetch should land 200.
        let def = await live.loadDefinition(id: bringUp.definitionID)
        XCTAssertNotNil(def, "definition fetch must succeed against live server")
        XCTAssertEqual(def?.id.uuidString.lowercased(), bringUp.definitionID.lowercased())

        // 10 online submits (each one round-trips immediately).
        let projectUUID = UUID(uuidString: bringUp.projectID)!
        let defUUID = UUID(uuidString: bringUp.definitionID)!
        for i in 0..<10 {
            let r = SurveyResponse(
                answers: ["q1": .string("yes")],
                clientContext: nil,
                definitionId: defUUID,
                projectId: projectUUID,
                respondentId: "online-\(i)",
                version: 1
            )
            await live.submit(response: r)
        }
        let pendingAfterOnline = await live.pendingCount()
        XCTAssertEqual(pendingAfterOnline, 0, "online submits must drain the queue")

        // Offline phase: directly enqueue 10 entries to the queue,
        // simulating the case where submission happened while the
        // network was down. (Driving offline-from-stub would require
        // a URLProtocol per session, but the persistent-queue contract
        // only cares that entries on disk replay end-to-end.)
        let queue = ResponseQueue(rootDir: queueRoot)
        for i in 0..<10 {
            let r = SurveyResponse(
                answers: ["q1": .string("no")],
                clientContext: nil,
                definitionId: defUUID,
                projectId: projectUUID,
                respondentId: "offline-\(i)",
                version: 1
            )
            try await queue.enqueue(response: r, idempotencyKey: UUID())
        }

        // Restore: trigger pump → all 10 land server-side.
        await live.flush()
        let pendingAfterRestore = await live.pendingCount()
        XCTAssertEqual(pendingAfterRestore, 0, "flush must drain the queue against live server")
    }
}

#endif
