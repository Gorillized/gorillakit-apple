import XCTest
@testable import GorillaKitSurvey

final class FlushPumpTests: XCTestCase {
    override func tearDown() async throws {
        URLProtocolStub.clear()
    }

    // 4. NWPathMonitor flush — enqueue 3 offline; emit synthetic
    //    `.satisfied` (we drive `pump.trigger()` directly because the
    //    NWPathMonitor wiring lives in FlushTriggerSources, not the
    //    pump itself); assert all 3 POSTed.
    func testNetworkSatisfiedTriggersFlush() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot, queueRoot: queueRoot)

        // Enqueue 3 directly (skip the in-line forceFlush from submit).
        let queue = ResponseQueue(rootDir: queueRoot)
        for _ in 0..<3 {
            try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        }
        XCTAssertEqual(URLProtocolStub.requests.count, 0,
                       "no network calls until pump fires")

        await client.triggerPump()
        XCTAssertEqual(URLProtocolStub.requests.count, 3,
                       "satisfied trigger must drain all 3 queued entries")
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0)
    }

    // 5. Foreground flush + debounce — 3 synthetic triggers within
    //    30s run the pump exactly once; advance test clock 31s, fire
    //    again, second run lands.
    func testTriggerDebounce() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let clock = TestClock()
        let client = makeClient(
            session: makeSession(),
            cacheRoot: cacheRoot,
            queueRoot: queueRoot,
            clock: clock,
            debounceInterval: 30
        )

        let queue = ResponseQueue(rootDir: queueRoot)
        // First batch of 1 entry to detect the first flush.
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.triggerPump()
        XCTAssertEqual(URLProtocolStub.requests.count, 1)

        // 2 more triggers within 30s — debounced, no requests.
        clock.advance(by: 5)
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.triggerPump()
        clock.advance(by: 10)
        await client.triggerPump()
        XCTAssertEqual(URLProtocolStub.requests.count, 1,
                       "triggers within debounce window must NOT run the pump")

        // Advance past the debounce window.
        clock.advance(by: 16) // total 31s elapsed since first attempt
        await client.triggerPump()
        XCTAssertEqual(URLProtocolStub.requests.count, 2,
                       "trigger past debounce window must run the pump again")
    }

    // 6. Captive-portal abort — enqueue 5; stub returns transport
    //    error on every POST; pump's first POST fails after B's
    //    5-retry give-up → batch aborts; zero further POST attempts;
    //    all 5 still in queue.
    func testCaptivePortalAbortsBatch() async throws {
        URLProtocolStub.reset { _ in
            .transportError(URLError(.notConnectedToInternet))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let client = makeClient(
            session: makeSession(),
            cacheRoot: cacheRoot,
            queueRoot: queueRoot,
            retryPolicy: RetryPolicy(baseDelay: 0.001, factor: 1.0, maxDelay: 0.001, maxAttempts: 5)
        )

        let queue = ResponseQueue(rootDir: queueRoot)
        for _ in 0..<5 {
            try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        }
        await client.flush()

        XCTAssertEqual(URLProtocolStub.requests.count, 5,
                       "only the first entry attempted; 5 retries on it, batch then aborts")
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 5,
                       "all 5 entries remain queued for the next NWPath transition")
    }

    // 7. Idempotency-key replay — drop 1 offline entry to disk,
    //    instantiate a fresh client (simulated process restart),
    //    flush, assert the persisted key is reused on retry.
    func testPersistedKeyReusedAcrossRestart() async throws {
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let originalKey = UUID()

        // Drop offline.
        do {
            let queue = ResponseQueue(rootDir: queueRoot)
            try await queue.enqueue(response: sampleResponse(), idempotencyKey: originalKey)
        }

        // Stub returns 201, but we're asserting on the request header.
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }

        // Fresh client (simulated process restart).
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot, queueRoot: queueRoot)
        await client.flush()

        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        let key = URLProtocolStub.requests.first?.value(forHTTPHeaderField: "Idempotency-Key")
        XCTAssertEqual(key, originalKey.uuidString,
                       "replay across simulated restart must reuse the persisted idempotency key")
    }

    // 8. `E_SURVEY_RESPONSE_DUPLICATE` as success — stub 409 with
    //    that code; entry removed.
    func testResponseDuplicate409Drops() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 409,
                            headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_SURVEY_RESPONSE_DUPLICATE\"}".utf8)))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot, queueRoot: queueRoot)
        let queue = ResponseQueue(rootDir: queueRoot)
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.flush()
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0, "E_SURVEY_RESPONSE_DUPLICATE must drop the entry")
    }

    // 9. `E_IDEMPOTENCY_CONFLICT` drops + logs.
    func testIdempotencyConflict409Drops() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 409,
                            headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_IDEMPOTENCY_CONFLICT\"}".utf8)))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot, queueRoot: queueRoot)
        let queue = ResponseQueue(rootDir: queueRoot)
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.flush()
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0, "E_IDEMPOTENCY_CONFLICT must drop the entry")
        XCTAssertEqual(URLProtocolStub.requests.count, 1,
                       "must not retry on idempotency conflict")
    }

    // `flush()` ignores the debounce — even after a recent trigger,
    // a manual flush must still run.
    func testFlushIgnoresDebounce() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        let clock = TestClock()
        let client = makeClient(
            session: makeSession(),
            cacheRoot: cacheRoot,
            queueRoot: queueRoot,
            clock: clock,
            debounceInterval: 30
        )

        let queue = ResponseQueue(rootDir: queueRoot)
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.triggerPump()
        XCTAssertEqual(URLProtocolStub.requests.count, 1)

        // Within debounce window — manual flush runs anyway.
        try await queue.enqueue(response: sampleResponse(), idempotencyKey: UUID())
        await client.flush()
        XCTAssertEqual(URLProtocolStub.requests.count, 2,
                       "manual flush must bypass debounce")
    }
}
