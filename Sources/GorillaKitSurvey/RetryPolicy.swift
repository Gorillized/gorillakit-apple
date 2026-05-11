import Foundation

// Retry policy for response submission. Full-jitter exponential
// backoff with a 60s ceiling and a 5-attempt cap. Honors `Retry-After`
// when present (delta-seconds OR HTTP-date).
internal struct RetryPolicy {
    let baseDelay: TimeInterval
    let factor: Double
    let maxDelay: TimeInterval
    let maxAttempts: Int

    internal static let `default` = RetryPolicy(
        baseDelay: 0.2,
        factor: 2.0,
        maxDelay: 60.0,
        maxAttempts: 5
    )

    // Computed exponential backoff for `attempt` (1-based). Full
    // jitter: returns a uniformly-distributed delay in [0, capped].
    internal func backoff(attempt: Int, randomSource: () -> Double = { Double.random(in: 0...1) }) -> TimeInterval {
        let raw = baseDelay * pow(factor, Double(max(0, attempt - 1)))
        let capped = min(raw, maxDelay)
        return capped * randomSource()
    }
}

// HTTP transport-error subset that should trigger a retry. Anything
// outside this list is surfaced as `.network` and causes the entry to
// be dropped (the in-memory pending pump retries the dropped entry on
// the next submit pump tick — Subtask C wires the persistent queue).
internal enum RetryTrigger {
    static let retriableURLErrorCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .timedOut,
        .networkConnectionLost,
        .cannotFindHost,
        .dnsLookupFailed
    ]

    static let retriableHTTPStatuses: Set<Int> = [408, 429]

    static func isRetriable(status: Int) -> Bool {
        retriableHTTPStatuses.contains(status) || (500...599).contains(status)
    }

    static func isRetriable(urlError: URLError) -> Bool {
        retriableURLErrorCodes.contains(urlError.code)
    }
}

// Parses a `Retry-After` header. Accepts both `delta-seconds` (e.g.
// "0.05" or "30") and HTTP-date (RFC 7231) forms. Returns nil for
// malformed values.
internal func parseRetryAfter(_ value: String, now: Date = Date()) -> TimeInterval? {
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty {
        return nil
    }
    if let seconds = Double(trimmed), seconds >= 0 {
        return seconds
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    if let date = formatter.date(from: trimmed) {
        let delta = date.timeIntervalSince(now)
        return delta < 0 ? 0 : delta
    }
    return nil
}
