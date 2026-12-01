import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

public enum CommandError: LocalizedError, Sendable {
    case notFound(String)
    case failed(command: String, status: Int32, message: String)
    case timedOut(String)

    /// Stable, non-sensitive label for logs; the description may contain repository names or paths.
    public var category: String {
        switch self {
        case .notFound: "not-found"
        case .failed: "failed"
        case .timedOut: "timed-out"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notFound(let tool):
            "\(tool) wurde nicht gefunden."
        case .failed(let command, let status, let message):
            message.isEmpty ? "\(command) ist fehlgeschlagen (Code \(status))." : message
        case .timedOut(let command):
            "\(command) hat nicht rechtzeitig geantwortet."
        }
    }
}

/// Runs command-line tools off the main thread with a timeout.
public enum CommandRunner {
    /// Search path for tools; GUI apps do not inherit the login shell's PATH.
    public static let searchPath = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"
    ]

    public static func locate(_ tool: String) -> String? {
        searchPath
            .map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs `executable` and returns its output. A non-zero exit status is not an error here;
    /// use `runChecked` when it should be.
    ///
    /// Every wait is bounded: after `timeout` the process gets SIGTERM, after `killGrace` more
    /// SIGKILL. Output is read until both pipes close, but at most `drainGrace` after the process
    /// ended, because a child it left behind can keep the pipes open indefinitely.
    public static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval = 15,
        killGrace: TimeInterval = 2,
        drainGrace: TimeInterval = 1
    ) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = searchPath.joined(separator: ":")
                environment["GH_PROMPT_DISABLED"] = "1"
                environment["NO_COLOR"] = "1"
                process.environment = environment
                process.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                // Both pipes are drained concurrently so a full pipe cannot block the child.
                let output = OutputCollector()
                let drained = DispatchGroup()
                for (pipe, stream) in [(outPipe, OutputCollector.Stream.out), (errPipe, .err)] {
                    drained.enter()
                    pipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            if output.markClosed(stream) { drained.leave() }
                        } else {
                            output.append(chunk, to: stream)
                        }
                    }
                }
                let stopReading = {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                }

                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }

                do {
                    try process.run()
                } catch {
                    stopReading()
                    continuation.resume(throwing: CommandError.notFound(executable))
                    return
                }

                var timedOut = false
                if exited.wait(timeout: .now() + timeout) == .timedOut {
                    timedOut = true
                    process.terminate()
                    if exited.wait(timeout: .now() + killGrace) == .timedOut {
                        kill(process.processIdentifier, SIGKILL)
                        _ = exited.wait(timeout: .now() + killGrace)
                    }
                }
                _ = drained.wait(timeout: .now() + drainGrace)
                stopReading()

                if timedOut {
                    continuation.resume(throwing: CommandError.timedOut(([executable] + arguments).joined(separator: " ")))
                } else {
                    let (out, err) = output.snapshot()
                    continuation.resume(returning: CommandResult(status: process.terminationStatus, stdout: out, stderr: err))
                }
            }
        }
    }

    public static func runChecked(_ executable: String, _ arguments: [String], timeout: TimeInterval = 15) async throws -> CommandResult {
        let result = try await run(executable, arguments, timeout: timeout)
        guard result.status == 0 else {
            let name = URL(fileURLWithPath: executable).lastPathComponent
            throw CommandError.failed(
                command: name,
                status: result.status,
                message: result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return result
    }
}

/// Output of both pipes, written by their readability handlers and read once at the end.
private final class OutputCollector: @unchecked Sendable {
    enum Stream { case out, err }

    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var closed: Set<Stream> = []

    func append(_ chunk: Data, to stream: Stream) {
        lock.withLock {
            switch stream {
            case .out: out.append(chunk)
            case .err: err.append(chunk)
            }
        }
    }

    /// True the first time `stream` reports end of file, so the drain group is left exactly once.
    func markClosed(_ stream: Stream) -> Bool {
        lock.withLock { closed.insert(stream).inserted }
    }

    func snapshot() -> (Data, Data) {
        lock.withLock { (out, err) }
    }
}
