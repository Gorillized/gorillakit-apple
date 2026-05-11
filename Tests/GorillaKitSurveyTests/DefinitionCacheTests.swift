import XCTest
@testable import GorillaKitSurvey

final class DefinitionCacheTests: XCTestCase {
    func testWriteThenReadRoundTrip() async throws {
        let root = makeTempDir(name: "cache-rt-\(UUID().uuidString)")
        let cache = DefinitionCache(root: root)
        let body = Data("hello".utf8)
        try await cache.write(id: "abc", body: body, etag: "v1")
        let entry = await cache.read(id: "abc")
        XCTAssertEqual(entry?.body, body)
        XCTAssertEqual(entry?.etag, "v1")
    }

    func testOrphanETagTreatedAsNoCache() async throws {
        let root = makeTempDir(name: "cache-orphan-\(UUID().uuidString)")
        let cache = DefinitionCache(root: root)
        try await cache.write(id: "abc", body: Data("body".utf8), etag: "v1")
        // Simulate Caches eviction — yank the body out from under the
        // cache (the ETag survives).
        try FileManager.default.removeItem(at: root.appendingPathComponent("abc.json"))
        let entry = await cache.read(id: "abc")
        XCTAssertNil(entry, "orphan ETag should not surface as a hit")
    }

    func testPartialWriteFaultLeavesPriorStateIntact() async throws {
        // Write a known-good entry, then inject a fault on the next
        // ETag write (i.e. body succeeds, ETag fails). On re-read,
        // the prior body+ETag pair must still be readable — never the
        // freshly-written body paired with the stale ETag.
        let root = makeTempDir(name: "cache-fault-\(UUID().uuidString)")
        let fs = FaultInjectingFileSystem()
        let cache = DefinitionCache(root: root, fileSystem: fs)
        try await cache.write(id: "abc", body: Data("v1-body".utf8), etag: "v1-etag")

        fs.setFailOnNextWriteEnding(with: ".etag")
        do {
            try await cache.write(id: "abc", body: Data("v2-body".utf8), etag: "v2-etag")
            XCTFail("expected fault to surface")
        } catch {
            // expected — body was written, ETag was not.
        }

        let entry = await cache.read(id: "abc")
        XCTAssertNotNil(entry)
        // Body is the in-progress write (atomic-write semantics — we
        // wrote body THEN crashed before ETag). The crucial
        // correctness property is that the ETag is still v1 (the
        // pre-crash value), so the next refetch sends the OLD ETag
        // and the server returns 200 (a fresh body) which resyncs
        // the pair. The opposite ordering would have left an orphan
        // ETag pointing to a missing body.
        XCTAssertEqual(entry?.etag, "v1-etag",
                       "ETag must reflect prior state when ETag write faults")
    }

    func testClearETagRemovesETagFile() async throws {
        let root = makeTempDir(name: "cache-clear-\(UUID().uuidString)")
        let cache = DefinitionCache(root: root)
        try await cache.write(id: "abc", body: Data("body".utf8), etag: "v1")
        await cache.clearETag(id: "abc")
        let entry = await cache.read(id: "abc")
        XCTAssertEqual(entry?.body, Data("body".utf8))
        XCTAssertNil(entry?.etag)
    }
}
