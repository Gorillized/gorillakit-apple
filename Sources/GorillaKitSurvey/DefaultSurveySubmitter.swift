import Foundation
import os.log

private let logger = Logger(subsystem: SurveyClient.logSubsystem, category: "DefaultSurveySubmitter")

/// Key under which `DefaultSurveySubmitter` stamps the caller-supplied
/// idempotency key inside the wire `client_context` block. Namespaced
/// to avoid colliding with consumer-owned metadata fields.
public let kDefaultSurveySubmitterIdempotencyKeyField = "gkit_idempotency_key"

/// `SurveySubmitter` backed by `SurveyClient`.
///
/// Encodes the caller's typed `Answers` / `Metadata` to `[String: AnyCodable]`
/// via `JSONEncoder`, builds a `SurveyResponse`, and hands it to
/// `SurveyClient.submit` (which internally enqueues + force-flushes). It
/// then probes `client.pendingCount()` to decide whether the entry
/// actually drained — if anything is still queued, throws
/// `SurveySubmitterError.retriable`. That coarse observable is what
/// lets the retry pump make progress while `SurveyClient.submit/flush`
/// remain non-throwing.
///
/// Once the SDK exposes typed per-entry submit outcomes per
/// `gkit://help/recipes/submit-survey-response.md`, this wrapper will
/// map them precisely:
///
///   * 200 / 201 (idempotent replay)              → return success
///   * `E_SURVEY_RESPONSE_DUPLICATE`               → throw `.duplicate`
///   * `E_VALIDATION`                              → throw `.validation`
///   * `E_RATE_LIMITED`                            → throw `.rateLimited`
///   * `E_AUTH_TOKEN_INVALID`                     → throw `.fatal`
///   * Other `problem+json` with `retriable=true` → `.retriable`
///   * Anything else                               → `.fatal`
///
/// Until then, the pendingCount probe lets `.retriable` fire correctly;
/// finer-grained cases all collapse into `.retriable`. `.fatal` is
/// reached only for the synchronous up-front failures (invalid UUIDs,
/// encoder explosions).
///
/// LIMITATION — the pendingCount probe is queue-global, not per-entry.
/// It compares queue depth before vs. after `client.submit`; if the
/// post-submit depth is strictly greater, *some* entry remains and we
/// assume it's ours (the single-submitter case). Two failure modes a
/// per-entry seam in `SurveyClient` would fix:
///   1. **False negative (dangerous):** a stale entry from a prior
///      session draining concurrently with our submit makes
///      `countAfter == countBefore` even when our entry stayed queued.
///      `PendingSubmissionStore.retry` then `clear()`s a pending
///      payload that's still abandoned in the durable queue — the
///      user's answers are silently lost from the retry pump's POV
///      while the actual unsent entry slowly burns
///      `SurveyClient`'s own per-entry retry budget. Acceptable for
///      first-dogfood (Outline's single-submitter case + low expected
///      stale-entry rate) but the bound goes up with each consumer.
///   2. **False positive:** a second `SurveySubmitter` sharing the
///      same `SurveyClient` that submits during our probe window
///      inflates the delta and we report `.retriable` even though our
///      entry drained. Caller retries a payload that's already on
///      the wire; gkit-side body-level idempotency catches the common
///      case but the HTTP `Idempotency-Key` header is regenerated per
///      attempt (`SurveyClient.submitOnce`), so duplicate-detection
///      hinges on body matching, not the header.
/// TODO(survey-sdk): expose `SurveyClient.submitAndReportKey(response:) -> UUID`
/// + `SurveyClient.pendingCount(matching: UUID) -> Int` so this
/// adapter can probe per-entry instead of probing the queue depth
/// globally. Tracked alongside the typed-error follow-up.
///
/// Construction note: prefer the designated init that takes an
/// existing `SurveyClient`. The `init(baseURL:...)` convenience
/// constructs a fresh `SurveyClient` per submitter — two submitters
/// built that way independently pump the same default on-disk queue
/// root, which is wasteful at best and concurrency-racy at worst.
///
/// Generic-constraint note: this type requires `Encodable & Sendable`
/// on its generics, but `PendingSubmissionStore` (the offline-retry
/// peer) requires `Codable & Sendable & Equatable`. Consumers wiring
/// both together must satisfy the stricter store-side bound.
///
/// `apiKey` is the project bearer token. It is held here for the future
/// SDK auth seam; the current `SurveyClient` does not yet attach
/// `Authorization` headers, so the field is plumbed but unused.
public final class DefaultSurveySubmitter<
    Answers: Encodable & Sendable,
    Metadata: Encodable & Sendable
