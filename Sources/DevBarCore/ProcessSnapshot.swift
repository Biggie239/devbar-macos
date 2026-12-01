import Foundation

/// One `ps` line: pid, start time (as `ps -o lstart=` prints it) and full command line.
public struct ProcessInfoLine: Sendable, Equatable {
    public let pid: Int32
    public let startedRaw: String
    public let command: String

    public var startedAt: Date? { ProcessSnapshot.parseStart(startedRaw) }
}

/// A point-in-time list of all processes, shared by the runner, queue and dev-server providers.
public struct ProcessSnapshot: Sendable {
    public let processes: [Int32: ProcessInfoLine]

    public init(processes: [Int32: ProcessInfoLine]) {
        self.processes = processes
    }

    public static func capture() async throws -> ProcessSnapshot {
        let result = try await CommandRunner.runChecked("/bin/ps", ["-axww", "-o", "pid=,lstart=,command="])
        return parse(result.stdoutText)
    }

    /// Parses `ps -axww -o pid=,lstart=,command=`. `lstart` is always 24 characters wide.
    public static func parse(_ text: String) -> ProcessSnapshot {
        var processes: [Int32: ProcessInfoLine] = [:]
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.drop { $0 == " " }
            guard let space = line.firstIndex(of: " "), let pid = Int32(line[..<space]) else { continue }
            let rest = line[line.index(after: space)...].drop { $0 == " " }
            guard rest.count >= 24 else { continue }
            let startEnd = rest.index(rest.startIndex, offsetBy: 24)
            let started = String(rest[..<startEnd])
            let command = rest[startEnd...].trimmingCharacters(in: .whitespaces)
            processes[pid] = ProcessInfoLine(pid: pid, startedRaw: normalize(started), command: command)
        }
        return ProcessSnapshot(processes: processes)
    }

    /// Collapses runs of whitespace so `Mon Nov  2 …` and `Mon Nov 2 …` compare equal.
    public static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func parseStart(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: normalize(raw))
    }

    /// True when `pid` is alive and (if given) still has the recorded start time,
    /// which guards against pid reuse.
    public func isAlive(_ pid: Int32, startedRaw: String? = nil) -> Bool {
        guard let process = processes[pid] else { return false }
        guard let startedRaw else { return true }
        return process.startedRaw == ProcessSnapshot.normalize(startedRaw)
    }
}
