import Foundation
import XCTest
@testable import GorillaKitSurvey

final class DefaultSurveySubmitterTests: XCTestCase {

    private struct TestAnswers: Encodable, Sendable {
        var q1: String?
        private enum CodingKeys: String, CodingKey { case q1 = "q1_onenote_compatibility" }
    }

    private struct TestMetadata: Encodable, Sendable {
        var appVersion: String?
        var locale: String?
        private enum CodingKeys: String, CodingKey {
            case appVersion = "app_version"
            case locale
        }
    }

    private typealias Submitter = DefaultSurveySubmitter<TestAnswers, TestMetadata>

    private static let validProjectID = "0411d5d5-b350-4c73-8ec3-0de97317a0ed"
    private static let validDefinitionID = "84a5848f-7115-493b-95e7-52f0dd613342"

    private func makeSubmitter(
        projectID: String = validProjectID,
        definitionID: String = validDefinitionID
    ) -> Submitter {
        // why: SurveyClient is constructed but never reached by the
        // throw-branch tests — they all fail before client.submit fires.
        let client = SurveyClient(baseURL: URL(string: "https://example.invalid/")!)
        return Submitter(
            client: client,
            projectID: projectID,
            apiKey: "test-api-key",
            definitionID: definitionID,
            definitionVersion: 1
        )
    }

    // MARK: - Validation branches (submit())

