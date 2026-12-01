import Foundation

/// The machine-wide xcodebuild queue kept by `~/.agents/bin/xcodebuild` and the XcodeBuildMCP hook.
/// Tickets are files named by an increasing number, containing `<pid> <lstart>`.
/// The first `slots` live tickets build; everyone behind them waits in order.
public enum BuildQueueProvider {
    public static let ticketsDirectory = NSHomeDirectory() + "/Library/Caches/agents-build-gate/tickets"
    public static let defaultSlots = 2

    public static func fetch(processes: ProcessSnapshot, slots: Int = defaultSlots) -> [BuildTicket] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ticketsDirectory)) ?? []
        let tickets: [(String, String)] = names.compactMap { name in
            guard name.allSatisfy(\.isNumber),
                  let data = FileManager.default.contents(atPath: "\(ticketsDirectory)/\(name)") else { return nil }
            return (name, String(decoding: data, as: UTF8.self))
        }
        return build(tickets: tickets, processes: processes, slots: slots)
    }

    /// Pure core of `fetch`, used by tests.
    public static func build(tickets: [(name: String, content: String)], processes: ProcessSnapshot, slots: Int) -> [BuildTicket] {
        let live: [(name: String, pid: Int32, started: String)] = tickets
            .sorted { $0.name < $1.name }
            .compactMap { ticket in
                let trimmed = ticket.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { return nil }
                let started = String(trimmed[trimmed.index(after: space)...])
                guard processes.isAlive(pid, startedRaw: started) else { return nil }
                return (ticket.name, pid, started)
            }
        return live.enumerated().map { index, ticket in
            let process = processes.processes[ticket.pid]
            return BuildTicket(
                ticket: ticket.name,
                pid: ticket.pid,
                summary: process.map { ProgramLabel.summary(of: $0, in: processes) } ?? summarize(""),
                startedAt: process?.startedAt,
                phase: index < slots ? .building : .waiting(position: index - slots + 1)
            )
        }
    }

    /// Short description of a queued command: scheme and project for xcodebuild.
    public static func summarize(_ command: String) -> String {
        let arguments = command.split(separator: " ").map(String.init)
        guard let tool = arguments.first else { return "Build" }
        if tool.hasSuffix("xcodebuild") {
            func value(after flag: String) -> String? {
                guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
                return arguments[index + 1]
            }
            let container = (value(after: "-workspace") ?? value(after: "-project"))
                .map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            let action = arguments.last { ["build", "test", "archive", "clean", "build-for-testing", "test-without-building"].contains($0) }
            let parts = [value(after: "-scheme") ?? container, action].compactMap { $0 }
            return parts.isEmpty ? "xcodebuild" : "xcodebuild · " + parts.joined(separator: " · ")
        }
        if command.contains("build-gate-mcp") {
            return "XcodeBuildMCP-Build"
        }
        return ProgramLabel.executable(tool)
    }
}
