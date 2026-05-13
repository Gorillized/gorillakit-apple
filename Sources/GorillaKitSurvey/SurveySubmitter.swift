import Foundation

/// High-level seam for submitting a single survey response. Consumers
/// hold the protocol existential (`any SurveySubmitter<Answers, Metadata>`)
/// so they can swap the SDK-backed adapter for a stub in tests.
///
/// `Answers` and `Metadata` are the consumer's own wire-shape value
/// types — `submit` encodes them via `JSONEncoder` and bridges into the
/// SDK's `[String: AnyCodable]` representation.
public protocol SurveySubmitter<Answers, Metadata>: Sendable {
    associatedtype Answers: Encodable & Sendable
    associatedtype Metadata: Encodable & Sendable

    func submit(
        answers: Answers,
        metadata: Metadata,
        respondentId: String,
        idempotencyKey: String
    ) async throws
}

/// Typed errors thrown by `SurveySubmitter` implementations. The retry
/// pump in `PendingSubmissionStore.retry(using:)` dispatches on the case
/// to decide whether to clear the payload, increment the attempt count,
/// or give up.
public enum SurveySubmitterError: Error, Sendable {
    case duplicate
    case validation(detail: String)
    case rateLimited(retryAfter: TimeInterval?)
    case retriable(underlying: Error)
    case fatal(underlying: Error)
}
