import Foundation

/// Self-hosted GitHub Actions runners installed under the home folder.
public enum RunnerProvider {
    /// Finds runner folders: `~/actions-runner*` and their direct subfolders, wherever a `.runner` file exists.
    public static func discoverDirectories(home: String = NSHomeDirectory()) -> [String] {
        let fileManager = FileManager.default
        let top = (try? fileManager.contentsOfDirectory(atPath: home)) ?? []
        var candidates: [String] = []
        for name in top where name.hasPrefix("actions-runner") {
            let path = "\(home)/\(name)"
            candidates.append(path)
            let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
            candidates += children.filter { !$0.hasPrefix(".") && !$0.hasPrefix("_") }.map { "\(path)/\($0)" }
        }
        return candidates
            .filter { fileManager.fileExists(atPath: "\($0)/.runner") }
            .sorted()
    }

    public static func fetch(processes: ProcessSnapshot, home: String = NSHomeDirectory()) -> [LocalRunner] {
        discoverDirectories(home: home).compactMap { directory in
            guard let data = FileManager.default.contents(atPath: "\(directory)/.runner"),
                  let config = parseConfig(data) else { return nil }
            return LocalRunner(
                directory: directory,
                name: config.name,
                repositoryURL: config.url,
                state: state(for: directory, processes: processes),
                worker: worker(for: directory, processes: processes)
            )
        }
    }

    /// Parses the `.runner` JSON, which GitHub writes with a UTF-8 byte order mark.
    public static func parseConfig(_ data: Data) -> (name: String, url: URL?)? {
        struct Config: Decodable {
            let agentName: String
            let gitHubUrl: String?
        }
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let config = try? JSONDecoder().decode(Config.self, from: Data(bytes)) else { return nil }
        return (config.agentName, config.gitHubUrl.flatMap(URL.init(string:)).flatMap { LinkPolicy.isAllowed($0) ? $0 : nil })
    }

    /// Busy while a `Runner.Worker` runs from this folder, idle while only the listener runs.
    public static func state(for directory: String, processes: ProcessSnapshot) -> LocalRunner.State {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        let commands = processes.processes.values.map(\.command).filter { $0.hasPrefix(prefix) }
        if commands.contains(where: { $0.contains("Runner.Worker") }) { return .busy }
        if commands.contains(where: { $0.contains("Runner.Listener") }) { return .idle }
        return .offline
    }

    /// The `Runner.Worker` process doing the current work (pid plus start time). A new piece of work
    /// is a new worker, so this tells two runs on the same runner name apart.
    public static func worker(for directory: String, processes: ProcessSnapshot) -> ProcessIdentity? {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return processes.processes.values
            .filter { $0.command.hasPrefix(prefix) && $0.command.contains("Runner.Worker") }
            .min { $0.pid < $1.pid }
            .map { ProcessIdentity(pid: $0.pid, startedRaw: $0.startedRaw) }
    }
}
