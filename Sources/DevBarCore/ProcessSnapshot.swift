import Foundation

/// One `ps` line: pid, parent pid, start time (as `ps -o lstart=` prints it) and full command line.
public struct ProcessInfoLine: Sendable, Equatable {
    public let pid: Int32
    /// Parent process id (0 when unknown).
    public let ppid: Int32
    public let startedRaw: String
    public let command: String

    public init(pid: Int32, ppid: Int32 = 0, startedRaw: String, command: String) {
        self.pid = pid
        self.ppid = ppid
        self.startedRaw = startedRaw
        self.command = command
    }

    public var startedAt: Date? { ProcessSnapshot.parseStart(startedRaw) }
}

/// A point-in-time list of all processes, shared by the runner, queue and dev-server providers.
public struct ProcessSnapshot: Sendable {
    public let processes: [Int32: ProcessInfoLine]

    public init(processes: [Int32: ProcessInfoLine]) {
        self.processes = processes
    }

    public static func capture() async throws -> ProcessSnapshot {
        let result = try await CommandRunner.runChecked("/bin/ps", ["-axww", "-o", "pid=,ppid=,lstart=,command="])
        return parse(result.stdoutText)
    }

    /// Parses `ps -axww -o pid=,ppid=,lstart=,command=`. `lstart` is always 24 characters wide.
    public static func parse(_ text: String) -> ProcessSnapshot {
        var processes: [Int32: ProcessInfoLine] = [:]
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.drop { $0 == " " }
            guard let space = line.firstIndex(of: " "), let pid = Int32(line[..<space]) else { continue }
            let afterPid = line[line.index(after: space)...].drop { $0 == " " }
            guard let space2 = afterPid.firstIndex(of: " "), let ppid = Int32(afterPid[..<space2]) else { continue }
            let rest = afterPid[afterPid.index(after: space2)...].drop { $0 == " " }
            guard rest.count >= 24 else { continue }
            let startEnd = rest.index(rest.startIndex, offsetBy: 24)
            let started = String(rest[..<startEnd])
            let command = rest[startEnd...].trimmingCharacters(in: .whitespaces)
            processes[pid] = ProcessInfoLine(pid: pid, ppid: ppid, startedRaw: normalize(started), command: command)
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

    /// `roots` and every process below them (children, grandchildren, …). A link counts only if the
    /// parent started no later than the child: otherwise the parent's pid was reused and the link
    /// says nothing. A process with an unreadable start time is followed (a larger set can only
    /// refuse more); callers that need proof check `startedAt` of every member.
    public func subtree(of roots: [ProcessInfoLine]) -> [ProcessInfoLine] {
        var children: [Int32: [ProcessInfoLine]] = [:]
        for process in processes.values where process.ppid != process.pid { children[process.ppid, default: []].append(process) }
        var result = roots
        var seen = Set(roots.map(\.pid))
        var queue = roots
        while let parent = queue.popLast() {
            for child in children[parent.pid] ?? [] where seen.insert(child.pid).inserted {
                // A child that provably started before its parent is a pid-reuse artifact, not a child.
                // An unreadable start time is followed anyway: a larger identity can only refuse more.
                if let childStart = child.startedAt, let parentStart = parent.startedAt, childStart < parentStart {
                    seen.remove(child.pid)
                    continue
                }
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }
}
