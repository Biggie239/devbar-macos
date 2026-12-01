import Foundation

/// Developer processes (node, bun, python, …) listening on local TCP ports.
public enum DevServerProvider {
    /// `lsof` truncates command names to 9 characters, so these are prefixes.
    public static let developerCommandPrefixes = [
        "node", "bun", "deno", "python", "Python", "ruby", "php", "java", "dotnet", "hugo", "beam.smp", "puma", "uvicorn", "gunicorn"
    ]
    /// Command-line fragments of tools that use node or python internally but are not dev servers.
    public static let excludedCommandFragments = [
        "/.claude/", "Claude.app", "Cursor.app", "Visual Studio Code.app", "T3 Code", "/.codex/", "mcp-server", "xcodebuildmcp"
    ]

    public struct Listener: Sendable, Equatable {
        public let pid: Int32
        public let command: String
        public let port: Int
    }

    public static func fetch(processes: ProcessSnapshot) async throws -> [DevServer] {
        let result = try await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
        let listeners = parseListeners(try listenerOutput(result)).filter { isDeveloperProcess($0, processes: processes) }
        let pids = Array(Set(listeners.map(\.pid))).sorted()
        let directories = pids.isEmpty ? [:] : await workingDirectories(of: pids)
        return group(listeners, processes: processes, directories: directories)
    }

    /// lsof exits 1 without output or diagnostics when nothing listens: an empty list.
    /// Any other failure, or a diagnostic on stderr, is an error, not "no servers".
    public static func listenerOutput(_ result: CommandResult) throws -> String {
        let diagnostic = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status == 0 || (result.status == 1 && result.stdout.isEmpty && diagnostic.isEmpty) {
            return result.stdoutText
        }
        throw CommandError.failed(command: "lsof", status: result.status, message: diagnostic)
    }

    /// Parses `lsof -F pcn` output: `p<pid>`, `c<command>`, then `f…`/`n<address>:<port>` per socket.
    public static func parseListeners(_ text: String) -> [Listener] {
        var listeners: [Listener] = []
        var pid: Int32?
        var command = ""
        for line in text.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = line.dropFirst()
            switch tag {
            case "p":
                pid = Int32(value)
                command = ""
            case "c":
                command = String(value)
            case "n":
                guard let pid, let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else { continue }
                let listener = Listener(pid: pid, command: command, port: port)
                if !listeners.contains(listener) { listeners.append(listener) }
            default:
                continue
            }
        }
        return listeners
    }

    public static func isDeveloperProcess(_ listener: Listener, processes: ProcessSnapshot) -> Bool {
        guard developerCommandPrefixes.contains(where: { listener.command.hasPrefix($0) }) else { return false }
        let commandLine = processes.processes[listener.pid]?.command ?? ""
        return !excludedCommandFragments.contains { commandLine.contains($0) }
    }

    public static func group(_ listeners: [Listener], processes: ProcessSnapshot, directories: [Int32: String]) -> [DevServer] {
        Dictionary(grouping: listeners, by: \.pid)
            .map { pid, sockets in
                let commandLine = processes.processes[pid]?.command ?? sockets[0].command
                return DevServer(
                    pid: pid,
                    processName: sockets[0].command,
                    ports: Array(Set(sockets.map(\.port))).sorted(),
                    project: directories[pid].map { URL(fileURLWithPath: $0).lastPathComponent },
                    commandLine: compactCommand(abbreviateHome(commandLine)),
                    startedRaw: processes.processes[pid]?.startedRaw ?? ""
                )
            }
            .sorted { ($0.primaryPort ?? 0) < ($1.primaryPort ?? 0) }
    }

    /// Working directory per pid, used to name the project a server belongs to.
    static func workingDirectories(of pids: [Int32]) async -> [Int32: String] {
        let list = pids.map(String.init).joined(separator: ",")
        guard let result = try? await CommandRunner.run("/usr/sbin/lsof", ["-a", "-p", list, "-d", "cwd", "-Fpn"]) else { return [:] }
        var directories: [Int32: String] = [:]
        var pid: Int32?
        for line in result.stdoutText.split(separator: "\n") {
            if line.hasPrefix("p") { pid = Int32(line.dropFirst()) }
            if line.hasPrefix("n"), let pid { directories[pid] = String(line.dropFirst()) }
        }
        return directories
    }

    /// Shows the executable by name only: `/…/bin/python3 -m http.server` → `python3 -m http.server`.
    public static func compactCommand(_ command: String) -> String {
        guard let first = command.split(separator: " ", maxSplits: 1).first, first.contains("/") else { return command }
        let rest = command.dropFirst(first.count)
        return URL(fileURLWithPath: String(first)).lastPathComponent + rest
    }

    public static func abbreviateHome(_ text: String, home: String = NSHomeDirectory()) -> String {
        text.replacingOccurrences(of: home, with: "~")
    }

    /// Asks the process to end (SIGTERM), so dev servers can shut down cleanly.
    /// Refuses when the pid now belongs to a different process than the one shown.
    /// `server` must be the value the user confirmed, not a later refresh of the same row.
    public static func stop(
        _ server: DevServer,
        snapshot: @Sendable () async throws -> ProcessSnapshot = { try await ProcessSnapshot.capture() },
        signal: @Sendable (Int32, Int32) -> Int32 = { kill($0, $1) }
    ) async throws {
        let current = try await snapshot()
        guard !server.startedRaw.isEmpty, current.isAlive(server.pid, startedRaw: server.startedRaw) else {
            throw CommandError.failed(command: "kill", status: 0, message: String(localized: "Der Server läuft nicht mehr."))
        }
        if signal(server.pid, SIGTERM) != 0 {
            throw CommandError.failed(command: "kill", status: errno, message: String(cString: strerror(errno)))
        }
    }
}
