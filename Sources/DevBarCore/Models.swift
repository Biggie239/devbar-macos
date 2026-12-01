import Foundation

/// A process as the system knows it: pid plus start time (guards against pid reuse) plus, where
/// the program matters, its full command line (an `exec` keeps pid and start time but changes it).
public struct ProcessIdentity: Sendable, Hashable, Comparable {
    public let pid: Int32
    /// `ps` start time with whitespace normalized.
    public let startedRaw: String
    /// Command line with whitespace normalized; empty when only pid and start time are compared.
    public let command: String

    public init(pid: Int32, startedRaw: String, command: String = "") {
        self.pid = pid
        self.startedRaw = ProcessSnapshot.normalize(startedRaw)
        self.command = command  // verbatim: a program change can differ only in whitespace
    }

    public static func < (lhs: ProcessIdentity, rhs: ProcessIdentity) -> Bool {
        (lhs.pid, lhs.startedRaw, lhs.command) < (rhs.pid, rhs.startedRaw, rhs.command)
    }
}

/// A booted simulator, optionally reserved by an agent through `~/.agents/bin/sim-pool`.
public struct Simulator: Identifiable, Sendable, Equatable {
    public let udid: String
    public let name: String
    public let runtime: String
    public let isPool: Bool
    public var claim: SimulatorClaim?
    /// Short description of a process that targets this device (for example a CI test run).
    public var usedBy: String?
    /// Who uses the device, as processes (pid plus start time), read from the same process list as
    /// `usedBy`. The label is only for display and can be the same for different processes; this is
    /// what a confirmed shutdown compares.
    public var usageIdentity: [ProcessIdentity]
    /// False when a process in the usage subtree has an unreadable start time: the identity cannot
    /// be proven, so no shutdown or release is allowed.
    public var usageProvable: Bool

    public var id: String { udid }

    public init(
        udid: String, name: String, runtime: String, isPool: Bool,
        claim: SimulatorClaim? = nil, usedBy: String? = nil, usageIdentity: [ProcessIdentity] = [], usageProvable: Bool = true
    ) {
        self.usageIdentity = usageIdentity
        self.usageProvable = usageProvable
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.isPool = isPool
        self.claim = claim
        self.usedBy = usedBy
    }
}

/// A valid reservation from the simulator pool (`claims/<UDID>.json`).
public struct SimulatorClaim: Sendable, Equatable {
    public let pid: Int32
    public let since: String
    public let note: String

    public init(pid: Int32, since: String, note: String) {
        self.pid = pid
        self.since = since
        self.note = note
    }
}

/// A GitHub Actions workflow run that has not completed yet.
public struct WorkflowRun: Identifiable, Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case running
        case waiting
    }

    public let id: Int
    public let repository: String
    public let workflow: String
    public let title: String
    public let branch: String
    /// `.running` also when GitHub still lists the run as queued but one of its jobs already runs.
    public var phase: Phase
    public let rawStatus: String
    public let url: URL?
    public let startedAt: Date?
    /// Jobs of this run that are running right now, each on its own runner.
    /// One run can keep several runners busy at the same time.
    public var activeJobs: [WorkflowJob] = []

    public init(
        id: Int, repository: String, workflow: String, title: String, branch: String,
        phase: Phase, rawStatus: String, url: URL?, startedAt: Date?, activeJobs: [WorkflowJob] = []
    ) {
        self.id = id
        self.repository = repository
        self.workflow = workflow
        self.title = title
        self.branch = branch
        self.phase = phase
        self.rawStatus = rawStatus
        self.url = url
        self.startedAt = startedAt
        self.activeJobs = activeJobs
    }
}

/// A job of a workflow run that is running on a runner.
public struct WorkflowJob: Sendable, Equatable {
    public let name: String
    /// Name of the runner executing the job, as registered with GitHub (`agentName` in `.runner`).
    public let runnerName: String?
    /// GitHub's `started_at` of the job; nil when missing or unreadable.
    public let startedAt: Date?

    public init(name: String, runnerName: String?, startedAt: Date? = nil) {
        self.name = name
        self.runnerName = runnerName
        self.startedAt = startedAt
    }
}

/// A runner within its repository; names compare case-insensitively, as on GitHub.
public struct RunnerKey: Hashable, Sendable {
    public let repository: String
    public let runner: String

    public init(repository: String, runner: String) {
        self.repository = RunnerKey.normalize(repository)
        self.runner = RunnerKey.normalize(runner)
    }

    public static func normalize(_ name: String) -> String { name.lowercased() }
}

/// What a local runner is working on, derived from the running jobs.
public struct RunnerAssignment: Sendable, Equatable {
    public let job: String
    public let workflow: String
    public let repository: String
    /// When GitHub says the job started.
    public var startedAt: Date? = nil
}

