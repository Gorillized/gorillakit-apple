import Foundation

// Renewed is what one refresh gave: `ours`, the pair the server sent,
// and `kept`, the same where it was saved as the stored session.
internal struct Renewed: Sendable {
    let ours: TokenSnapshot
    let kept: TokenSnapshot?
}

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
// The round-trips are told apart by the refresh token they send: a
// sign-out still refreshing the session it ends must not be waited for
// by the session opened after it.
internal actor RefreshActor {
    private var inFlight: [String: Task<Renewed?, Error>] = [:]

    // perform either joins the refresh of this token in flight or starts
    // one. The work closure is invoked exactly once per refresh window;
    // racing callers all observe the same result or the same error. Nil
    // says the token was no longer the stored one and nothing was sent.
    func perform(
        _ refreshToken: String, work: @Sendable @escaping () async throws -> Renewed?
    ) async throws -> Renewed? {
        if let existing = inFlight[refreshToken] {
            return try await existing.value
        }
        let task = Task { try await work() }
        inFlight[refreshToken] = task
        defer { inFlight[refreshToken] = nil }
        return try await task.value
    }
}
