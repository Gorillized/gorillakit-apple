import XCTest
@testable import GorillaKitSurvey

final class SurveyClientDefinitionTests: XCTestCase {
    override func tearDown() async throws {
        URLProtocolStub.clear()
    }

    func testFreshFetchPopulatesCacheAndDecodes() async throws {
        let id = UUID().uuidString
        let body = sampleDefinitionJSON(id: "00000000-0000-0000-0000-000000000002")
        URLProtocolStub.reset { _ in
            .response(.init(status: 200, headers: ["ETag": "\"v1\""], body: body))
        }
        let cacheRoot = makeTempDir()
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot)
        let def = await client.loadDefinition(id: id)
        XCTAssertNotNil(def)
        XCTAssertEqual(def?.version, 1)
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        XCTAssertNil(URLProtocolStub.requests[0].value(forHTTPHeaderField: "If-None-Match"))
    }

    func testDefinitionFetchSendsTheProjectKey() async throws {
        let body = sampleDefinitionJSON(id: "00000000-0000-0000-0000-000000000002")
        URLProtocolStub.reset { _ in
            .response(.init(status: 200, headers: ["ETag": "\"v1\""], body: body))
        }
        let client = makeClient(apiKey: "gk_pub_test", session: makeSession(), cacheRoot: makeTempDir())
        _ = await client.loadDefinition(id: UUID().uuidString)
        XCTAssertEqual(URLProtocolStub.requests.count, 1)
        XCTAssertEqual(URLProtocolStub.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer gk_pub_test")
    }

    func testCachedFetchSendsIfNoneMatchAnd304ReturnsCachedBody() async throws {
        let id = UUID().uuidString
        let body = sampleDefinitionJSON(id: "00000000-0000-0000-0000-000000000002")
        var callCount = 0
        URLProtocolStub.reset { _ in
            callCount += 1
            if callCount == 1 {
                return .response(.init(status: 200, headers: ["ETag": "\"v1\""], body: body))
            }
            return .response(.init(status: 304, headers: [:], body: Data()))
        }
        let cacheRoot = makeTempDir()
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot)
        _ = await client.loadDefinition(id: id)
        let def2 = await client.loadDefinition(id: id)
        XCTAssertNotNil(def2)
        XCTAssertEqual(URLProtocolStub.requests.count, 2)
        XCTAssertEqual(URLProtocolStub.requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
    }

    func test304WithEvictedBodyFallsBackToFreshFetch() async throws {
        // Race: at request-prep the body file is on disk (so SDK
        // sends If-None-Match). Server replies 304. Between
        // request-prep and 304-handling the body file gets evicted
        // (simulated by removing it inside the dispatch closure
        // before responding). SDK should re-read the body, see it
        // missing, clear ETag, and refetch without If-None-Match.
        let id = UUID().uuidString
        let body = sampleDefinitionJSON(id: "00000000-0000-0000-0000-000000000002")
        let cacheRoot = makeTempDir()
        let bodyFile = cacheRoot.appendingPathComponent("\(id).json")
        var callCount = 0
        URLProtocolStub.reset { _ in
            callCount += 1
            if callCount == 1 {
                return .response(.init(status: 200, headers: ["ETag": "\"v1\""], body: body))
            }
            if callCount == 2 {
                try? FileManager.default.removeItem(at: bodyFile)
                return .response(.init(status: 304, headers: [:], body: Data()))
            }
            return .response(.init(status: 200, headers: ["ETag": "\"v2\""], body: body))
        }
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot)
        _ = await client.loadDefinition(id: id)
        let def = await client.loadDefinition(id: id)
        XCTAssertNotNil(def)
        XCTAssertEqual(URLProtocolStub.requests.count, 3)
        XCTAssertEqual(URLProtocolStub.requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertNil(URLProtocolStub.requests[2].value(forHTTPHeaderField: "If-None-Match"),
                     "third request must drop If-None-Match after body-eviction fallback")
    }

    func testOfflineWithCacheReturnsCached() async throws {
        let id = UUID().uuidString
        let body = sampleDefinitionJSON(id: "00000000-0000-0000-0000-000000000002")
        let cacheRoot = makeTempDir()
        var callCount = 0
        URLProtocolStub.reset { _ in
            callCount += 1
            if callCount == 1 {
                return .response(.init(status: 200, headers: ["ETag": "\"v1\""], body: body))
            }
            return .transportError(URLError(.notConnectedToInternet))
        }
        let client = makeClient(session: makeSession(), cacheRoot: cacheRoot)
        _ = await client.loadDefinition(id: id)
        let def = await client.loadDefinition(id: id)
        XCTAssertNotNil(def, "offline-with-cache should still return the cached definition")
    }

    func testOfflineWithoutCacheReturnsNil() async throws {
        URLProtocolStub.reset { _ in .transportError(URLError(.notConnectedToInternet)) }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        let def = await client.loadDefinition(id: UUID().uuidString)
        XCTAssertNil(def)
    }

    func testDecodeErrorReturnsNil() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 200, body: Data("not a json definition".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        let def = await client.loadDefinition(id: UUID().uuidString)
        XCTAssertNil(def)
    }

    func testHardClientErrorWithoutCacheReturnsNil() async throws {
        URLProtocolStub.reset { _ in
            .response(.init(status: 404, headers: ["Content-Type": "application/problem+json"],
                            body: Data("{\"code\":\"E_SURVEY_DEFINITION_NOT_FOUND\"}".utf8)))
        }
        let client = makeClient(session: makeSession(), cacheRoot: makeTempDir())
        let def = await client.loadDefinition(id: UUID().uuidString)
        XCTAssertNil(def)
    }

    func testDefaultConfigurationDisablesCache() {
        let cfg = SurveyClient.makeDefaultConfiguration()
        XCTAssertNil(cfg.urlCache)
        XCTAssertEqual(cfg.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    }
}
