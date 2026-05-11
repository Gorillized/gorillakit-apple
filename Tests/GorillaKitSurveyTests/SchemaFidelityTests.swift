import XCTest
@testable import GorillaKitSurvey

final class SchemaFidelityTests: XCTestCase {
    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private func loadFixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
            "missing fixture \(name).json"
        )
        return try Data(contentsOf: url)
    }

    // Decode → encode → decode → encode and assert AnyCodable structural equality
    // between the two re-encoded payloads. Doing AnyCodable-vs-AnyCodable on the
    // re-encoded bytes (rather than original-fixture vs re-encoded) sidesteps
    // formatting drift like UUID case and ISO-8601 punctuation.
    private func roundTrip<T: Codable>(_ type: T.Type, fixture: String) throws {
        let data = try loadFixture(fixture)
        let dec = decoder()
        let enc = encoder()
        let v1 = try dec.decode(T.self, from: data)
        let r1 = try enc.encode(v1)
        let v2 = try dec.decode(T.self, from: r1)
        let r2 = try enc.encode(v2)
        let a = try dec.decode(AnyCodable.self, from: r1)
        let b = try dec.decode(AnyCodable.self, from: r2)
        XCTAssertEqual(a, b, "structural drift in \(fixture)")
    }

    func testAggregateInput() throws {
        let data = try loadFixture("AggregateInput")
        let v = try decoder().decode(AggregateInput.self, from: data)
        XCTAssertEqual(v.projectId, UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        XCTAssertEqual(v.version, 1)
        try roundTrip(AggregateInput.self, fixture: "AggregateInput")
    }

    func testAggregateOutput() throws {
        let data = try loadFixture("AggregateOutput")
        let v = try decoder().decode(AggregateOutput.self, from: data)
        XCTAssertEqual(v.total, 5)
        XCTAssertEqual(v.byQuestion["q1"]?.count, 5)
        XCTAssertEqual(v.byQuestion["q1"]?.buckets?["yes"], 3)
        try roundTrip(AggregateOutput.self, fixture: "AggregateOutput")
    }

    func testChoice() throws {
        let data = try loadFixture("Choice")
        let v = try decoder().decode(Choice.self, from: data)
        XCTAssertEqual(v.id, "yes")
        XCTAssertEqual(v.label, "Yes")
        try roundTrip(Choice.self, fixture: "Choice")
    }

    func testExportInput() throws {
        let data = try loadFixture("ExportInput")
        let v = try decoder().decode(ExportInput.self, from: data)
        XCTAssertEqual(v.format, "csv")
        try roundTrip(ExportInput.self, fixture: "ExportInput")
    }

    func testExportOutput() throws {
        let data = try loadFixture("ExportOutput")
        let v = try decoder().decode(ExportOutput.self, from: data)
        XCTAssertEqual(v.rowCount, 10)
        XCTAssertFalse(v.truncated)
        try roundTrip(ExportOutput.self, fixture: "ExportOutput")
    }

    func testSurveyDefinition() throws {
        let data = try loadFixture("SurveyDefinition")
        let v = try decoder().decode(SurveyDefinition.self, from: data)
        XCTAssertEqual(v.version, 1)
        XCTAssertEqual(v.id, UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        XCTAssertNotNil(v.spec["title"])
        try roundTrip(SurveyDefinition.self, fixture: "SurveyDefinition")
    }

    func testGetResponsesResponse() throws {
        let data = try loadFixture("GetResponsesResponse")
        let v = try decoder().decode(GetResponsesResponse.self, from: data)
        XCTAssertEqual(v.items.count, 1)
        XCTAssertEqual(v.items[0].respondentId, "user-1")
        XCTAssertEqual(v.nextCursor, "abc123")
        try roundTrip(GetResponsesResponse.self, fixture: "GetResponsesResponse")
    }

    func testListResponsesInput() throws {
        let data = try loadFixture("ListResponsesInput")
        let v = try decoder().decode(ListResponsesInput.self, from: data)
        XCTAssertEqual(v.limit, 50)
        XCTAssertEqual(v.cursor, "abc")
        try roundTrip(ListResponsesInput.self, fixture: "ListResponsesInput")
    }

    func testPostDefinitionRequest() throws {
        let data = try loadFixture("PostDefinitionRequest")
        let v = try decoder().decode(PostDefinitionRequest.self, from: data)
        XCTAssertEqual(v.spec.questions.count, 1)
        XCTAssertEqual(v.spec.questions[0].id, "q1")
        try roundTrip(PostDefinitionRequest.self, fixture: "PostDefinitionRequest")
    }

    func testPostDefinitionResponse() throws {
        let data = try loadFixture("PostDefinitionResponse")
        let v = try decoder().decode(PostDefinitionResponse.self, from: data)
        XCTAssertEqual(v.version, 1)
        try roundTrip(PostDefinitionResponse.self, fixture: "PostDefinitionResponse")
    }

    func testSurveyResponse() throws {
        let data = try loadFixture("SurveyResponse")
        let v = try decoder().decode(SurveyResponse.self, from: data)
        XCTAssertEqual(v.respondentId, "user-1")
        XCTAssertEqual(v.answers["q1"], AnyCodable.string("yes"))
        XCTAssertEqual(v.answers["q3"], AnyCodable.null)
        try roundTrip(SurveyResponse.self, fixture: "SurveyResponse")
    }

    func testPostResponseResponse() throws {
        let data = try loadFixture("PostResponseResponse")
        let v = try decoder().decode(PostResponseResponse.self, from: data)
        XCTAssertEqual(v.version, 1)
        try roundTrip(PostResponseResponse.self, fixture: "PostResponseResponse")
    }

    func testProjectCreateInput() throws {
        let data = try loadFixture("ProjectCreateInput")
        let v = try decoder().decode(ProjectCreateInput.self, from: data)
        XCTAssertEqual(v.name, "Demo Project")
        try roundTrip(ProjectCreateInput.self, fixture: "ProjectCreateInput")
    }

    func testProjectCreateOutput() throws {
        let data = try loadFixture("ProjectCreateOutput")
        let v = try decoder().decode(ProjectCreateOutput.self, from: data)
        XCTAssertEqual(v.apiKey, "sk_test_abc123")
        try roundTrip(ProjectCreateOutput.self, fixture: "ProjectCreateOutput")
    }

    func testQuestion() throws {
        let data = try loadFixture("Question")
        let v = try decoder().decode(Question.self, from: data)
        XCTAssertEqual(v.id, "q1")
        XCTAssertEqual(v.choices?.count, 2)
        try roundTrip(Question.self, fixture: "Question")
    }

    func testQuestionAggregateView() throws {
        let data = try loadFixture("QuestionAggregateView")
        let v = try decoder().decode(QuestionAggregateView.self, from: data)
        XCTAssertEqual(v.count, 5)
        XCTAssertEqual(v.buckets?["yes"], 3)
        try roundTrip(QuestionAggregateView.self, fixture: "QuestionAggregateView")
    }

    func testResponseDTO() throws {
        let data = try loadFixture("ResponseDTO")
        let v = try decoder().decode(ResponseDTO.self, from: data)
        XCTAssertEqual(v.respondentId, "user-1")
        try roundTrip(ResponseDTO.self, fixture: "ResponseDTO")
    }

    func testResponseSubmitted() throws {
        let data = try loadFixture("ResponseSubmitted")
        let v = try decoder().decode(ResponseSubmitted.self, from: data)
        XCTAssertEqual(v.version, 1)
        try roundTrip(ResponseSubmitted.self, fixture: "ResponseSubmitted")
    }

    func testSpec() throws {
        let data = try loadFixture("Spec")
        let v = try decoder().decode(Spec.self, from: data)
        XCTAssertEqual(v.questions.count, 1)
        XCTAssertEqual(v.title, "Demo Survey")
        try roundTrip(Spec.self, fixture: "Spec")
    }
}
