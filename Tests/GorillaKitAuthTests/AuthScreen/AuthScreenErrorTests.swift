import XCTest
@testable import GorillaKitAuth

#if canImport(SwiftUI)

final class AuthScreenErrorTests: XCTestCase {
    func testAllAuthErrorCasesHaveLocalizedDescription() {
        // Spot-check the new T3.6-B cases — each must produce a non-empty
        // localized description so the ErrorBanner has user-facing copy.
        let cases: [AuthError] = [
            .mfaRequired,
            .mfaInvalid,
            .magicLinkExpired,
            .magicLinkConsumed,
            .magicLinkInvalid,
            .rateLimited(retryAfter: 30),
            .passkeyCancelled,
            .unauthorized,
            .network(code: -1009),
        ]
        for c in cases {
            let desc = c.errorDescription
            XCTAssertNotNil(desc, "missing description for \(c)")
            XCTAssertFalse(desc?.isEmpty ?? true, "empty description for \(c)")
        }
    }

    func testErrorMapperHandlesNewMagicLinkCodes() {
        XCTAssertEqual(AuthErrorMapper.map(status: 400, code: "E_AUTH_MAGIC_LINK_EXPIRED"),
                       .magicLinkExpired)
        XCTAssertEqual(AuthErrorMapper.map(status: 400, code: "E_AUTH_MAGIC_LINK_CONSUMED"),
                       .magicLinkConsumed)
        XCTAssertEqual(AuthErrorMapper.map(status: 400, code: "E_AUTH_MAGIC_LINK_INVALID"),
                       .magicLinkInvalid)
        XCTAssertEqual(AuthErrorMapper.map(status: 401, code: "E_AUTH_MFA_REQUIRED"),
                       .mfaRequired)
        XCTAssertEqual(AuthErrorMapper.map(status: 401, code: "E_AUTH_MFA_INVALID"),
                       .mfaInvalid)
    }

    func testErrorMapperMapsRateLimitedFromStatus429() {
        XCTAssertEqual(AuthErrorMapper.map(status: 429, code: nil),
                       .rateLimited(retryAfter: nil))
    }
}

#endif
