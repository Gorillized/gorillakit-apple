import Foundation
import os

// On-disk queue entry. Mirrors the wire shape from the issue: the
// idempotency key (so retries reuse it byte-for-byte across process
// restarts), the SurveyResponse payload, the enqueue timestamp, and a
// per-entry attempt counter.
internal struct QueueEntry: Codable, Sendable {
    let idempotencyKey: UUID
    let response: SurveyResponse
    let queuedAt: Date
    var attempts: Int

    private enum CodingKeys: String, CodingKey {
        case idempotencyKey = "idempotency_key"
        case response
        case queuedAt = "queued_at"
        case attempts
    }
}

// Container persisted as `queue.json`. `version` is reserved for a
// future on-disk migration; v1 is the only shape today.
internal struct QueueFile: Codable, Sendable {
    let version: Int
    var entries: [QueueEntry]

    static let currentVersion = 1
}

// Durable, FIFO submission queue backed by a single JSON file at
// `Application Support/com.gorillakit.survey.sdk/queue.json` on iOS
// and macOS. Capacity is 1000 entries; on overflow, the oldest is
// evicted and an error is logged with the dropped key.
//
// Atomic write: every mutation writes to `<file>.tmp` then renames
// (rename is atomic on APFS and HFS+). A SIGKILL between write and
// rename leaves the prior `queue.json` intact.
//
// Backup: this file does NOT set `URLResourceKey.isExcludedFromBackupKey`.
// Survival across reinstall is best-effort and depends on iCloud
// Backup / Time Machine being enabled and a restore actually being
// performed — the on-disk path is included by default.
//
// TODO(post-v1): forward `os.Logger` error events through `analytics`
// (Phase 4) or `errors` (Phase 8) once those modules expose a client-
// event ingest API. Tracked under T2.3 follow-ups.
internal actor ResponseQueue {
    internal static let capacity = 1000

    private let fileURL: URL
    private let fs: CacheFileSystem
    private let logger = Logger(
        subsystem: SurveyClient.logSubsystem,
        category: "queue"
    )

    internal init(rootDir: URL, fileSystem: CacheFileSystem = DefaultCacheFileSystem()) {
        self.fileURL = rootDir.appendingPathComponent("queue.json")
        self.fs = fileSystem
    }

    // Append `response` to the tail with the supplied idempotency key.
    // If the queue already holds `capacity` entries, the head is dropped
    // (FIFO eviction) and `queue_overflow` is logged at .error level
    // with the dropped entry's idempotency key.
    internal func enqueue(response: SurveyResponse, idempotencyKey: UUID, now: Date = Date()) throws {
        var file = load()
        let entry = QueueEntry(
            idempotencyKey: idempotencyKey,
            response: response,
            queuedAt: now,
            attempts: 0
        )
        file.entries.append(entry)
        if file.entries.count > Self.capacity {
            let dropped = file.entries.removeFirst()
            logger.error("queue_overflow dropped=\(dropped.idempotencyKey.uuidString, privacy: .public)")
        }
        try persist(file)
    }

    // FIFO snapshot of currently-queued entries. The pump iterates this
    // and calls `remove` per acceptance.
    internal func snapshot() -> [QueueEntry] {
        load().entries
    }

    internal func count() -> Int {
        load().entries.count
    }

    // Removes the entry with the given key, if present. Idempotent —
    // a double-remove (e.g. duplicate-row 409 + concurrent flush) is a
    // no-op.
    internal func remove(idempotencyKey: UUID) throws {
        var file = load()
        guard let idx = file.entries.firstIndex(where: { $0.idempotencyKey == idempotencyKey }) else {
            return
        }
        file.entries.remove(at: idx)
        try persist(file)
    }

    internal func incrementAttempts(idempotencyKey: UUID) throws {
        var file = load()
        guard let idx = file.entries.firstIndex(where: { $0.idempotencyKey == idempotencyKey }) else {
            return
        }
        file.entries[idx].attempts += 1
        try persist(file)
    }

    // No in-memory cache: every load reads fresh from disk. Two
    // ResponseQueue actors pointing at the same file path therefore
    // see each other's writes immediately — required so the SDK and
    // its consumers (or two test instances sharing a queue dir) can't
    // diverge on cached state.
    private func load() -> QueueFile {
        guard fs.exists(fileURL) else {
            return QueueFile(version: QueueFile.currentVersion, entries: [])
        }
        do {
            let data = try fs.read(fileURL)
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return try dec.decode(QueueFile.self, from: data)
        } catch {
            logger.error("queue load failed: \(String(describing: error), privacy: .public); returning empty view")
            return QueueFile(version: QueueFile.currentVersion, entries: [])
        }
    }

    private func persist(_ file: QueueFile) throws {
        try ensureDir()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        let data = try enc.encode(file)
        try fs.write(data, to: fileURL)
    }

    private func ensureDir() throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fs.exists(dir) {
            try fs.createDirectory(dir)
        }
    }

    // Default queue directory under `Application Support/`. Falls back
    // to the temporary directory in sandboxed test environments where
    // Application Support is unavailable.
    internal static func defaultRoot() -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("com.gorillakit.survey.sdk", isDirectory: true)
    }
}
