import Foundation

// Stampede-serialised refresh coordination. N concurrent getToken()
// callers that observe a near-expiry access token must produce exactly
// one /v1/sessions/refresh round-trip; subsequent callers wait on the
// already-in-flight Task and reuse its result.
//
// Per AGENT_NOTES 2026-04-28 #57 the serialisation must live inside an
// actor (not a lock) for Swift 6 strict concurrency — a `Task` retained
// inside a non-Sendable type would otherwise produce a Sendable warning
// at the await boundary.
//
// The actor is deliberately not opinionated about the *result* of the
// refresh — it stores `Task<TokenSnapshot, Error>` so callers can map
// the snapshot onto whatever shape they need (token alone, full
// session, etc.).
internal actor RefreshActor {
    private var inFlight: Task<TokenSnapshot, Error>?

    // perform either joins the in-flight refresh task or starts a new
    // one. The work closure is invoked exactly once per refresh window;
    // racing callers all observe the same returned TokenSnapshot or the
    // same error.
    func perform(work: @Sendable @escaping () async throws -> TokenSnapshot) async throws -> TokenSnapshot {
        if let existing = inFlight {
            return try await existing.value
        }
        let task = Task<TokenSnapshot, Error> {
            try await work()
        }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}
