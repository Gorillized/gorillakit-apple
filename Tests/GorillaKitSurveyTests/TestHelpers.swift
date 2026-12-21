import Foundation
@testable import GorillaKitSurvey

// Shared helpers across SurveyClient tests.

func makeSession() -> URLSession {
    let cfg = SurveyClient.makeDefaultConfiguration()
    cfg.protocolClasses = [URLProtocolStub.self] + (cfg.protocolClasses ?? [])
    return URLSession(configuration: cfg)
}

func makeClient(
    baseURL: URL = URL(string: "https://stub.test")!,
    apiKey: String? = nil,
    session: URLSession,
    cacheRoot: URL,
    queueRoot: URL? = nil,
    cacheFileSystem: CacheFileSystem = DefaultCacheFileSystem(),
    queueFileSystem: CacheFileSystem = DefaultCacheFileSystem(),
    retryPolicy: RetryPolicy = .default,
    sleeper: Sleeper = ImmediateSleeper(),
    clock: Clock = SystemClock(),
    debounceInterval: TimeInterval = FlushPump.defaultDebounce
) -> SurveyClient {
    let cache = DefinitionCache(root: cacheRoot, fileSystem: cacheFileSystem)
    let queue = ResponseQueue(rootDir: queueRoot ?? cacheRoot, fileSystem: queueFileSystem)
    return SurveyClient(
        baseURL: baseURL,
        apiKey: apiKey,
        urlSession: session,
        cache: cache,
        queue: queue,
        retryPolicy: retryPolicy,
        sleeper: sleeper,
        clock: clock,
        debounceInterval: debounceInterval,
        startListeners: false
    )
}

func makeTempDir(name: String = UUID().uuidString) -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("gkit-survey-tests", isDirectory: true)
        .appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func sampleDefinitionJSON(id: String, version: Int = 1) -> Data {
    let payload: [String: Any] = [
        "id": id,
        "project_id": "00000000-0000-0000-0000-000000000001",
        "version": version,
        "spec": ["title": "T", "questions": []],
        "created_at": "2026-01-02T03:04:05Z"
    ]
    return try! JSONSerialization.data(withJSONObject: payload)
}

func sampleResponse() -> SurveyResponse {
    SurveyResponse(
        answers: ["q1": .string("yes")],
        clientContext: nil,
        definitionId: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        projectId: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        respondentId: "user-1",
        version: 1
    )
}

// Sleep replacement that returns immediately — keeps retry tests
// deterministic by collapsing back-off intervals to zero. The
// wall-clock-aware variant lives in `RetryAfterRecorder` below for
// the Retry-After test that does need real elapsed time.
struct ImmediateSleeper: Sleeper {
    func sleep(seconds: TimeInterval) async {}
}

// Test clock with mutable `now` — drives the FlushPump debounce
// window deterministically. Tests serialize calls (start → advance →
// trigger), so an internal NSLock around `current` is sufficient.
final class TestClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }
}

// Records the per-call sleep request so a test can assert that the
// Retry-After header value was honored. Each call also actually
// sleeps so the wall-clock guarantee is observable end-to-end.
actor RecordingSleeper: Sleeper {
    private(set) var calls: [TimeInterval] = []

    func sleep(seconds: TimeInterval) async {
        calls.append(seconds)
        if seconds <= 0 { return }
        let nanos = UInt64(seconds * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanos)
    }

    func snapshot() -> [TimeInterval] { calls }
}

// File-system facade that injects a fault on the second
// per-id write. Used by the partial-write/atomic-write test to
// assert the cache stays in a consistent prior-state when the
// process dies between body and ETag rename.
final class FaultInjectingFileSystem: CacheFileSystem, @unchecked Sendable {
    enum Fault: Error { case injected }

    private let lock = NSLock()
    private var failOnSuffix: String?
    private var faulted = false
    private let fallback = DefaultCacheFileSystem()
    private(set) var writtenURLs: [URL] = []

    func setFailOnNextWriteEnding(with suffix: String) {
        lock.lock(); defer { lock.unlock() }
        failOnSuffix = suffix
        faulted = false
    }

    func read(_ url: URL) throws -> Data { try fallback.read(url) }
    func remove(_ url: URL) throws { try fallback.remove(url) }
    func exists(_ url: URL) -> Bool { fallback.exists(url) }
    func createDirectory(_ url: URL) throws { try fallback.createDirectory(url) }

    func write(_ data: Data, to url: URL) throws {
        var shouldFault = false
        lock.lock()
        if let suffix = failOnSuffix, !faulted, url.lastPathComponent.hasSuffix(suffix) {
            faulted = true
            shouldFault = true
        }
        writtenURLs.append(url)
        lock.unlock()
        if shouldFault {
            throw Fault.injected
        }
        try fallback.write(data, to: url)
    }
}
