import Foundation
import os.log

private let logger = Logger(subsystem: SurveyClient.logSubsystem, category: "PendingSubmissionStore")

/// UserDefaults-backed single-slot persistence for the survey submission
/// the user has answered but not yet successfully delivered to gkit. The
/// idempotency key and attempt count travel with the payload so the two
/// can never be written out of sync.
///
/// Generic over the consumer's `Answers` / `Metadata` types so the wire
/// shape is whatever the consumer-side `SurveySubmitter` already speaks.
/// The retry pump (`retry(using:)`) lives here too — every offline-tolerant
/// gkit client needs the same idempotency-+-attempt-cap logic.
///
/// Concurrency: `save` / `load` / `clear` are individually safe to call
/// concurrently — `UserDefaults` itself synchronizes those — but the
/// store **does not** guard the consumer's own `load → mutate → save`
/// sequences. The library-internal `retry(using:)` flow does serialize
/// concurrent calls against itself via an internal task chain so two
/// pump triggers (e.g. network-restore + foreground) don't both fire a
/// submit attempt for the same payload. External `save` calls landing
/// during an in-flight `retry` are the consumer's responsibility to
/// avoid.
///
/// Generic-constraint note: this type requires `Codable & Sendable & Equatable`
/// on its generics. The peer `DefaultSurveySubmitter` requires only
/// `Encodable & Sendable`. Consumers wiring both must satisfy the
/// stricter store-side bound.
public final class PendingSubmissionStore<
    Answers: Codable & Sendable & Equatable,
    Metadata: Codable & Sendable & Equatable
>: @unchecked Sendable {

    public struct Payload: Codable, Sendable, Equatable {
        public var answers: Answers
        public var metadata: Metadata
        public var respondentId: String
        public var idempotencyKey: String
        public var attemptCount: Int

        public init(
            answers: Answers,
            metadata: Metadata,
            respondentId: String,
            idempotencyKey: String,
            attemptCount: Int
        ) {
            self.answers = answers
            self.metadata = metadata
            self.respondentId = respondentId
            self.idempotencyKey = idempotencyKey
            self.attemptCount = attemptCount
        }
    }

    // why: `static let` is rejected by the Swift compiler on generic
    // types ("static stored properties not supported in generic types"),
    // so these stay computed-property constants. Readers should treat
    // them as compile-time constants.
    public static var maxAttempts: Int { 5 }
    public static var defaultKey: String { "gkit.survey.v1.pendingSubmission" }

    private let defaults: UserDefaults
    private let key: String
    private let retryGate = RetryGate()

    public init(defaults: UserDefaults = .standard, key: String = PendingSubmissionStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func save(_ payload: Payload) {
        // why: no date-strategy override — `Payload` has no Date fields,
        // and forcing `.iso8601` here would silently reshape any Date
        // the consumer's `Metadata` happens to carry. Defaults are
        // numeric-since-1970 for both encoder and decoder.
        let encoder = JSONEncoder()
        do {
            let data = try encoder.encode(payload)
            defaults.set(data, forKey: key)
        } catch {
            // The `Answers: Codable` and `Metadata: Codable` constraints
            // mean encode failure should not be reachable in practice.
            // assertionFailure crashes debug builds so the contract
            // violation is loud; release builds keep the prior pending
            // blob (whatever was last written) rather than tripping.
            logger.error("Failed to encode pending submission: \(error.localizedDescription, privacy: .public)")
            assertionFailure("PendingSubmissionStore.save encode failure: \(error)")
        }
    }

    public func load() -> Payload? {
        guard let data = defaults.data(forKey: key) else { return nil }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(Payload.self, from: data)
        } catch {
            // why: a stale Defaults blob from a prior schema version is
            // recoverable — keep the client usable by treating it as
            // absent rather than tripping debug asserts.
            logger.error("Failed to decode pending submission: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    public func clear() {
        defaults.removeObject(forKey: key)
    }

    /// Submit any payload still sitting in the store against the live
    /// `submitter`. Maps the result to the appropriate payload-lifecycle
    /// action and never throws. Concurrent calls are serialized — a
    /// second `retry(using:)` while a first is in flight awaits the
    /// first's completion before reading the payload, so the
    /// attempt-cap accounting can't be raced.
    ///
    /// - success / `.duplicate` / `.validation` / `.fatal` → clear the
    ///   payload. (`.fatal` includes terminal conditions like invalid
    ///   UUIDs or `E_AUTH_TOKEN_INVALID`; retrying won't help and
    ///   burning attempts on it just delays cleanup.)
    /// - `.retriable` / `.rateLimited` → increment `attemptCount` and
    ///   save. If the post-increment count exceeds `maxAttempts`, clear
    ///   instead.
    public func retry(using submitter: any SurveySubmitter<Answers, Metadata>) async {
        await retryGate.run { [self] in
            await self.runRetry(using: submitter)
        }
    }

    private func runRetry(using submitter: any SurveySubmitter<Answers, Metadata>) async {
        guard var payload = load() else { return }
        do {
            try await submitter.submit(
                answers: payload.answers,
                metadata: payload.metadata,
                respondentId: payload.respondentId,
                idempotencyKey: payload.idempotencyKey
            )
            clear()
        } catch let error as SurveySubmitterError {
            switch error {
            case .duplicate, .validation, .fatal:
                clear()
            case .retriable, .rateLimited:
                bumpAttemptOrClear(&payload)
            }
        } catch {
            logger.error("retry: unexpected non-SurveySubmitterError \(String(describing: error), privacy: .public)")
            bumpAttemptOrClear(&payload)
        }
    }

    private func bumpAttemptOrClear(_ payload: inout Payload) {
        payload.attemptCount += 1
        if payload.attemptCount > Self.maxAttempts {
            clear()
        } else {
            save(payload)
        }
    }
}

/// Serializes concurrent `retry(using:)` calls by chaining each new
/// invocation onto the prior task's completion. Each call still gets
/// its own `Task`; the gate only enforces ordering so the load → submit
/// → save sequence is atomic relative to other retries.
private actor RetryGate {
    private var inFlight: Task<Void, Never>?

    func run(_ work: @Sendable @escaping () async -> Void) async {
        let prior = inFlight
        let task = Task {
            await prior?.value
            await work()
        }
        inFlight = task
        await task.value
    }
}
