import Foundation
import os

// Online surface of the survey SDK: ETag-cached definition fetch and
// idempotency-keyed response submission. All network failures resolve
// to nil returns / dropped submissions plus an os.Logger entry — no
// public method `throws`, no `try` at call sites.
//
// State distribution:
//   * `cache` is an actor — disk reads/writes for definitions
//     serialize there.
//   * `queue` is an actor — durable submission queue under
//     `Application Support/`. Replaces B's in-memory pending map.
//   * `pump` is an actor — single-flush-at-a-time invariant across
//     submit, network-satisfied, and foreground triggers.
//   * The `URLSession`, encoder/decoder, and base URL are immutable
//     after construction and freely shared.
public final class SurveyClient: @unchecked Sendable {
    internal static let logSubsystem = "com.gorillakit.survey.sdk"

    private let baseURL: URL
    private let apiKey: String?
    private let session: URLSession
    private let cache: DefinitionCache
    private let queue: ResponseQueue
    private let pump: FlushPump
    private let retryPolicy: RetryPolicy
    private let sleeper: Sleeper
    private let triggerSources: FlushTriggerSources?
    private let definitionLog = Logger(subsystem: SurveyClient.logSubsystem, category: "definition")
    private let submissionLog = Logger(subsystem: SurveyClient.logSubsystem, category: "submission")

    // Default init — uses an internal URLSession configured to
    // bypass the protocol cache (so the SDK's own ETag store is the
    // only cache) and starts the production reachability + foreground
    // listeners.
    //
    // `apiKey` is the project's key, sent as a bearer token with every
    // request. A gkit host that requires project keys refuses requests
    // without it; pass the publishable key (`gk_pub_…`).
    public convenience init(baseURL: URL, apiKey: String? = nil) {
        let session = URLSession(configuration: SurveyClient.makeDefaultConfiguration())
        self.init(baseURL: baseURL, urlSession: session, apiKey: apiKey)
    }

    // Test/advanced init — caller supplies a URLSession (must be
    // configured with `urlCache = nil` and
    // `requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData`,
    // or use `SurveyClient.makeDefaultConfiguration()` as the basis).
    public convenience init(baseURL: URL, urlSession: URLSession, apiKey: String? = nil) {
        self.init(
            baseURL: baseURL,
            apiKey: apiKey,
            urlSession: urlSession,
            cache: DefinitionCache(root: DefinitionCache.defaultRoot()),
            queue: ResponseQueue(rootDir: ResponseQueue.defaultRoot()),
            retryPolicy: .default,
            sleeper: SystemSleeper(),
            clock: SystemClock(),
            startListeners: true
        )
    }

    // Designated init — internal so tests can swap in a fault
    // injector for the cache, a custom queue root, a clock for the
    // debounce window, and skip the production listener wiring.
    internal init(
        baseURL: URL,
        apiKey: String? = nil,
        urlSession: URLSession,
        cache: DefinitionCache,
        queue: ResponseQueue,
        retryPolicy: RetryPolicy,
        sleeper: Sleeper,
        clock: Clock = SystemClock(),
        debounceInterval: TimeInterval = FlushPump.defaultDebounce,
        startListeners: Bool = false
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = urlSession
        self.cache = cache
        self.queue = queue
        self.retryPolicy = retryPolicy
        self.sleeper = sleeper

        // Build the per-entry submitter closure first; FlushPump owns
        // it strongly and SurveyClient owns the pump strongly. The
        // closure captures the ingredients it needs (session, baseURL,
        // retry policy, sleeper, logger) by value/copy — none capture
        // self, so there's no retain cycle.
        let session = urlSession
        let base = baseURL
        let key = apiKey
        let policy = retryPolicy
        let sleep = sleeper
        let log = self.submissionLog
        let submitter: EntrySubmitter = { entry in
            await SurveyClient.submitEntry(
                entry: entry,
                baseURL: base,
                apiKey: key,
                session: session,
                retryPolicy: policy,
                sleeper: sleep,
                logger: log
            )
        }
        self.pump = FlushPump(
            queue: queue,
            submitter: submitter,
            clock: clock,
            debounceInterval: debounceInterval
        )

        if startListeners {
            let sources = FlushTriggerSources(pump: pump)
            sources.start()
            self.triggerSources = sources
        } else {
            self.triggerSources = nil
        }
    }

    deinit {
        triggerSources?.cancel()
    }

