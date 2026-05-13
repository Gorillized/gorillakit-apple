import Foundation
import XCTest
@testable import GorillaKitSurvey

final class TimeoutTests: XCTestCase {

    func testWithTimeout_returnsValue_whenBodyFinishesInTime() async throws {
        let result = try await withTimeout(.seconds(1)) {
            return 42
        }
        XCTAssertEqual(result, 42)
    }

    func testWithTimeout_throwsSurveyTimeoutError_whenBodyExceedsDuration() async {
        let start = Date()
        do {
            _ = try await withTimeout(.milliseconds(100)) {
                try await Task.sleep(for: .seconds(2))
                return "should not see this"
            }
            XCTFail("expected SurveyTimeoutError")
        } catch is SurveyTimeoutError {
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertLessThan(elapsed, 1.0, "timeout should fire well before the body's sleep completes")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testWithTimeout_rethrowsBodyError() async {
        struct Boom: Error {}
        do {
            _ = try await withTimeout(.seconds(1)) {
                throw Boom()
            }
            XCTFail("expected body error to propagate")
        } catch is Boom {
            // Expected.
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    /// why: `withTimeout` calls `group.cancelAll()` after the race
    /// resolves, but a body that never checks `Task.isCancelled` will
    /// keep doing work behind the scenes. This test pins the contract
    /// that *cooperative* bodies do observe cancellation — the body
    /// awaits `Task.sleep(for:)` which is a cancellation point, so the
    /// inner `try` throws `CancellationError` and the cancellation
    /// branch flips an actor flag the test can read.
    func testWithTimeout_propagatesCancellationToCooperativeBody() async {
        actor Flag {
            var observed = false
            func mark() { observed = true }
        }
        let flag = Flag()

        do {
            _ = try await withTimeout(.milliseconds(50)) {
                do {
                    try await Task.sleep(for: .seconds(2))
                    return 0
                } catch {
                    await flag.mark()
                    throw error
                }
            }
            XCTFail("expected SurveyTimeoutError")
        } catch is SurveyTimeoutError {
            // Give the cancelled body a moment to land its catch
            // block — `group.cancelAll()` is best-effort relative to
            // the loser task's own scheduling.
            try? await Task.sleep(for: .milliseconds(100))
            let observed = await flag.observed
            XCTAssertTrue(observed, "cooperative body should observe cancellation after withTimeout fires")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }
}
