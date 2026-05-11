import Foundation
import os

#if canImport(Network)
import Network
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// Outcome of a single per-entry submit. The pump treats `accepted`
// and `duplicate` as success (entry removed from the queue),
// `idempotencyConflict` and `hardFail` as drop-and-continue, and
// `giveUpTransient` as abort-the-batch.
internal enum EntrySubmitOutcome: Sendable {
    case accepted
    case duplicate
    case idempotencyConflict
    case hardFail
    case giveUpTransient
}

// Type-erased per-entry submit closure. Receives the persistent entry
// and returns the outcome of running the full retry/backoff loop on
// it. SurveyClient supplies the closure that captures its URLSession
// + retry policy; tests pass closures that simulate the protocol stub
// or the captive-portal scenario.
internal typealias EntrySubmitter = @Sendable (QueueEntry) async -> EntrySubmitOutcome

// Clock abstraction so the debounce window in FlushPumpTests doesn't
// have to wait 30s of wall-clock time. Production wires SystemClock.
internal protocol Clock: Sendable {
    func now() -> Date
}

internal struct SystemClock: Clock {
    func now() -> Date { Date() }
}

// FlushPump serializes flush attempts across NWPathMonitor satisfied
// transitions, app foreground/active notifications, and caller-driven
// `flush()`. Actor isolation guarantees one in-flight flush at a time.
//
// Trigger debounce (load-bearing on macOS): `didBecomeActive` fires
// on every Cmd-Tab return — far more often than iOS's
// `willEnterForeground`. The pump records `lastFlushAttemptedAt` and
// skips a `trigger()` call if less than `debounceInterval` (default
// 30s) has elapsed. `forceFlush()` is the manual / caller-driven
// path; it always runs and bumps `lastFlushAttemptedAt`.
//
// On any flush that runs, the pump iterates `queue.snapshot()` in
// FIFO order. For each entry it invokes the supplied EntrySubmitter:
//   .accepted | .duplicate          → remove + continue
//   .idempotencyConflict | .hardFail → remove + continue (log)
//   .giveUpTransient                 → ABORT batch (transport / 5xx
//                                       give-up — leaves remaining
//                                       entries for the next trigger).
//
// TODO(post-v1): forward `os.Logger` error events through `analytics`
// (Phase 4) or `errors` (Phase 8) once those modules expose a client-
// event ingest API. Tracked under T2.3 follow-ups.
internal actor FlushPump {
    internal static let defaultDebounce: TimeInterval = 30.0

    private let queue: ResponseQueue
    private let submitter: EntrySubmitter
    private let clock: Clock
    private let debounceInterval: TimeInterval
    private let logger = Logger(
        subsystem: SurveyClient.logSubsystem,
        category: "pump"
    )
    private var lastFlushAttemptedAt: Date?

    internal init(
        queue: ResponseQueue,
        submitter: @escaping EntrySubmitter,
        clock: Clock = SystemClock(),
        debounceInterval: TimeInterval = FlushPump.defaultDebounce
    ) {
        self.queue = queue
        self.submitter = submitter
        self.clock = clock
        self.debounceInterval = debounceInterval
    }

    // Debounced trigger — called by NWPathMonitor and foreground/
    // active notifications. Skipped if a flush was attempted within
    // `debounceInterval`.
    internal func trigger() async {
        let now = clock.now()
        if let last = lastFlushAttemptedAt, now.timeIntervalSince(last) < debounceInterval {
            logger.debug("trigger debounced")
            return
        }
        lastFlushAttemptedAt = now
        await runFlush()
    }

    // Caller-driven flush; bypasses debounce. Used by
    // `SurveyClient.flush()` and immediately after `submit()` so the
    // happy path lands inline.
    internal func forceFlush() async {
        lastFlushAttemptedAt = clock.now()
        await runFlush()
    }

    // For tests that need to inspect when the last flush attempt
    // landed. Wall-clock-derived comparisons go through this helper so
    // the test clock is the only source of truth.
    internal func lastAttempt() -> Date? {
        lastFlushAttemptedAt
    }

    private func runFlush() async {
        let entries = await queue.snapshot()
        if entries.isEmpty {
            return
        }
        for entry in entries {
            let outcome = await submitter(entry)
            switch outcome {
            case .accepted:
                try? await queue.remove(idempotencyKey: entry.idempotencyKey)
            case .duplicate:
                logger.notice("entry duplicate; treating as success")
                try? await queue.remove(idempotencyKey: entry.idempotencyKey)
            case .idempotencyConflict:
                logger.error("entry idempotency conflict; dropping (SDK defect) key=\(entry.idempotencyKey.uuidString, privacy: .public)")
                try? await queue.remove(idempotencyKey: entry.idempotencyKey)
            case .hardFail:
                logger.error("entry hard-fail; dropping key=\(entry.idempotencyKey.uuidString, privacy: .public)")
                try? await queue.remove(idempotencyKey: entry.idempotencyKey)
            case .giveUpTransient:
                logger.notice("transient give-up; aborting batch (entries remain in queue)")
                return
            }
        }
    }
}

// FlushTriggerSources owns the production-path NWPathMonitor + system
// notification observers. Production SurveyClient holds one of these;
// tests skip it and drive the pump directly. Lifetime: created once
// at SurveyClient init, deinit removes the observers.
//
// `cancel()` is idempotent so suite-level teardown / tests that
// construct multiple clients in sequence can release the listeners
// deterministically.
internal final class FlushTriggerSources: @unchecked Sendable {
    private let pump: FlushPump
    private let logger = Logger(
        subsystem: SurveyClient.logSubsystem,
        category: "pump"
    )

    #if canImport(Network)
    private let monitor: NWPathMonitor
    private let monitorQueue = DispatchQueue(label: "com.gorillakit.survey.sdk.pump.network")
    private var lastStatus: NWPath.Status?
    private let lastStatusLock = NSLock()
    #endif

    private var foregroundObserver: NSObjectProtocol?

    init(pump: FlushPump) {
        self.pump = pump
        #if canImport(Network)
        self.monitor = NWPathMonitor()
        #endif
    }

    func start() {
        #if canImport(Network)
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.handleNWPath(path)
        }
        monitor.start(queue: monitorQueue)
        #endif
        #if canImport(UIKit)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [pump] _ in
            Task { await pump.trigger() }
        }
        #elseif canImport(AppKit)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [pump] _ in
            Task { await pump.trigger() }
        }
        #endif
    }

    func cancel() {
        #if canImport(Network)
        monitor.cancel()
        #endif
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
            foregroundObserver = nil
        }
    }

    deinit {
        cancel()
    }

    #if canImport(Network)
    private func handleNWPath(_ path: NWPath) {
        // De-dup against repeats: only fire when the status transitions
        // INTO `.satisfied` from a non-satisfied prior state. The
        // initial path event also counts as a transition.
        var shouldFire = false
        lastStatusLock.lock()
        if path.status == .satisfied && lastStatus != .satisfied {
            shouldFire = true
        }
        lastStatus = path.status
        lastStatusLock.unlock()
        if shouldFire {
            Task { [pump] in
                await pump.trigger()
            }
        }
    }
    #endif
}
