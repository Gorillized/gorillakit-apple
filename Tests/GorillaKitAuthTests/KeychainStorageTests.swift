import XCTest
@testable import GorillaKitAuth

final class KeychainStorageTests: XCTestCase {
    private var service: String!

    override func setUp() async throws {
        service = uniqueKeychainService()
    }

    override func tearDown() async throws {
        let s = KeychainStorage(service: service, accessGroup: nil)
        try? s.deleteAll()
    }

    func testWriteAndReadRoundTrip() throws {
        let s = KeychainStorage(service: service, accessGroup: nil)
        try s.write(Data("hello".utf8), for: .accessToken)
        let got = try s.read(.accessToken)
        XCTAssertEqual(got.flatMap { String(data: $0, encoding: .utf8) }, "hello")
    }

    func testReadMissingReturnsNil() throws {
        let s = KeychainStorage(service: service, accessGroup: nil)
        XCTAssertNil(try s.read(.refreshToken))
    }

    func testWriteOverwritesExisting() throws {
        let s = KeychainStorage(service: service, accessGroup: nil)
        try s.write(Data("first".utf8), for: .accessToken)
        try s.write(Data("second".utf8), for: .accessToken)
        let got = try s.read(.accessToken)
        XCTAssertEqual(got.flatMap { String(data: $0, encoding: .utf8) }, "second")
    }

    func testDeleteAllClearsEveryAccount() throws {
        let s = KeychainStorage(service: service, accessGroup: nil)
        try s.write(Data("a".utf8), for: .accessToken)
        try s.write(Data("e".utf8), for: .accessExpiresAt)
        try s.write(Data("r".utf8), for: .refreshToken)
        try s.write(Data("p".utf8), for: .principalID)
        try s.write(Data("scope".utf8), for: .scopes)
        try s.deleteAll()
        XCTAssertNil(try s.read(.accessToken))
        XCTAssertNil(try s.read(.accessExpiresAt))
        XCTAssertNil(try s.read(.refreshToken))
        XCTAssertNil(try s.read(.principalID))
        XCTAssertNil(try s.read(.scopes))
    }

    func testServiceIsolation() throws {
        let a = KeychainStorage(service: service + ".A", accessGroup: nil)
        let b = KeychainStorage(service: service + ".B", accessGroup: nil)
        try a.write(Data("alpha".utf8), for: .accessToken)
        try b.write(Data("beta".utf8), for: .accessToken)
        XCTAssertEqual(try a.read(.accessToken).flatMap { String(data: $0, encoding: .utf8) }, "alpha")
        XCTAssertEqual(try b.read(.accessToken).flatMap { String(data: $0, encoding: .utf8) }, "beta")
        try? a.deleteAll()
        try? b.deleteAll()
    }
}
