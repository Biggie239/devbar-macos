import Foundation

/// Names the program that is really running behind a process, instead of the shell or launcher
/// (`zsh`, `-zsh`, `env`, `nohup`, `caffeinate`, `sudo`, …) that happens to carry its command line.
///
/// The evidenced launcher forms are read explicitly (their options and option values). Whenever the
/// text is ambiguous (`cd x && …`, quotes, a path with spaces), the label is taken from a plausible
/// child process, and otherwise from the launcher's own name; guessing a word is never an option.
public enum ProgramLabel {
    public static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh"]
    public static let wrappers: Set<String> = ["env", "nohup", "caffeinate", "sudo", "exec", "command", "nice", "time", "timeout"]
    /// Known coding agents by executable name.
    public static let agents: [String: String] = ["claude": "Claude Code", "codex": "Codex", "gemini": "Gemini CLI"]
    /// Runtimes that start a script; the script's name decides whether it is a known agent.
    private static let runtimes: Set<String> = ["node", "bun"]
    /// Search depth below a shell when it has no usable command line of its own.
    static let maxDescendantDepth = 4

    /// Options of each launcher that take a value in the next word (`sudo -u USER`, `env -u NAME`).
    private static let valueOptions: [String: Set<String>] = [
        "env": ["-u", "-C", "-S", "-P", "--unset", "--chdir"],
        "sudo": ["-u", "-g", "-C", "-D", "-h", "-p", "-R", "-r", "-t", "-T", "-U", "--user", "--group"],
        "caffeinate": ["-t", "-w"],
        "nice": ["-n"],
        "timeout": ["-s", "-k"],
        "exec": ["-a"]
    ]
    /// Launchers that take plain positional words before the program (`timeout 5 tool`).
    private static let positionalWords: [String: Int] = ["timeout": 1]
    /// Launchers that accept `NAME=value` assignments before the program.
    private static let acceptsAssignments: Set<String> = ["env", "sudo"]
    /// Shell options that take a value.
    private static let shellValueOptions: Set<String> = ["-o", "+o", "--rcfile", "--init-file"]
    /// Words that start a shell statement rather than naming a program.
    private static let shellStatements: Set<String> = [
        "cd", "export", "source", ".", "set", "eval", "if", "for", "while", "case", "pushd", "popd", "unset",
        "alias", "trap", "ulimit", "umask", "[", "[[", "{", "(", "!"
    ]
    private static let shellMetacharacters: [Character] = ["&", ";", "|", "'", "\"", "`", "$", "(", ")", "{", "}", "<", ">", "\\", "*", "?", "~"]

    /// Executable name of a command token: no directory, no login-shell dash (`-zsh` → `zsh`).
    public static func executable(_ token: String) -> String {
        var name = URL(fileURLWithPath: token).lastPathComponent
        if name.hasPrefix("-") { name.removeFirst() }
        return name
    }

    /// True for shells and for launchers that only start another program.
    public static func isWrapper(_ command: String) -> Bool {
        guard let first = tokens(command).first else { return false }
        let name = executable(first)
        return shells.contains(name) || wrappers.contains(name)
    }

    public static func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// The command line of the program actually running, or nil when only a shell or launcher is
    /// known (or its text is ambiguous and no plausible child exists).
    ///
    /// The command line decides first, read launcher by launcher; only a shell or launcher without
    /// a usable program word (a login shell, ambiguous text) falls back to the nearest child. The
    /// command line goes first because a script that waits (like the build gate) spawns helper
    /// processes such as `sleep`, which are not what runs.
    public static func resolvedCommand(
        of process: ProcessInfoLine,
        in snapshot: ProcessSnapshot,
        exists: (String) -> Bool = fileExists
    ) -> String? {
        guard isWrapper(process.command) else { return process.command }
        let parts = tokens(process.command)
        if case .program(let index) = unwrap(parts, at: 0, exists: exists) {
            return parts[index...].joined(separator: " ")
        }
        return descendantChain(of: process, in: snapshot)?.last?.command
    }

    /// Short label of the real program: known agents by name, `xcodebuild` with scheme and action,
    /// otherwise the executable name. The launcher's name appears only when nothing better is found.
    public static func summary(of process: ProcessInfoLine, in snapshot: ProcessSnapshot, exists: (String) -> Bool = fileExists) -> String {
        describe(command: resolvedCommand(of: process, in: snapshot, exists: exists) ?? process.command)
    }

