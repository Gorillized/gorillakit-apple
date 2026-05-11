import XCTest
@testable import GorillaKitSurvey

final class RetryPolicyTests: XCTestCase {
    func testBackoffGrowsExponentiallyAndCaps() {
        let policy = RetryPolicy(baseDelay: 1.0, factor: 2.0, maxDelay: 8.0, maxAttempts: 5)
        XCTAssertEqual(policy.backoff(attempt: 1, randomSource: { 1.0 }), 1.0)
        XCTAssertEqual(policy.backoff(attempt: 2, randomSource: { 1.0 }), 2.0)
        XCTAssertEqual(policy.backoff(attempt: 4, randomSource: { 1.0 }), 8.0)
        XCTAssertEqual(policy.backoff(attempt: 5, randomSource: { 1.0 }), 8.0,
                       "delay must cap at maxDelay")
        XCTAssertEqual(policy.backoff(attempt: 3, randomSource: { 0.0 }), 0.0,
                       "full-jitter random=0 collapses to instant retry")
    }

    func testParseRetryAfterDeltaSeconds() {
        XCTAssertEqual(parseRetryAfter("0.05"), 0.05)
        XCTAssertEqual(parseRetryAfter("30"), 30)
        XCTAssertEqual(parseRetryAfter("  5  "), 5)
        XCTAssertNil(parseRetryAfter(""))
        XCTAssertNil(parseRetryAfter("nope"))
    }

    func testParseRetryAfterHTTPDate() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // 60 seconds after `now`, formatted in HTTP-date form.
        let later = Date(timeIntervalSince1970: 1_700_000_060)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let header = formatter.string(from: later)
        let parsed = parseRetryAfter(header, now: now)
        XCTAssertEqual(parsed ?? -1, 60, accuracy: 1)
    }

    func testParseRetryAfterPastHTTPDateClampsToZero() {
        let now = Date(timeIntervalSince1970: 1_700_000_060)
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        XCTAssertEqual(parseRetryAfter(formatter.string(from: earlier), now: now), 0)
    }

    func testRetryTriggerClassification() {
        XCTAssertTrue(RetryTrigger.isRetriable(status: 408))
        XCTAssertTrue(RetryTrigger.isRetriable(status: 429))
        XCTAssertTrue(RetryTrigger.isRetriable(status: 500))
        XCTAssertTrue(RetryTrigger.isRetriable(status: 503))
        XCTAssertFalse(RetryTrigger.isRetriable(status: 400))
        XCTAssertFalse(RetryTrigger.isRetriable(status: 404))
        XCTAssertFalse(RetryTrigger.isRetriable(status: 409))
        XCTAssertTrue(RetryTrigger.isRetriable(urlError: URLError(.notConnectedToInternet)))
        XCTAssertTrue(RetryTrigger.isRetriable(urlError: URLError(.timedOut)))
        XCTAssertFalse(RetryTrigger.isRetriable(urlError: URLError(.badURL)))
    }
}
