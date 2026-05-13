import Foundation
import XCTest
@testable import GorillaKitSurvey

final class PendingSubmissionStoreTests: XCTestCase {

    private struct TestAnswers: Codable, Sendable, Equatable {
        var q1: String?
    }

    private struct TestMetadata: Codable, Sendable, Equatable {
        var appVersion: String?
    }

    private typealias Store = PendingSubmissionStore<TestAnswers, TestMetadata>

    private func makeStore() -> (Store, UserDefaults, String) {
        let suite = "PendingSubmissionStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (Store(defaults: defaults), defaults, suite)
    }

    private func samplePayload(attemptCount: Int = 1) -> Store.Payload {
        Store.Payload(
            answers: TestAnswers(q1: "no"),
            metadata: TestMetadata(appVersion: "5.0.0"),
            respondentId: "device-1",
            idempotencyKey: "11111111-2222-3333-4444-555555555555",
            attemptCount: attemptCount
        )
    }

    func testRoundTrip() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let payload = samplePayload()
        store.save(payload)
        XCTAssertEqual(store.load(), payload)

        store.clear()
        XCTAssertNil(store.load())
    }

    func testStoreDoesNotAutoClearAtCap() {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let payload = samplePayload(attemptCount: Store.maxAttempts)
        store.save(payload)
        let loaded = store.load()
        XCTAssertEqual(loaded?.attemptCount, Store.maxAttempts)
    }

    // MARK: - retry(using:)

    private struct SuccessSubmitter: SurveySubmitter {
        typealias Answers = TestAnswers
        typealias Metadata = TestMetadata
        func submit(answers: TestAnswers, metadata: TestMetadata, respondentId: String, idempotencyKey: String) async throws {}
    }

    private struct ThrowingSubmitter: SurveySubmitter {
        typealias Answers = TestAnswers
        typealias Metadata = TestMetadata
        let error: SurveySubmitterError
        func submit(answers: TestAnswers, metadata: TestMetadata, respondentId: String, idempotencyKey: String) async throws {
            throw error
        }
    }

    private struct FailingSubmitter: SurveySubmitter {
        typealias Answers = TestAnswers
        typealias Metadata = TestMetadata
        func submit(answers: TestAnswers, metadata: TestMetadata, respondentId: String, idempotencyKey: String) async throws {
            XCTFail("submit should not run when no payload is pending")
        }
    }

    func testRetry_clearsPending_onSuccess() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 1))
        await store.retry(using: SuccessSubmitter())
        XCTAssertNil(store.load())
    }

    func testRetry_clearsPending_onValidationError() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 1))
        await store.retry(using: ThrowingSubmitter(error: .validation(detail: "bad")))
        XCTAssertNil(store.load())
    }

    func testRetry_clearsPending_onDuplicateError() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 1))
        await store.retry(using: ThrowingSubmitter(error: .duplicate))
        XCTAssertNil(store.load())
    }

    func testRetry_clearsPending_onFatalError() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 1))
        // why: .fatal covers terminal conditions (invalid UUIDs, auth
        // token invalid). Retrying just burns the attempt cap on a
        // payload that will never succeed — clear immediately.
        await store.retry(using: ThrowingSubmitter(
            error: .fatal(underlying: URLError(.userAuthenticationRequired))
        ))
        XCTAssertNil(store.load(), ".fatal must clear, not bump")
    }

    func testRetry_keepsPending_andIncrementsAttempt_onRetriable() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 2))
        await store.retry(using: ThrowingSubmitter(
            error: .retriable(underlying: URLError(.networkConnectionLost))
        ))
        XCTAssertEqual(store.load()?.attemptCount, 3)
    }

    func testRetry_keepsPending_andIncrementsAttempt_onRateLimited() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 2))
        await store.retry(using: ThrowingSubmitter(error: .rateLimited(retryAfter: 1.0)))
        XCTAssertEqual(store.load()?.attemptCount, 3)
    }

    func testRetry_clearsPending_whenAttemptCountAtCap() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: Store.maxAttempts))
        await store.retry(using: ThrowingSubmitter(
            error: .retriable(underlying: URLError(.networkConnectionLost))
        ))
        XCTAssertNil(store.load(), "payload should be cleared once attemptCount exceeds maxAttempts")
    }

    func testRetry_isNoOp_whenNoPayload() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        await store.retry(using: FailingSubmitter())
        XCTAssertNil(store.load())
    }

    // MARK: - RetryGate serialization

    /// Slow-submit submitter: each `submit` sleeps briefly before
    /// throwing `.retriable`, opening a race window the gate must
    /// close. Also counts invocations so the test can confirm both
    /// retries actually fired.
    private actor SerializationProbeSubmitter: SurveySubmitter {
        typealias Answers = TestAnswers
        typealias Metadata = TestMetadata
        private(set) var calls = 0

        nonisolated func submit(
            answers: TestAnswers,
            metadata: TestMetadata,
            respondentId: String,
            idempotencyKey: String
        ) async throws {
            await record()
            try await Task.sleep(for: .milliseconds(40))
            throw SurveySubmitterError.retriable(underlying: URLError(.networkConnectionLost))
        }

        private func record() { calls += 1 }
        func callCount() -> Int { calls }
    }

    /// why: two concurrent `retry(using:)` calls must NOT both load
    /// `attemptCount = 1` and both bump to 2 (final state = 2).
    /// `RetryGate` serializes them, so the second invocation observes
    /// the first's saved attempt count and bumps from 2 → 3
    /// (final state = 3). This test would also catch a regression that
    /// silently removes the gate.
    func testRetry_serializesConcurrentCalls() async {
        let (store, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        store.save(samplePayload(attemptCount: 1))

        let submitter = SerializationProbeSubmitter()
        async let r1: Void = store.retry(using: submitter)
        async let r2: Void = store.retry(using: submitter)
        _ = await (r1, r2)

        let calls = await submitter.callCount()
        XCTAssertEqual(calls, 2, "both retries should fire the submitter exactly once each")
        XCTAssertEqual(
            store.load()?.attemptCount,
            3,
            "serialized retries bump 1 → 2 → 3; a racy implementation would land at 2"
        )
    }
}
