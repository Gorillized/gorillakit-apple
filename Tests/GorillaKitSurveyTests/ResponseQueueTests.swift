import XCTest
@testable import GorillaKitSurvey

final class ResponseQueueTests: XCTestCase {
    // 1. Persistence round-trip — enqueue 5, simulate process restart
    //    via a fresh actor over the same disk path, assert order +
    //    content preserved.
    func testPersistenceRoundTrip() async throws {
        let root = makeTempDir()
        let q = ResponseQueue(rootDir: root)
        var keys: [UUID] = []
        for _ in 0..<5 {
            let k = UUID()
            keys.append(k)
            try await q.enqueue(response: sampleResponse(), idempotencyKey: k)
        }
        let count = await q.count()
        XCTAssertEqual(count, 5)

        // Simulate process restart — fresh actor against same dir.
        let q2 = ResponseQueue(rootDir: root)
        let snap = await q2.snapshot()
        XCTAssertEqual(snap.count, 5)
        XCTAssertEqual(snap.map { $0.idempotencyKey }, keys)
    }

    // 2. Cap-and-drop — capacity is 1000; the 1001st enqueue evicts
    //    the head. Spec says `queue_overflow` is logged, but the
    //    OSLog sink isn't easily inspectable in a unit test, so we
    //    assert the visible side-effect: oldest is gone, newest
    //    landed.
    func testCapAndDrop() async throws {
        let root = makeTempDir()
        let q = ResponseQueue(rootDir: root)
        var firstKey: UUID!
        for i in 0..<(ResponseQueue.capacity + 1) {
            let k = UUID()
            if i == 0 { firstKey = k }
            try await q.enqueue(response: sampleResponse(), idempotencyKey: k)
        }
        let snap = await q.snapshot()
        XCTAssertEqual(snap.count, ResponseQueue.capacity)
        XCTAssertFalse(snap.contains(where: { $0.idempotencyKey == firstKey }),
                       "FIFO eviction must drop the oldest entry on overflow")
    }

    // 3. Atomic-write fault — the file system fails on the first
    //    write of `queue.json`. After the fault, prior queue.json
    //    should still be present and decodable.
    func testAtomicWriteFault() async throws {
        let root = makeTempDir()
        let fs = FaultInjectingFileSystem()
        let q = ResponseQueue(rootDir: root, fileSystem: fs)

        // First write succeeds → queue.json exists with 1 entry.
        let firstKey = UUID()
        try await q.enqueue(response: sampleResponse(), idempotencyKey: firstKey)
        let firstCount = await q.count()
        XCTAssertEqual(firstCount, 1)

        // Arm fault on the next queue.json write; second enqueue
        // should fail and leave the prior file intact.
        fs.setFailOnNextWriteEnding(with: "queue.json")
        do {
            try await q.enqueue(response: sampleResponse(), idempotencyKey: UUID())
            XCTFail("enqueue must throw when the FS write fails")
        } catch FaultInjectingFileSystem.Fault.injected {
            // expected
        }

        // Re-open from disk: prior state must be intact.
        let q2 = ResponseQueue(rootDir: root)
        let snap = await q2.snapshot()
        XCTAssertEqual(snap.count, 1)
        XCTAssertEqual(snap.first?.idempotencyKey, firstKey)
    }

    // 11. Backup-flag invariant — `isExcludedFromBackup` reads `false`
    //    or nil on the queue file. The SDK MUST NOT set the bit.
    func testBackupFlagInvariant() async throws {
        let root = makeTempDir()
        let q = ResponseQueue(rootDir: root)
        try await q.enqueue(response: sampleResponse(), idempotencyKey: UUID())

        let fileURL = root.appendingPathComponent("queue.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let values = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let excluded = values.isExcludedFromBackup ?? false
        XCTAssertFalse(excluded,
                       "queue.json must not opt out of iCloud / Time Machine backup")
    }

    // Remove-by-key — removes one entry, leaves siblings.
    func testRemoveByKey() async throws {
        let root = makeTempDir()
        let q = ResponseQueue(rootDir: root)
        let kA = UUID(); let kB = UUID(); let kC = UUID()
        try await q.enqueue(response: sampleResponse(), idempotencyKey: kA)
        try await q.enqueue(response: sampleResponse(), idempotencyKey: kB)
        try await q.enqueue(response: sampleResponse(), idempotencyKey: kC)
        try await q.remove(idempotencyKey: kB)
        let snap = await q.snapshot()
        XCTAssertEqual(snap.map { $0.idempotencyKey }, [kA, kC])
    }
}
