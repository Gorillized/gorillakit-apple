import XCTest
@testable import GorillaKitAuth

final class AuthErrorTests: XCTestCase {
    func testProblemCodeMappingCoversEachTypedCase() {
        let cases: [(String, AuthError)] = [
            ("E_AUTH_APPLE_TOKEN_INVALID", .appleTokenInvalid),
            ("E_AUTH_PRINCIPAL_DELETED", .principalDeleted),
            ("E_AUTH_PRINCIPAL_DELETION_PENDING", .principalDeletionPending),
            ("E_AUTH_SESSION_NOT_FOUND", .sessionNotFound),
            ("E_AUTH_SESSION_EXPIRED", .sessionExpired),
            ("E_AUTH_SESSION_REVOKED", .sessionRevoked),
            ("E_AUTH_REFRESH_REPLAY", .refreshReplay),
            ("E_APPLE_JWKS_STALE", .appleJWKSStale),
            ("E_AUTH_FORBIDDEN", .forbidden),
            ("E_UNAUTHORIZED", .unauthorized),
            ("E_MALFORMED_REQUEST", .malformedRequest)
        ]
        for (code, expected) in cases {
            XCTAssertEqual(
                AuthErrorMapper.map(status: 400, code: code),
                expected,
                "code=\(code) expected=\(expected)"
            )
        }
    }

    func testUnknownCodeFallsBackToUnexpectedStatus() {
        let result = AuthErrorMapper.map(status: 418, code: "E_UNKNOWN_BREW")
        XCTAssertEqual(result, .unexpectedStatus(status: 418, code: "E_UNKNOWN_BREW"))
    }

    func testNilCodeFallsBackToUnexpectedStatus() {
        let result = AuthErrorMapper.map(status: 503, code: nil)
        XCTAssertEqual(result, .unexpectedStatus(status: 503, code: nil))
    }

    func testProblemDocumentDecodesCodeField() throws {
        let body = Data("""
        {"code":"E_AUTH_REFRESH_REPLAY","title":"x","detail":"y"}
        """.utf8)
        let doc = try JSONDecoder().decode(ProblemDocument.self, from: body)
        XCTAssertEqual(doc.code, "E_AUTH_REFRESH_REPLAY")
    }
}