/// A self-hosted GitHub Actions runner installed on this Mac.
public struct LocalRunner: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case offline
        case idle
        case busy
    }

    public let directory: String
    public let name: String
    public let repositoryURL: URL?
    public var state: State
    /// The `Runner.Worker` running now (nil unless busy); see `RunnerProvider.worker`.
    public var worker: ProcessIdentity?

    public var id: String { directory }

    public init(directory: String, name: String, repositoryURL: URL?, state: State, worker: ProcessIdentity? = nil) {
        self.directory = directory
        self.name = name
        self.repositoryURL = repositoryURL
        self.state = state
        self.worker = worker
    }
}

/// One ticket in the machine-wide xcodebuild queue (`~/Library/Caches/agents-build-gate`).
public struct BuildTicket: Identifiable, Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case building
        case waiting(position: Int)
    }

    public let ticket: String
    public let pid: Int32
    public let summary: String
    public let startedAt: Date?
    public let phase: Phase

    public var id: String { ticket }

    public init(ticket: String, pid: Int32, summary: String, startedAt: Date?, phase: Phase) {
        self.ticket = ticket
        self.pid = pid
        self.summary = summary
        self.startedAt = startedAt
        self.phase = phase
    }
}

/// A developer process listening on one or more local TCP ports.
public struct DevServer: Identifiable, Sendable, Equatable {
    public let pid: Int32
    public let processName: String
    public let ports: [Int]
    public let project: String?
    public let commandLine: String
    /// `ps` start time, used to make sure a stop request still targets the same process.
    public let startedRaw: String

    public var id: Int32 { pid }
    public var primaryPort: Int? { ports.first }

    public init(pid: Int32, processName: String, ports: [Int], project: String?, commandLine: String, startedRaw: String) {
        self.pid = pid
        self.processName = processName
        self.ports = ports
        self.project = project
        self.commandLine = commandLine
        self.startedRaw = startedRaw
    }
}

/// A destructive action exactly as the user selected it.
///
/// The confirmation stores this value, so the action always runs against the target the
/// question was shown for, never against whatever a later refresh put in the same row.
public enum PendingAction: Sendable, Equatable {
    case shutdownSimulator(Simulator)
    case cancelRun(WorkflowRun)
    case stopServer(DevServer)

    /// Key of the row this action belongs to; stays the same across refreshes,
    /// so a running action keeps its row disabled.
    public var rowID: String {
        switch self {
        case .shutdownSimulator(let simulator): "sim-\(simulator.udid)"
        case .cancelRun(let run): "run-\(run.id)"
        case .stopServer(let server): "server-\(server.pid)"
        }
    }

    /// True while `other` still describes the same target. A simulator counts as changed when its
    /// reservation or usage changed (the question depends on both), a server when its pid now
    /// belongs to a process with a different start time.
    public func hasSameTarget(as other: PendingAction) -> Bool {
        switch (self, other) {
        case (.shutdownSimulator(let a), .shutdownSimulator(let b)):
            a == b
        case (.cancelRun(let a), .cancelRun(let b)):
            a.id == b.id && a.repository == b.repository
        case (.stopServer(let a), .stopServer(let b)):
            a.pid == b.pid && a.startedRaw == b.startedRaw
        default:
            false
        }
    }
}

/// Which links the app hands to the browser.
public enum LinkPolicy {
    /// GitHub pages over HTTPS, and local dev servers on an explicit port.
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), url.user == nil else { return false }
        switch scheme {
        case "https": return host == "github.com"
        case "http": return ["localhost", "127.0.0.1"].contains(host) && url.port != nil
        default: return false
        }
    }
}

/// The one confirmation that may be open. Once its target is no longer shown, it is dropped for
/// good, so it cannot come back by itself when an older state returns.
public struct ConfirmationState: Sendable, Equatable {
    public private(set) var pending: PendingAction?

    public init() {}

    public mutating func select(_ action: PendingAction) { pending = action }
    public mutating func cancel() { pending = nil }

    /// Takes the confirmed action out; it runs exactly once.
    public mutating func confirm() -> PendingAction? {
        defer { pending = nil }
        return pending
    }

    /// Call with the targets of the freshly applied data.
    public mutating func update(current: [PendingAction]) {
        guard let pending, !current.contains(where: { pending.hasSameTarget(as: $0) }) else { return }
        self.pending = nil
    }

    public func isPending(_ action: PendingAction) -> Bool {
        pending?.hasSameTarget(as: action) == true
    }
}

/// Switching "launch at login": exactly one system call per user action, and the shown state
/// always comes from the system afterwards, never from a write-back that could trigger another call.
public enum LaunchAtLogin {
    public static func set(
        _ enabled: Bool,
        register: () throws -> Void,
        unregister: () throws -> Void,
        isEnabled: () -> Bool
    ) -> (enabled: Bool, error: String?) {
        do {
            try enabled ? register() : unregister()
            return (isEnabled(), nil)
        } catch {
            return (isEnabled(), error.localizedDescription)
        }
    }
}