    // URLSessionConfiguration with caching disabled. Use as the basis
    // for any caller-supplied session that wants ETag handling
    // delegated to this SDK.
    public static func makeDefaultConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpAdditionalHeaders = ["Accept": "application/json"]
        return cfg
    }

    // Returns the parsed definition if fresh-or-cached availability
    // succeeds. Returns nil if neither the network nor the local
    // cache can satisfy.
    public func loadDefinition(id: String) async -> SurveyDefinition? {
        let prep = await cache.prepare(id: id)
        let result = await fetchDefinition(id: id, etag: prep.etag, bodyPresent: prep.bodyPresent)
        switch result {
        case .ok(let body, let etag):
            try? await cache.write(id: id, body: body, etag: etag)
            return decodeDefinition(body)
        case .notModified:
            // Read the body NOW (after 304) — the file may have been
            // evicted between request-prep and response-handling.
            if let body = await cache.readBody(id: id), let def = decodeDefinition(body) {
                definitionLog.info("definition cache hit (304)")
                return def
            }
            await cache.clearETag(id: id)
            definitionLog.notice("304 with missing body; refetching fresh")
            let retry = await fetchDefinition(id: id, etag: nil, bodyPresent: false)
            if case .ok(let body, let etag) = retry {
                try? await cache.write(id: id, body: body, etag: etag)
                return decodeDefinition(body)
            }
            return nil
        case .clientError(let code, let problem):
            definitionLog.error("definition fetch hard-fail: \(code, privacy: .public) problem=\(problem ?? "-", privacy: .public)")
            return (await cache.readBody(id: id)).flatMap { decodeDefinition($0) }
        case .serverError(let code):
            definitionLog.notice("definition server error \(code, privacy: .public); falling back to cache")
            return (await cache.readBody(id: id)).flatMap { decodeDefinition($0) }
        case .transport(let urlError):
            definitionLog.notice("definition transport error \(urlError.code.rawValue, privacy: .public); falling back to cache")
            return (await cache.readBody(id: id)).flatMap { decodeDefinition($0) }
        }
    }

    // Persists `response` to the on-disk queue with a fresh
    // idempotency key, then drives one caller-side flush attempt.
    // Never throws: a queue-write failure is logged and the entry is
    // silently dropped (the only way a write fails is filesystem
    // exhaustion).
    public func submit(response: SurveyResponse) async {
        let key = UUID()
        do {
            try await queue.enqueue(response: response, idempotencyKey: key)
        } catch {
            submissionLog.error("submit enqueue failed: \(String(describing: error), privacy: .public); dropping")
            return
        }
        await pump.forceFlush()
    }

    // Best-effort caller-driven flush. Returns once the pump idles —
    // either because the queue is empty or because the batch hit a
    // transient give-up. Bypasses the trigger debounce.
    public func flush() async {
        await pump.forceFlush()
    }

    // Number of entries currently sitting in the durable queue. Public
    // so adapters can use "did the queue drain?" as a coarse observable
    // for submit success while submit/flush remain non-throwing.
    public func pendingCount() async -> Int {
        await queue.count()
    }

    // Test-only: directly invoke the debounced trigger path
    // (NWPathMonitor / foreground synthetic).
    internal func triggerPump() async {
        await pump.trigger()
    }

    // Test-only: read the pump's last-attempt timestamp.
    internal func pumpLastAttempt() async -> Date? {
        await pump.lastAttempt()
    }

    // MARK: - Definition fetch

    private enum FetchOutcome {
        case ok(body: Data, etag: String?)
        case notModified
        case clientError(code: Int, problem: String?)
        case serverError(code: Int)
        case transport(URLError)
    }

    private func fetchDefinition(id: String, etag: String?, bodyPresent: Bool) async -> FetchOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/definitions/\(id)"))
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag, bodyPresent {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        Self.authorize(&request, apiKey: apiKey)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .clientError(code: 0, problem: nil)
            }
            switch http.statusCode {
            case 200:
                let etag = http.value(forHTTPHeaderField: "ETag")
                return .ok(body: data, etag: etag)
            case 304:
                return .notModified
            case 500...599:
                return .serverError(code: http.statusCode)
            default:
                let problem = (http.value(forHTTPHeaderField: "Content-Type")?
                    .lowercased()
                    .contains("application/problem+json") ?? false)
                    ? decodeProblemCode(data)
                    : nil
                return .clientError(code: http.statusCode, problem: problem)
            }
        } catch let error as URLError {
            return .transport(error)
        } catch {
            return .clientError(code: 0, problem: nil)
        }
    }

    private func decodeDefinition(_ data: Data) -> SurveyDefinition? {
        do {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            return try dec.decode(SurveyDefinition.self, from: data)
        } catch {
            definitionLog.error("definition decode failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: - Per-entry submission

    // Per-entry retry/backoff loop. Static so the FlushPump's submitter
    // closure can call it without capturing `self` — the queue
    // lifetime decoupling matters because the closure is held for the
    // life of the pump (which is the life of the client).
    fileprivate static func submitEntry(
        entry: QueueEntry,
        baseURL: URL,
        apiKey: String?,
        session: URLSession,
        retryPolicy: RetryPolicy,
        sleeper: Sleeper,
        logger: Logger
    ) async -> EntrySubmitOutcome {
        let body: Data
        do {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            body = try enc.encode(entry.response)
        } catch {
            logger.error("submit encode failed: \(String(describing: error), privacy: .public)")
            return .hardFail
        }

        var attempt = 0
        while attempt < retryPolicy.maxAttempts {
            attempt += 1
            let outcome = await submitOnce(
                entry: entry,
                body: body,
                baseURL: baseURL,
                apiKey: apiKey,
                session: session
            )
            switch outcome {
            case .accepted:
                logger.info("submit accepted on attempt \(attempt, privacy: .public)")
                return .accepted
            case .duplicate:
                logger.notice("submit duplicate row; treating as success")
                return .duplicate
            case .idempotencyConflict:
                logger.error("submit idempotency conflict (SDK defect); dropping")
                return .idempotencyConflict
            case .hardFail(let status, let problem):
                logger.error("submit hard-fail \(status, privacy: .public) problem=\(problem ?? "-", privacy: .public); dropping")
                return .hardFail
            case .retriable(let status, let retryAfter):
                if attempt >= retryPolicy.maxAttempts {
                    logger.error("submit give-up after \(attempt, privacy: .public) attempts (status \(status, privacy: .public))")
                    return .giveUpTransient
                }
                let delay = retryAfter ?? retryPolicy.backoff(attempt: attempt)
                logger.notice("submit retry attempt=\(attempt, privacy: .public) status=\(status, privacy: .public) delay=\(delay, privacy: .public)")
                await sleeper.sleep(seconds: delay)
            case .transport(let urlError):
                if !RetryTrigger.isRetriable(urlError: urlError) {
                    logger.error("submit non-retriable transport \(urlError.code.rawValue, privacy: .public); dropping")
                    return .hardFail
                }
                if attempt >= retryPolicy.maxAttempts {
                    logger.error("submit give-up after \(attempt, privacy: .public) transport attempts (code \(urlError.code.rawValue, privacy: .public))")
                    return .giveUpTransient
                }
                let delay = retryPolicy.backoff(attempt: attempt)
                logger.notice("submit retry attempt=\(attempt, privacy: .public) transport=\(urlError.code.rawValue, privacy: .public) delay=\(delay, privacy: .public)")
                await sleeper.sleep(seconds: delay)
            }
        }
        // Loop falls through only if maxAttempts == 0 — defensive.
        return .giveUpTransient
    }

    // Sends the project key, when there is one, as a bearer token.
    private static func authorize(_ request: inout URLRequest, apiKey: String?) {
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
    }

    private enum SubmitOutcome {
        case accepted
        case duplicate
        case idempotencyConflict
        case hardFail(status: Int, problem: String?)
        case retriable(status: Int, retryAfter: TimeInterval?)
        case transport(URLError)
    }

    private static func submitOnce(
        entry: QueueEntry,
        body: Data,
        baseURL: URL,
        apiKey: String?,
        session: URLSession
    ) async -> SubmitOutcome {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/responses"))
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(entry.idempotencyKey.uuidString, forHTTPHeaderField: "Idempotency-Key")
        authorize(&request, apiKey: apiKey)
        request.httpBody = body

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .hardFail(status: 0, problem: nil)
            }
            let status = http.statusCode
            if (200..<300).contains(status) {
                return .accepted
            }
            let problem = decodeProblemCode(data)
            if status == 409 {
                switch problem {
                case "E_SURVEY_RESPONSE_DUPLICATE":
                    return .duplicate
                case "E_IDEMPOTENCY_CONFLICT":
                    return .idempotencyConflict
                default:
                    return .hardFail(status: 409, problem: problem)
                }
            }
            if RetryTrigger.isRetriable(status: status) {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { parseRetryAfter($0) }
                return .retriable(status: status, retryAfter: retryAfter)
            }
            return .hardFail(status: status, problem: problem)
        } catch let error as URLError {
            return .transport(error)
        } catch {
            return .hardFail(status: 0, problem: nil)
        }
    }

    private static func decodeProblemCode(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        return (try? JSONDecoder().decode(ProblemDocument.self, from: data))?.code
    }

    private func decodeProblemCode(_ data: Data) -> String? {
        SurveyClient.decodeProblemCode(data)
    }
}

// Sleep abstraction so retry-spacing tests don't have to wait real
// wall-clock seconds for the longer back-offs.
internal protocol Sleeper: Sendable {
    func sleep(seconds: TimeInterval) async
}

internal struct SystemSleeper: Sleeper {
    func sleep(seconds: TimeInterval) async {
        if seconds <= 0 { return }
        let nanos = UInt64(seconds * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanos)
    }
}