    public static func describe(command: String) -> String {
        let parts = tokens(command)
        guard let first = parts.first else { return BuildQueueProvider.summarize(command) }
        var name = executable(first)
        if runtimes.contains(name), let script = parts.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            name = executable(script)
        }
        if let agent = agents[name.lowercased()] { return agent }
        return BuildQueueProvider.summarize(command)
    }

    /// Among processes that all name the same device, a real program beats a shell or launcher;
    /// otherwise the oldest by pid.
    public static func preferred(_ candidates: [ProcessInfoLine]) -> ProcessInfoLine? {
        let sorted = candidates.sorted { $0.pid < $1.pid }
        return sorted.first { !isWrapper($0.command) } ?? sorted.first
    }

    // MARK: - Reading launcher command lines

    enum Unwrapped: Equatable {
        /// The real program starts at this word.
        case program(Int)
        /// No program word (a login shell, `caffeinate -i`).
        case none
        /// The text could mean several things.
        case ambiguous
    }

    static func tokens(_ command: String) -> [String] {
        command.split(separator: " ").map(String.init)
    }

    /// `index` is a shell or launcher; finds the word where the program it starts begins.
    static func unwrap(_ parts: [String], at index: Int, exists: (String) -> Bool) -> Unwrapped {
        let name = executable(parts[index])
        if shells.contains(name) { return unwrapShell(parts, after: index, exists: exists) }
        guard wrappers.contains(name) else { return programWord(parts, at: index, exists: exists) }
        var i = index + 1
        var positional = positionalWords[name] ?? 0
        let takesValue = valueOptions[name] ?? []
        var optionsEnded = false
        while i < parts.count {
            let word = parts[i]
            if !optionsEnded, word == "--" {
                // Ends the options only; required words (`timeout -- 5 tool`) and assignments still follow.
                optionsEnded = true
                i += 1
            } else if !optionsEnded, word.hasPrefix("-"), word.count > 1 {
                i += takesValue.contains(word) ? 2 : 1
            } else if acceptsAssignments.contains(name), isAssignment(word) {
                i += 1
            } else if positional > 0 {
                positional -= 1
                i += 1
            } else {
                break
            }
        }
        guard i < parts.count else { return .none }
        let next = executable(parts[i])
        if shells.contains(next) || wrappers.contains(next) { return unwrap(parts, at: i, exists: exists) }
        return programWord(parts, at: i, exists: exists)
    }

    /// `zsh -c <command text>` or `bash <script> …`. A login shell has neither.
    private static func unwrapShell(_ parts: [String], after index: Int, exists: (String) -> Bool) -> Unwrapped {
        var i = index + 1
        while i < parts.count {
            let word = parts[i]
            if word == "--" { i += 1; break }
            guard word.hasPrefix("-") || word.hasPrefix("+"), word.count > 1 else { break }
            if !word.hasPrefix("--"), word.hasPrefix("-"), word.dropFirst().contains("c") {
                // `-c`, `-lc`, `-ic`: everything after is the command text.
                let text = Array(parts[(i + 1)...])
                guard let first = text.first, isSimple(text) else { return text.isEmpty ? .none : .ambiguous }
                if shells.contains(executable(first)) || wrappers.contains(executable(first)) {
                    let inner = unwrap(text, at: 0, exists: exists)
                    if case .program(let offset) = inner { return .program(i + 1 + offset) }
                    return inner
                }
                return programWord(parts, at: i + 1, exists: exists)
            }
            i += shellValueOptions.contains(word) ? 2 : 1
        }
        guard i < parts.count else { return .none }
        return programWord(parts, at: i, exists: exists)
    }

    /// The word is the program, unless it is an absolute path that does not exist (a path with
    /// spaces is split into words by `ps`) or looks like part of something else.
    private static func programWord(_ parts: [String], at index: Int, exists: (String) -> Bool) -> Unwrapped {
        let word = parts[index]
        if word.hasPrefix("/"), !exists(word) { return .ambiguous }
        if word.hasPrefix("-") || isAssignment(word) { return .ambiguous }
        return .program(index)
    }

    /// Command text without shell syntax: a plain word, no statements, operators or quotes.
    private static func isSimple(_ text: [String]) -> Bool {
        guard let first = text.first, !shellStatements.contains(first) else { return false }
        return !text.contains { $0.contains(where: shellMetacharacters.contains) }
    }

    private static func isAssignment(_ token: String) -> Bool {
        guard let equals = token.firstIndex(of: "="), equals != token.startIndex else { return false }
        return token[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Path to the nearest descendant (breadth first, lowest pid first) that is not a shell or
    /// launcher: every process on the way, root excluded, the program last. A parent link counts
    /// only if the parent started no later than the child: otherwise the parent's pid was reused
    /// after the child's real parent ended, and the link says nothing.
    private static func descendantChain(of root: ProcessInfoLine, in snapshot: ProcessSnapshot) -> [ProcessInfoLine]? {
        var children: [Int32: [ProcessInfoLine]] = [:]
        for process in snapshot.processes.values where process.ppid != process.pid {
            children[process.ppid, default: []].append(process)
        }
        var level: [(process: ProcessInfoLine, path: [ProcessInfoLine])] = [(root, [])]
        var seen: Set<Int32> = [root.pid]
        for _ in 0..<maxDescendantDepth {
            let next = level
                .flatMap { parent in
                    (children[parent.process.pid] ?? [])
                        .filter { startedNoEarlier($0, than: parent.process) }
                        .map { (process: $0, path: parent.path + [$0]) }
                }
                .filter { seen.insert($0.process.pid).inserted }
                .sorted { $0.process.pid < $1.process.pid }
            if let found = next.first(where: { !isWrapper($0.process.command) }) { return found.path }
            level = next
            if level.isEmpty { break }
        }
        return nil
    }

    private static func startedNoEarlier(_ child: ProcessInfoLine, than parent: ProcessInfoLine) -> Bool {
        guard let childStart = child.startedAt, let parentStart = parent.startedAt else { return false }
        return childStart >= parentStart
    }
}
