import AppKit
import DevBarCore
import Foundation
import Observation
import os

/// One section's latest data plus its most recent error.
struct SectionState<Item: Sendable>: Sendable {
    var items: [Item] = []
    var error: String?
    var updatedAt: Date?
}

/// Holds everything the menu shows and refreshes it in the background.
///
/// Every refresh bumps a generation counter before it starts awaiting; results are only written
/// when their generation is still the newest, so a slow, older refresh can never overwrite a
/// newer one (for example the refresh that follows a stop action).
@MainActor
@Observable
final class DashboardStore {
    var simulators = SectionState<Simulator>()
    var runs = SectionState<WorkflowRun>()
    var runners = SectionState<LocalRunner>()
    var buildQueue = SectionState<BuildTicket>()
    var devServers = SectionState<DevServer>()

    /// Ids of rows whose action is in flight, so their buttons can be disabled.
    var busyActions: Set<String> = []
    var actionError: String?
    /// The row currently asking "really?", with its target as selected.
    private(set) var confirmation = ConfirmationState()

    @ObservationIgnored private var localGeneration = 0
    @ObservationIgnored private var gitHubGeneration = 0
    @ObservationIgnored private var cachedRepositories: (list: [String], fetchedAt: Date)?
    @ObservationIgnored private var runsState = GitHubProvider.RunsState()
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private let logger = Logger(subsystem: "io.github.biggie239.DevBar", category: "store")

    static let localInterval: Duration = .seconds(4)
    static let gitHubInterval: Duration = .seconds(30)
    static let repositoryCacheLifetime: TimeInterval = 10 * 60
    /// How often older unfinished runs are searched by status (see `GitHubProvider.activeRuns`).
    static let sweepInterval: TimeInterval = 10 * 60

    /// Badge for the menu bar: unfinished GitHub runs plus waiting local builds.
    var activityCount: Int {
        runs.items.count + buildQueue.items.filter { if case .waiting = $0.phase { true } else { false } }.count
    }