    func testSubmit_throwsFatalOnInvalidProjectID() async {
        let submitter = makeSubmitter(projectID: "not-a-uuid")
        do {
            try await submitter.submit(
                answers: TestAnswers(),
                metadata: TestMetadata(),
                respondentId: "device-1",
                idempotencyKey: "key-1"
            )
            XCTFail("expected fatal error for invalid project id")
        } catch SurveySubmitterError.fatal(let underlying) {
            XCTAssertEqual(underlying as? DefaultSurveySubmitterError, .invalidProjectID)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testSubmit_throwsFatalOnInvalidDefinitionID() async {
        let submitter = makeSubmitter(definitionID: "not-a-uuid")
        do {
            try await submitter.submit(
                answers: TestAnswers(),
                metadata: TestMetadata(),
                respondentId: "device-1",
                idempotencyKey: "key-2"
            )
            XCTFail("expected fatal error for invalid definition id")
        } catch SurveySubmitterError.fatal(let underlying) {
            XCTAssertEqual(underlying as? DefaultSurveySubmitterError, .invalidDefinitionID)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testSubmit_throwsValidationOnEmptyRespondentId() async {
        let submitter = makeSubmitter()
        do {
            try await submitter.submit(
                answers: TestAnswers(),
                metadata: TestMetadata(),
                respondentId: "",
                idempotencyKey: "key-3"
            )
            XCTFail("expected validation error for empty respondent id")
        } catch SurveySubmitterError.validation(let detail) {
            XCTAssertTrue(detail.contains("respondent_id"))
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    // MARK: - Happy-path encoding (buildSurveyResponse pure helper)

    func testBuildSurveyResponse_carriesAnswersAndMetadataAndNamespacedIdempotency() throws {
        let response = try Submitter.buildSurveyResponse(
            answers: TestAnswers(q1: "yes"),
            metadata: TestMetadata(appVersion: "5.0.0", locale: "en_US"),
            respondentId: "device-test",
            idempotencyKey: "11111111-2222-3333-4444-555555555555",
            projectID: Self.validProjectID,
            definitionID: Self.validDefinitionID,
            definitionVersion: 1
        )

        XCTAssertEqual(response.projectId, UUID(uuidString: Self.validProjectID))
        XCTAssertEqual(response.definitionId, UUID(uuidString: Self.validDefinitionID))
        XCTAssertEqual(response.respondentId, "device-test")
        XCTAssertEqual(response.version, 1)

        XCTAssertEqual(response.answers["q1_onenote_compatibility"], .string("yes"))

        let ctx = response.clientContext
        XCTAssertNotNil(ctx)
        XCTAssertEqual(ctx?["app_version"], .string("5.0.0"))
        XCTAssertEqual(ctx?["locale"], .string("en_US"))
        XCTAssertEqual(
            ctx?[kDefaultSurveySubmitterIdempotencyKeyField],
            .string("11111111-2222-3333-4444-555555555555"),
            "caller-supplied idempotency key must land under the namespaced gkit_ prefix"
        )
        XCTAssertNil(
            ctx?["idempotency_key"],
            "must not pollute the un-namespaced `idempotency_key` slot"
        )
    }

    func testBuildSurveyResponse_sdkKeyOverridesConsumerCollision() throws {
        // why: pin the contract that the SDK-stamped key wins if a
        // consumer's metadata accidentally encodes the namespaced
        // field. Documents the precedence; consumers should not use
        // the `gkit_` prefix on their own schemas.
        struct CollidingMetadata: Encodable, Sendable {
            var gkit_idempotency_key: String
        }
        let response = try DefaultSurveySubmitter<TestAnswers, CollidingMetadata>.buildSurveyResponse(
            answers: TestAnswers(),
            metadata: CollidingMetadata(gkit_idempotency_key: "consumer-supplied"),
            respondentId: "device-test",
            idempotencyKey: "sdk-supplied",
            projectID: Self.validProjectID,
            definitionID: Self.validDefinitionID,
            definitionVersion: 1
        )
        XCTAssertEqual(response.clientContext?[kDefaultSurveySubmitterIdempotencyKeyField], .string("sdk-supplied"))
    }

    // MARK: - pendingCount probe → .retriable (integration)

    /// why: the entire point of the post-submit pendingCount delta is
    /// to surface "the queue didn't drain" so the retry pump can make
    /// progress. This drives a real `SurveyClient` against a stub that
    /// returns 5xx until the per-entry retry budget burns out — the
    /// entry stays in the queue, our probe sees count_after > count_before,
    /// and we expect `.retriable`.
    func testSubmit_throwsRetriable_whenQueueDoesNotDrain() async throws {
        let stubSessionAndDispatch = makeStubSession5xx()
        defer { URLProtocolStub.clear() }

        let queueRoot = makeTempDir()
        let cacheRoot = makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: queueRoot)
            try? FileManager.default.removeItem(at: cacheRoot)
        }
        let client = makeClient(
            session: stubSessionAndDispatch.session,
            cacheRoot: cacheRoot,
            queueRoot: queueRoot,
            retryPolicy: RetryPolicy(
                baseDelay: 0.001,
                factor: 1,
                maxDelay: 0.001,
                maxAttempts: 2
            ),
            sleeper: ImmediateSleeper()
        )
        let submitter = DefaultSurveySubmitter<TestAnswers, TestMetadata>(
            client: client,
            projectID: Self.validProjectID,
            apiKey: "test-api-key",
            definitionID: Self.validDefinitionID,
            definitionVersion: 1
        )

        do {
            try await submitter.submit(
                answers: TestAnswers(q1: "yes"),
                metadata: TestMetadata(appVersion: "5.0.0"),
                respondentId: "device-test",
                idempotencyKey: "11111111-2222-3333-4444-555555555555"
            )
            XCTFail("expected .retriable when the queue can't drain")
        } catch SurveySubmitterError.retriable(let underlying) {
            guard let sdkError = underlying as? DefaultSurveySubmitterError,
                  case .queueDidNotDrain(let remaining) = sdkError else {
                XCTFail("expected .queueDidNotDrain underlying, got \(underlying)")
                return
            }
            XCTAssertGreaterThan(remaining, 0, "remaining count should reflect at least our undrained entry")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    private struct StubSetup {
        let session: URLSession
    }

    private func makeStubSession5xx() -> StubSetup {
        let session = makeSession()
        URLProtocolStub.reset { request in
            // Any POST /v1/responses returns 503 — guarantees the
            // submission entry stays in the durable queue past the
            // RetryPolicy's bounded retry loop.
            if request.url?.path.hasSuffix("/v1/responses") == true {
                return .response(.init(status: 503))
            }
            return .response(.init(status: 200))
        }
        return StubSetup(session: session)
    }

    // MARK: - Encoder round-trip

    func testEncodeToAnyCodable_preservesKeys() throws {
        let answers = TestAnswers(q1: "yes")
        let encoded = try Submitter.encodeToAnyCodable(answers)
        let data = try JSONEncoder().encode(encoded)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            XCTFail("expected dict")
            return
        }
        XCTAssertEqual(json["q1_onenote_compatibility"] as? String, "yes")
    }
}