>: SurveySubmitter, @unchecked Sendable {

    private let client: SurveyClient
    private let projectID: String
    // TODO(survey-auth): wire `apiKey` into the request once SurveyClient
    // grows an Authorization-header seam.
    private let apiKey: String
    private let definitionID: String
    private let definitionVersion: Int

    public init(
        client: SurveyClient,
        projectID: String,
        apiKey: String,
        definitionID: String,
        definitionVersion: Int
    ) {
        self.client = client
        self.projectID = projectID
        self.apiKey = apiKey
        self.definitionID = definitionID
        self.definitionVersion = definitionVersion
    }

    public convenience init(
        baseURL: URL,
        projectID: String,
        apiKey: String,
        definitionID: String,
        definitionVersion: Int
    ) {
        self.init(
            client: SurveyClient(baseURL: baseURL),
            projectID: projectID,
            apiKey: apiKey,
            definitionID: definitionID,
            definitionVersion: definitionVersion
        )
    }

    public func submit(
        answers: Answers,
        metadata: Metadata,
        respondentId: String,
        idempotencyKey: String
    ) async throws {
        let response = try Self.buildSurveyResponse(
            answers: answers,
            metadata: metadata,
            respondentId: respondentId,
            idempotencyKey: idempotencyKey,
            projectID: projectID,
            definitionID: definitionID,
            definitionVersion: definitionVersion
        )

        // why: SurveyClient.submit already enqueues + force-flushes
        // internally, so a follow-up flush() would just kick an empty
        // queue. The before/after delta is the coarse observable that
        // tells us whether *some* new entry stayed queued — see the
        // LIMITATION block in the type docstring for the failure modes
        // this probe can't distinguish.
        let countBefore = await client.pendingCount()
        await client.submit(response: response)
        let countAfter = await client.pendingCount()
        if countAfter > countBefore {
            logger.notice("submit pendingCount delta=\(countAfter - countBefore, privacy: .public); raising .retriable")
            throw SurveySubmitterError.retriable(
                underlying: DefaultSurveySubmitterError.queueDidNotDrain(remaining: countAfter)
            )
        }
    }

    /// Pure builder: maps the typed inputs onto the wire-shape
    /// `SurveyResponse`. Extracted so the encoding contract can be
    /// tested without a live `SurveyClient`.
    static func buildSurveyResponse(
        answers: Answers,
        metadata: Metadata,
        respondentId: String,
        idempotencyKey: String,
        projectID: String,
        definitionID: String,
        definitionVersion: Int
    ) throws -> SurveyResponse {
        guard let projectUUID = UUID(uuidString: projectID) else {
            logger.error("project id is not a valid UUID")
            throw SurveySubmitterError.fatal(underlying: DefaultSurveySubmitterError.invalidProjectID)
        }
        guard let definitionUUID = UUID(uuidString: definitionID) else {
            logger.error("definition id is not a valid UUID")
            throw SurveySubmitterError.fatal(underlying: DefaultSurveySubmitterError.invalidDefinitionID)
        }
        guard !respondentId.isEmpty else {
            throw SurveySubmitterError.validation(detail: "respondent_id is required")
        }

        let encodedAnswers: [String: AnyCodable]
        let encodedContext: [String: AnyCodable]
        do {
            encodedAnswers = try Self.encodeToAnyCodable(answers)
            // why: stamp the caller-supplied idempotency key into the
            // wire `client_context` under a namespaced gkit_ prefix so
            // it doesn't collide with consumer-owned metadata fields.
            // Informational only — the HTTP Idempotency-Key header is
            // still generated by SurveyClient per attempt; pipe-through
            // lands when the SDK exposes a caller-key seam.
            var ctx = try Self.encodeToAnyCodable(metadata)
            ctx[kDefaultSurveySubmitterIdempotencyKeyField] = .string(idempotencyKey)
            encodedContext = ctx
        } catch {
            throw SurveySubmitterError.fatal(underlying: error)
        }

        return SurveyResponse(
            answers: encodedAnswers,
            clientContext: encodedContext,
            definitionId: definitionUUID,
            projectId: projectUUID,
            respondentId: respondentId,
            version: definitionVersion
        )
    }

    internal static func encodeToAnyCodable<T: Encodable>(_ value: T) throws -> [String: AnyCodable] {
        let encoder = JSONEncoder()
        let data = try encoder.encode(value)
        return try JSONDecoder().decode([String: AnyCodable].self, from: data)
    }
}

public enum DefaultSurveySubmitterError: Error, Sendable, Equatable {
    case invalidProjectID
    case invalidDefinitionID
    /// `SurveyClient.submit` accepted the entry but `pendingCount()`
    /// still reports `remaining > 0` after the synchronous flush, so
    /// the entry didn't reach the server on this attempt. The retry
    /// pump should treat this as transient.
    case queueDidNotDrain(remaining: Int)
}
