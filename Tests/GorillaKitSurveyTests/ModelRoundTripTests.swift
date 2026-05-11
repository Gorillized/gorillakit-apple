import XCTest
@testable import GorillaKitSurvey

final class ModelRoundTripTests: XCTestCase {
    private let payload: [String: Any] = [
        "q1": "yes",
        "q2": 5,
        "q3": NSNull(),
        "nested": [
            "a": [1, 2, NSNull(), true],
            "b": "leaf"
        ]
    ]

    private func decoder() -> JSONDecoder { JSONDecoder() }
    private func encoder() -> JSONEncoder { JSONEncoder() }

    private func payloadData() throws -> Data {
        try JSONSerialization.data(withJSONObject: payload)
    }

    func testRoundTripStructuralEquality() throws {
        let data = try payloadData()
        let decoded = try decoder().decode(AnyCodable.self, from: data)
        let encoded = try encoder().encode(decoded)
        let redecoded = try decoder().decode(AnyCodable.self, from: encoded)
        XCTAssertEqual(decoded, redecoded)
    }

    func testTopLevelNullDecodesAsNullCase() throws {
        let data = "null".data(using: .utf8)!
        let v = try decoder().decode(AnyCodable.self, from: data)
        XCTAssertEqual(v, .null)
    }

    func testNullInsideObjectDecodesAsNullCase() throws {
        let data = #"{"x": null}"#.data(using: .utf8)!
        let v = try decoder().decode(AnyCodable.self, from: data)
        if case .object(let m) = v {
            XCTAssertEqual(m["x"], AnyCodable.null)
        } else {
            XCTFail("expected object, got \(v)")
        }
    }

    func testNullInsideArrayDecodesAsNullCase() throws {
        let data = "[null]".data(using: .utf8)!
        let v = try decoder().decode(AnyCodable.self, from: data)
        if case .array(let a) = v {
            XCTAssertEqual(a.first, AnyCodable.null)
        } else {
            XCTFail("expected array, got \(v)")
        }
    }

    func testNullDeepNestedDecodesAsNullCase() throws {
        // Verifies decodeNil()-first ordering: a JSON `null` at every nesting
        // depth must end up as `.null`, never get caught by Bool/Int/Double
        // decoders that throw `valueNotFound` on null.
        let data = #"{"a": [null, {"b": null}, [null]]}"#.data(using: .utf8)!
        let v = try decoder().decode(AnyCodable.self, from: data)
        guard case .object(let outer) = v,
              case .array(let arr) = outer["a"] ?? AnyCodable.null,
              arr.count == 3 else {
            XCTFail("structure mismatch: \(v)")
            return
        }
        XCTAssertEqual(arr[0], AnyCodable.null)
        if case .object(let inner) = arr[1] {
            XCTAssertEqual(inner["b"], AnyCodable.null)
        } else {
            XCTFail("expected nested object")
        }
        if case .array(let innerArr) = arr[2] {
            XCTAssertEqual(innerArr.first, AnyCodable.null)
        } else {
            XCTFail("expected nested array")
        }
    }

    func testMixedTypeArrayRoundTrip() throws {
        let data = #"[1, "two", 3.5, true, null, [1, 2], {"k": "v"}]"#.data(using: .utf8)!
        let v1 = try decoder().decode(AnyCodable.self, from: data)
        let encoded = try encoder().encode(v1)
        let v2 = try decoder().decode(AnyCodable.self, from: encoded)
        XCTAssertEqual(v1, v2)
        if case .array(let a) = v1 {
            XCTAssertEqual(a.count, 7)
            XCTAssertEqual(a[0], .int(1))
            XCTAssertEqual(a[1], .string("two"))
            XCTAssertEqual(a[3], .bool(true))
            XCTAssertEqual(a[4], .null)
        } else {
            XCTFail("expected array")
        }
    }

    func testNestedObjectRoundTrip() throws {
        let data = #"{"outer": {"inner": {"deep": [1, 2, {"x": null}]}}}"#.data(using: .utf8)!
        let v1 = try decoder().decode(AnyCodable.self, from: data)
        let encoded = try encoder().encode(v1)
        let v2 = try decoder().decode(AnyCodable.self, from: encoded)
        XCTAssertEqual(v1, v2)
    }

    func testBoolNotMisreadAsInt() throws {
        // Order test: `true` must hit the Bool decoder first, not the Int
        // decoder (which on some platforms accepts true/false as 1/0).
        let data = "true".data(using: .utf8)!
        let v = try decoder().decode(AnyCodable.self, from: data)
        XCTAssertEqual(v, .bool(true))
    }
}