    func start() {
        guard loops.isEmpty else { return }
        // The first local refresh finishes before the first GitHub refresh, so busy runners are
        // known and their jobs can be looked up right away instead of after 30 s.
        let firstLocal = Task { [weak self] in await self?.refreshLocal() }
        loops.append(Task { [weak self] in
            await firstLocal.value
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.localInterval)
                await self?.refreshLocal()
            }
        })
        loops.append(Task { [weak self] in
            await firstLocal.value
            while !Task.isCancelled {
                await self?.refreshGitHub()
                try? await Task.sleep(for: Self.gitHubInterval)
            }
        })
    }

    // MARK: - Refresh

    func refreshLocal() async {
        localGeneration += 1
        let generation = localGeneration
        let now = Date()

        let snapshot: ProcessSnapshot
        do {
            snapshot = try await ProcessSnapshot.capture()
        } catch {
            guard generation == localGeneration else { return }
            let message = error.localizedDescription
            simulators.error = message
            runners.error = message
            buildQueue.error = message
            devServers.error = message
            return
        }

        async let simulatorResult = Self.capture { try await SimulatorProvider.fetch(processes: snapshot, now: now) }
        async let serverResult = Self.capture { try await DevServerProvider.fetch(processes: snapshot) }
        let runnerItems = RunnerProvider.fetch(processes: snapshot)
        let queueItems = BuildQueueProvider.fetch(processes: snapshot)
        let (simulatorOutcome, serverOutcome) = await (simulatorResult, serverResult)

        guard generation == localGeneration else { return }
        apply(simulatorOutcome, to: \.simulators, at: now)
        apply(serverOutcome, to: \.devServers, at: now)
        runners = SectionState(items: runnerItems, error: nil, updatedAt: now)
        buildQueue = SectionState(items: queueItems, error: nil, updatedAt: now)
        updateConfirmation()
    }

    func refreshGitHub() async {
        gitHubGeneration += 1
        let generation = gitHubGeneration
        let now = Date()

        let cached = cachedRepositories.flatMap { now.timeIntervalSince($0.fetchedAt) < Self.repositoryCacheLifetime ? $0.list : nil }
        let state = runsState
        let busy = GitHubProvider.busyRunners(runners.items)
        let outcome = await Self.capture {
            let repositories: [String]
            if let cached { repositories = cached } else { repositories = try await GitHubProvider.recentRepositories(now: now) }
            let result = await GitHubProvider.refresh(repositories: repositories, state: state, now: now, sweepInterval: Self.sweepInterval, busyRunners: busy)
            return (repositories, result)
        }

        guard generation == gitHubGeneration else { return }
        switch outcome {
        case .success(let (repositories, result)):
            if cached == nil { cachedRepositories = (repositories, now) }
            runsState = result.state
            if result.failures > 0 { result.firstError.map { log("GitHub runs", $0) } }
            let message = GitHubProvider.statusMessage(
                failures: result.failures,
                repositories: repositories.count,
                incomplete: result.incomplete,
                firstError: result.firstError
            )
            runs = SectionState(items: GitHubProvider.sorted(result.state.byRepository), error: message, updatedAt: now)
            updateConfirmation()
        case .failure(let error):
            log("GitHub repositories", error)
            // Keep the gap notice: the runs still shown may miss older unfinished ones.
            runs.error = GitHubProvider.statusMessage(
                failures: 1,
                repositories: 1,
                incomplete: runsState.incomplete.count,
                firstError: error
            )
        }
    }

    /// Logs a stable category publicly and the details (repository names, paths) only privately.
    private func log(_ context: String, _ error: Error) {
        let category = (error as? CommandError)?.category ?? "other"
        logger.error("\(context, privacy: .public) failed [\(category, privacy: .public)]: \(error.localizedDescription, privacy: .private)")
    }

    nonisolated private static func capture<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private func apply<Item>(_ outcome: Result<[Item], Error>, to keyPath: ReferenceWritableKeyPath<DashboardStore, SectionState<Item>>, at date: Date) {
        switch outcome {
        case .success(let items):
            self[keyPath: keyPath] = SectionState(items: items, error: nil, updatedAt: date)
        case .failure(let error):
            log("Refresh", error)
            self[keyPath: keyPath].error = error.localizedDescription
        }
    }

    // MARK: - Actions

    func ask(_ action: PendingAction) { confirmation.select(action) }
    func cancelConfirmation() { confirmation.cancel() }

    /// Runs the open confirmation's action, as it was selected.
    func confirm() {
        if let action = confirmation.confirm() { execute(action) }
    }

    /// Drops the open confirmation for good once its target is no longer shown.
    private func updateConfirmation() {
        let current = simulators.items.map(PendingAction.shutdownSimulator)
            + runs.items.map(PendingAction.cancelRun)
            + devServers.items.map(PendingAction.stopServer)
        confirmation.update(current: current)
    }

    /// Runs exactly the action the user confirmed. The providers check again that the target is
    /// still the same (start time, reservation, usage) and refuse otherwise.
    private func execute(_ action: PendingAction) {
        switch action {
        case .shutdownSimulator(let simulator):
            perform(id: action.rowID, refresh: .local) { try await SimulatorProvider.shutdown(simulator) }
        case .cancelRun(let run):
            perform(id: action.rowID, refresh: .gitHub) { try await GitHubProvider.cancel(run) }
        case .stopServer(let server):
            perform(id: action.rowID, refresh: .local) { try await DevServerProvider.stop(server) }
        }
    }

    func showSimulatorApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iphonesimulator") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func open(_ url: URL?) {
        guard let url, LinkPolicy.isAllowed(url) else { return }
        NSWorkspace.shared.open(url)
    }

    func isBusy(_ id: String) -> Bool { busyActions.contains(id) }

    private enum RefreshTarget { case local, gitHub }

    private func perform(id: String, refresh: RefreshTarget, _ action: @escaping @Sendable () async throws -> Void) {
        guard !busyActions.contains(id) else { return }
        busyActions.insert(id)
        actionError = nil
        Task {
            do {
                try await action()
            } catch {
                log("Action", error)
                actionError = error.localizedDescription
            }
            busyActions.remove(id)
            switch refresh {
            case .local: await refreshLocal()
            case .gitHub: await refreshGitHub()
            }
        }
    }
}
