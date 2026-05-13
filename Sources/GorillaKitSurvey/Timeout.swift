import Foundation

/// Thrown by `withTimeout` when `body` does not complete in time.
public struct SurveyTimeoutError: Error, Sendable {}

/// Race `body` against a sleep. Returns `body`'s value if it finishes
/// first; throws `SurveyTimeoutError` if the timer fires first. On any
/// return path the loser task is cancelled.
public func withTimeout<T: Sendable>(
    _ duration: Duration,
    _ body: @Sendable @escaping () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await body()
        }
        group.addTask {
            try await Task.sleep(for: duration)
            throw SurveyTimeoutError()
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else {
            throw SurveyTimeoutError()
        }
        return result
    }
}
