import XCTest
@testable import GorillaKitSurvey

final class SurveyClientSubmitTests: XCTestCase {
    override func tearDown() async throws {
        URLProtocolStub.clear()
    }

    func testHappyPathSucceedsOnFirstAttempt() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await client.submit(response: sampleResponse())
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        XCTAssertNotNil(URLProtocolStub.requests[0].value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testSendsTheProjectKeyWhenGiven() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let keyed = makeClient(apiKey: "gk_pub_test", session: makeSession(), cacheRoot: makeTempDir())
        await keyed.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        XCTAssertEqual(URLProtocolStub.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer gk_pub_test")

        URLProtocolStub.reset { _ in
            .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let bare = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await bare.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        XCTAssertNil(URLProtocolStub.requests[0].value(forHTTPHeaderField: "Authorization"))
    }

    func testRetriesOn5xxThenSucceeds() async throws {
        var callCount = 0
        URLProtocolStub.reset { _ in
            callCount += 1
            if callCount == 1 {
                return .response(.init(status: 503, body: Data()))
            }
            return .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await client.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 2)
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0)
    }

    func testHonorsRetryAfter() async throws {
        var callCount = 0
        URLProtocolStub.reset { _ in
            callCount += 1
            if callCount == 1 {
                return .response(.init(status: 429, headers: ["Retry-After": "0.05"], body: Data()))
            }
            return .response(.init(status: 201, body: Data("{}".utf8)))
        }
        let recorder = RecordingSleeper()
        let client = makeClient(
            session: makeSession(),
            cacheRoot: makeTempDir(),
            sleeper: recorder
        )
        await client.submit(response: sampleResponse())
        let calls = await recorder.snapshot()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0], 0.05, accuracy: 1e-6,
                       "SDK must sleep for the Retry-After delta-seconds value")
    }

    func testGivesUpAfterMaxAttempts() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 503, body: Data()))
        }
        let client = makeClient(
            session: makeSession(),
            cacheRoot: makeTempDir(),
            retryPolicy: RetryPolicy(baseDelay: 0.001, factor: 1.0, maxDelay: 0.001, maxAttempts: 5)
        )
        await client.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 5,
                       "5 consecutive 5xx must produce exactly 5 attempts")
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 1, "give-up must leave the entry in the pending map")
    }

    func testSameIdempotencyKeyAcrossRetries() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 503, body: Data()))
        }
        let client = makeClient(
            session: makeSession(),
            cacheRoot: makeTempDir(),
            retryPolicy: RetryPolicy(baseDelay: 0.001, factor: 1.0, maxDelay: 0.001, maxAttempts: 5)
        )
        await client.submit(response: sampleResponse())
        let keys = URLProtocolStub.requests.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 5)
        XCTAssertEqual(Set(keys).count, 1, "all retries of one logical submission must share an idempotency key")
    }

    func testIdempotencyConflictDropsAndDoesNotRetry() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 409,
                            headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_IDEMPOTENCY_CONFLICT\"}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await client.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 1, "idempotency conflict must NOT retry")
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0, "idempotency conflict must drop from pending map")
    }

    func testResponseDuplicateTreatedAsSuccess() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 409,
                            headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_SURVEY_RESPONSE_DUPLICATE\"}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await client.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0, "duplicate-row 409 must be treated as success and removed from pending")
    }

    func testHardFail4xxNeverRetries() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 400,
                            headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_MALFORMED_REQUEST\"}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        await client.submit(response: sampleResponse())
        XCTAssertEqual(URLProtocolStub.requests.count, 1, "non-retriable 4xx must not retry")
        let pending = await client.pendingCount()
        XCTAssertEqual(pending, 0)
    }
}
