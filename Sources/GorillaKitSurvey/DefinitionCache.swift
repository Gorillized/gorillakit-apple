import Foundation
import os

// File-system primitives DefinitionCache needs. Production wires this
// to FileManager + Data; tests inject a fault-injecting fake to
// exercise the partial-write/eviction paths.
internal protocol CacheFileSystem: Sendable {
    func read(_ url: URL) throws -> Data
    func write(_ data: Data, to url: URL) throws
    func remove(_ url: URL) throws
    func exists(_ url: URL) -> Bool
    func createDirectory(_ url: URL) throws
}

internal struct DefaultCacheFileSystem: CacheFileSystem {
    func read(_ url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    func write(_ data: Data, to url: URL) throws {
        // Atomic write: write to <url>.tmp then rename. Two separate
        // atomic operations (body, then ETag) so a crash between them
        // can leave (a) old body + old ETag (consistent prior state)
        // or (b) new body + old ETag — never new body + missing ETag
        // for an unrelated definition.
        let tmp = url.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try? FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    func remove(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: nil
        )
    }
}

// Disk-backed cache for survey definition response bodies and their
// ETag headers. Keyed by definition id; layout under `root/`:
//   <id>.json — last successful response body
//   <id>.etag — last seen ETag header
//
// Both files are written atomically (.tmp + rename). On read, an
// orphan ETag (body file missing — Caches eviction or partial-write
// race) is treated as no-cache: the SDK refetches without
// If-None-Match.
internal actor DefinitionCache {
    private let root: URL
    private let fs: CacheFileSystem
    private let logger = Logger(
        subsystem: SurveyClient.logSubsystem,
        category: "definition"
    )

    internal init(root: URL, fileSystem: CacheFileSystem = DefaultCacheFileSystem()) {
        self.root = root
        self.fs = fileSystem
    }

    internal struct Entry {
        let body: Data
        let etag: String?
    }

    // Snapshot used at request-prep time: returns the stored ETag
    // when (and only when) the body file is also present, plus a
    // bool the caller can use to gate the If-None-Match header. An
    // orphan ETag (eviction / partial write) is logged and reported
    // as no-cache.
    internal struct Prep {
        let etag: String?
        let bodyPresent: Bool
    }

    internal func prepare(id: String) -> Prep {
        let bodyExists = fs.exists(bodyURL(for: id))
        let etagExists = fs.exists(etagURL(for: id))
        if !bodyExists && etagExists {
            logger.info("orphan etag without body; refetching fresh")
            return Prep(etag: nil, bodyPresent: false)
        }
        guard bodyExists, etagExists else {
            return Prep(etag: nil, bodyPresent: bodyExists)
        }
        let etag = (try? fs.read(etagURL(for: id))).flatMap { String(data: $0, encoding: .utf8) }
        return Prep(etag: etag, bodyPresent: true)
    }

    // Reads the body file. Returns nil if the file is absent at the
    // moment of the call. Used post-304 to discover an eviction race
    // — the body may have been on disk at request-prep but gone by
    // the time the 304 lands.
    internal func readBody(id: String) -> Data? {
        let url = bodyURL(for: id)
        guard fs.exists(url) else { return nil }
        return try? fs.read(url)
    }

    // Convenience for tests that want to confirm a roundtrip; not
    // used by the production hot path.
    internal func read(id: String) -> Entry? {
        let body = readBody(id: id)
        let etag = (try? fs.read(etagURL(for: id))).flatMap { String(data: $0, encoding: .utf8) }
        guard let body else { return nil }
        return Entry(body: body, etag: etag)
    }

    // Writes body and (optionally) the ETag, body first. A crash
    // between the two writes leaves new-body + old-ETag, which on the
    // next refetch sends a stale If-None-Match — server replies 200
    // and the cache resyncs. The reverse (ETag-first) would risk an
    // orphan ETag without body, which is what `read` already
    // tolerates, but writing body-first keeps the steady-state
    // invariant tighter.
    internal func write(id: String, body: Data, etag: String?) throws {
        try ensureRoot()
        try fs.write(body, to: bodyURL(for: id))
        if let etag {
            try fs.write(Data(etag.utf8), to: etagURL(for: id))
        } else {
            try fs.remove(etagURL(for: id))
        }
    }

    // Used by the 304-with-evicted-body fallback: clear any stored
    // ETag so the retry sends a plain GET.
    internal func clearETag(id: String) {
        try? fs.remove(etagURL(for: id))
    }

    private func ensureRoot() throws {
        if !fs.exists(root) {
            try fs.createDirectory(root)
        }
    }

    private func bodyURL(for id: String) -> URL {
        root.appendingPathComponent("\(id).json")
    }

    private func etagURL(for id: String) -> URL {
        root.appendingPathComponent("\(id).etag")
    }

    // Default cache root under Library/Caches/gkit-survey/definitions.
    // Falls back to the temporary directory if Caches is unavailable
    // (sandboxed test environments).
    internal static func defaultRoot() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches
            .appendingPathComponent("gkit-survey", isDirectory: true)
            .appendingPathComponent("definitions", isDirectory: true)
    }
}
