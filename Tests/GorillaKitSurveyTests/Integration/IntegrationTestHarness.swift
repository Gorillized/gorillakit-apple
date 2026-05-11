import Foundation
import XCTest

#if os(macOS)

// IntegrationTestHarness wraps the Go-side `testenv` binary that boots
// a real Postgres + gkit-survey on a random port. The Make target
// `swift-integration` builds the Go binary and exports `TESTENV_BIN`
// to point at it; tests instantiate the harness which launches the
// process, parses the first stdout line for the bring-up JSON, and
// exposes the discovered baseURL / projectID / definitionID / apiKey.
//
// Lifetime: one harness per XCTestCase. `start()` blocks until the
// JSON line lands. `shutdown()` (called from tearDown) closes stdin —
// the testenv binary tears down Postgres + the server on EOF.
final class IntegrationTestHarness {
    struct BringUp: Decodable {
        let baseURL: String
        let projectID: String
        let definitionID: String
        let apiKey: String
    }

    private let process: Process
    private let stdoutPipe: Pipe
    private let stdinPipe: Pipe
    private let stderrPipe: Pipe
    private(set) var bringUp: BringUp?

    init() throws {
        guard let binPath = ProcessInfo.processInfo.environment["TESTENV_BIN"] else {
            throw IntegrationHarnessError.missingTestenvBin
        }
        guard FileManager.default.isExecutableFile(atPath: binPath) else {
            throw IntegrationHarnessError.testenvBinNotExecutable(binPath)
        }
        self.process = Process()
        self.process.executableURL = URL(fileURLWithPath: binPath)
        self.stdoutPipe = Pipe()
        self.stdinPipe = Pipe()
        self.stderrPipe = Pipe()
        self.process.standardOutput = stdoutPipe
        self.process.standardInput = stdinPipe
        self.process.standardError = stderrPipe
    }

    func start(timeout: TimeInterval = 90) throws -> BringUp {
        try process.run()

        // Read until newline or timeout. testenv emits exactly one
        // JSON line on stdout once it's listening.
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = Data()
        let handle = stdoutPipe.fileHandleForReading
        while Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty {
                if !process.isRunning {
                    throw IntegrationHarnessError.testenvExited(stderr: drainStderr())
                }
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            buffer.append(chunk)
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.prefix(upTo: nl)
                let dec = JSONDecoder()
                let parsed = try dec.decode(BringUp.self, from: Data(line))
                bringUp = parsed
                return parsed
            }
        }
        throw IntegrationHarnessError.bringUpTimeout(stderr: drainStderr())
    }

    func shutdown(timeout: TimeInterval = 30) {
        do {
            try stdinPipe.fileHandleForWriting.close()
        } catch {
            // best-effort
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        }
    }

    private func drainStderr() -> String {
        let data = stderrPipe.fileHandleForReading.availableData
        return String(data: data, encoding: .utf8) ?? ""
    }
}

enum IntegrationHarnessError: Error, CustomStringConvertible {
    case missingTestenvBin
    case testenvBinNotExecutable(String)
    case bringUpTimeout(stderr: String)
    case testenvExited(stderr: String)

    var description: String {
        switch self {
        case .missingTestenvBin:
            return "TESTENV_BIN env var is not set; run `make swift-integration` to build & export it"
        case .testenvBinNotExecutable(let path):
            return "TESTENV_BIN=\(path) is not an executable file"
        case .bringUpTimeout(let stderr):
            return "testenv did not emit a bring-up JSON line within timeout (stderr=\(stderr))"
        case .testenvExited(let stderr):
            return "testenv exited before printing bring-up line (stderr=\(stderr))"
        }
    }
}

#endif
