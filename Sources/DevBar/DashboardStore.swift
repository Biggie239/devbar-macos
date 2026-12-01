import AppKit
import DevBarCore
import Foundation
import Observation
import os

/// One section's latest data plus its most recent error.
struct SectionState<Item: Sendable>: Sendable {
    var items: [Item] = []
    /// Short German sentence for the notice (never raw tool output).
    var error: String?
    /// The raw text behind `error`, offered only as a tooltip.
    var errorDetail: String?
    var updatedAt: Date?
    /// When the whole section was last read completely, without any error.
    var lastSuccessAt: Date?
    /// True while not everything shown is from the latest read (it failed, wholly or partly), so the
    /// notice names the last complete read.
    var isStale = false

    /// A refresh that read everything.
    static func fresh(_ items: [Item], at date: Date) -> SectionState {
        SectionState(items: items, error: nil, updatedAt: date, lastSuccessAt: date)
    }

    /// A failed refresh: the last good items stay, the notice explains why they are older.
    mutating func fail(_ error: Error, source: ErrorClassifier.Source, rateLimitReset: Date? = nil) {
        self.error = ErrorClassifier.message(for: error, source: source, rateLimitReset: rateLimitReset)
        errorDetail = error.localizedDescription
        isStale = true
    }
}

/// Holds everything the menu shows and refreshes it in the background.
///
/// Every refresh takes a generation before it starts awaiting; results are only written when their
/// generation is still the newest and the task was not cancelled, so a slow, older or cancelled
/// refresh can never overwrite a newer one (for example the refresh that follows a stop action).
/// The ordering rules live in `GenerationCounter` and `GitHubRefreshControl` (DevBarCore, tested).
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
    /// The sentence for the last failed action, with the raw text only as a tooltip.
    var actionError: ActionFailure?
    /// The row currently asking "really?", with its target as selected.
    private(set) var confirmation = ConfirmationState()
    /// Jobs the latest GitHub refresh found, each bound to the local worker captured at its start.
    /// The view shows a busy runner's job only while that worker is still the one running.
    private(set) var jobAssignments: [RunnerKey: GitHubProvider.BoundAssignment] = [:]

    @ObservationIgnored private var localCounter = GenerationCounter()
    @ObservationIgnored private var gitHubControl = GitHubRefreshControl()
    @ObservationIgnored private var cachedRepositories: (list: [String], fetchedAt: Date)?
    @ObservationIgnored private var runsState = GitHubProvider.RunsState()
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private let logger = Logger(subsystem: "io.github.biggie239.DevBar", category: "store")

    static let localInterval: Duration = .seconds(4)
    static let gitHubInterval: Duration = .seconds(30)
    static let repositoryCacheLifetime: TimeInterval = 10 * 60
    /// How often older unfinished runs are searched by status (see `GitHubProvider.activeRuns`).
    static let sweepInterval: TimeInterval = 10 * 60

    func start() {
        guard loops.isEmpty else { return }
        // The first local refresh finishes before the first GitHub refresh, so busy runners are
        // known and their jobs can be looked up right away instead of after 30 s.
        let firstLocal = Task { [weak self] in await self?.refreshLocal() }
        // A cancelled sleep ends the loop; it does not start one more refresh.
        loops.append(Task { [weak self] in
            await firstLocal.value
            await RefreshLoop.run(every: Self.localInterval, sleepFirst: true) { await self?.refreshLocal() }
        })
        loops.append(Task { [weak self] in
            await firstLocal.value
            await RefreshLoop.run(every: Self.gitHubInterval, sleepFirst: false) { await self?.refreshGitHub() }
        })
    }

    // MARK: - Refresh

    func refreshLocal() async {
        if Task.isCancelled { return }
        let generation = localCounter.next()
        let now = Date()

        let snapshot: ProcessSnapshot
        do {
            snapshot = try await ProcessSnapshot.capture()
        } catch {
            guard localCounter.accepts(generation, cancelled: Task.isCancelled) else { return }
            log("Process list", error)
            let source = ErrorClassifier.Source.local("Prozessliste")
            simulators.fail(error, source: source)
            runners.fail(error, source: source)
            buildQueue.fail(error, source: source)
            devServers.fail(error, source: source)
            return
        }

        async let simulatorResult = Self.capture { try await SimulatorProvider.fetch(processes: snapshot, now: now) }
        async let serverResult = Self.capture { try await DevServerProvider.fetch(processes: snapshot) }
        let runnerItems = RunnerProvider.fetch(processes: snapshot)
        let queueItems = BuildQueueProvider.fetch(processes: snapshot)
        let (simulatorOutcome, serverOutcome) = await (simulatorResult, serverResult)

        guard localCounter.accepts(generation, cancelled: Task.isCancelled) else { return }
        apply(simulatorOutcome, to: \.simulators, source: "Simulator-Liste", at: now)
        apply(serverOutcome, to: \.devServers, source: "Dev-Server-Liste", at: now)
        runners = .fresh(runnerItems, at: now)
        buildQueue = .fresh(queueItems, at: now)
        updateConfirmation()
    }

    /// GitHub refreshes never overlap: one requested while another runs is coalesced into a single
    /// follow-up, which runs after it (and stays away while GitHub refuses requests).
    func refreshGitHub() async {
        while true {
            if Task.isCancelled { return }
            let now = Date()
            guard let ticket = gitHubControl.begin(now: now, cancelled: Task.isCancelled) else {
                // Coalesced into the running refresh, or waiting out a limit: no request. While
                // waiting, the jobs found earlier age, so none is shown.
                if !gitHubControl.isRunning, !jobAssignments.isEmpty { jobAssignments = [:] }
                return
            }
            await runGitHubRefresh(ticket: ticket, now: now)
            if !gitHubControl.end(cancelled: Task.isCancelled) { return }
        }
    }

    private func runGitHubRefresh(ticket: GitHubRefreshControl.Ticket, now: Date) async {

        let cached = cachedRepositories.flatMap { now.timeIntervalSince($0.fetchedAt) < Self.repositoryCacheLifetime ? $0.list : nil }
        let state = runsState
        let busy = GitHubProvider.busyRunners(runners.items)
        // Job attribution needs evidence on both sides of the fetch: the local workers right before it
        // (a fresh process list; none if the runner list is stale or the read fails) and again right
        // after it. A worker that changed in between, or a failed read, attributes nothing.
        let runnersAtStart = runners.items
        let before = runners.isStale ? nil : try? await ProcessSnapshot.capture()
        let workers = before.map { GitHubProvider.workers(of: runnersAtStart, in: $0) } ?? [:]
        let outcome = await Self.capture {
            let repositories: [String]
            if let cached { repositories = cached } else { repositories = try await GitHubProvider.recentRepositories(now: now) }
            let result = await GitHubProvider.refresh(repositories: repositories, state: state, now: now, sweepInterval: Self.sweepInterval, busyRunners: busy, workers: workers)
            return (repositories, result)
        }

        let after = try? await ProcessSnapshot.capture()
        let workersAfter = after.map { GitHubProvider.workers(of: runnersAtStart, in: $0) }

        // A valid quota signal (latest refresh, not cancelled) starts the wait right away, before
        // the slow reset lookup. The lookup may only adjust the deadline of that same wait; after it
        // the refresh is checked again, because the section is written right here.
        let quota: ErrorClassifier.Kind?
        switch outcome {
        case .success(let (_, result)): quota = result.quota
        case .failure(let error): quota = ErrorClassifier.quotaKind(of: error)
        }
        guard gitHubControl.accept(quota: quota, ticket: ticket, cancelled: Task.isCancelled, now: Date()) else { return }
        var resetAt: Date?
        if quota == .rateLimited {
            resetAt = await GitHubProvider.rateLimitReset()
            guard gitHubControl.applyReset(resetAt, ticket: ticket, cancelled: Task.isCancelled, now: Date()) else { return }
        }

        switch outcome {
        case .success(let (repositories, result)):
            if cached == nil { cachedRepositories = (repositories, now) }
            runsState = result.state
            if let error = result.firstError ?? result.firstPartialError { log("GitHub runs", error) }
            let message = GitHubProvider.statusMessage(
                failures: result.failures,
                repositories: repositories.count,
                incomplete: result.incomplete,
                firstError: result.firstError,
                quota: result.quota,
                unrefreshed: result.unrefreshedRuns,
                rateLimitReset: resetAt
            )
            var next = SectionState<WorkflowRun>(items: GitHubProvider.sorted(result.state.byRepository), error: message, updatedAt: now)
            // Not everything shown is from this read unless it was complete; the notice then names
            // the last complete read, which is never newer than any part of the data shown.
            next.lastSuccessAt = result.isComplete ? now : runs.lastSuccessAt
            next.errorDetail = (result.firstError ?? result.firstPartialError)?.localizedDescription
            next.isStale = !result.isComplete
            runs = next
            jobAssignments = GitHubProvider.confirmed(result.freshAssignments, workersAfter: workersAfter)
            updateConfirmation()
        case .failure(let error):
            log("GitHub repositories", error)
            // Keep the gap notice: the runs still shown may miss older unfinished ones.
            runs.error = GitHubProvider.statusMessage(
                failures: 1,
                repositories: 1,
                incomplete: runsState.incomplete.count,
                firstError: error,
                quota: quota,
                rateLimitReset: resetAt
            )
            runs.errorDetail = error.localizedDescription
            runs.isStale = true
            jobAssignments = [:]
        }
    }

    /// Logs a stable category publicly and the details (repository names, paths) only privately.
    private func log(_ context: String, _ error: Error) {
        let category = (error as? CommandError)?.category ?? (error is ActionRefusal ? "refused" : "other")
        logger.error("\(context, privacy: .public) failed [\(category, privacy: .public)]: \(error.localizedDescription, privacy: .private)")
    }

    nonisolated private static func capture<T: Sendable>(_ work: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private func apply<Item>(
        _ outcome: Result<[Item], Error>,
        to keyPath: ReferenceWritableKeyPath<DashboardStore, SectionState<Item>>,
        source: String,
        at date: Date
    ) {
        switch outcome {
        case .success(let items):
            self[keyPath: keyPath] = .fresh(items, at: date)
        case .failure(let error):
            log("Refresh", error)
            self[keyPath: keyPath].fail(error, source: .local(source))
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
            perform(action, refresh: .local) { try await SimulatorProvider.shutdown(simulator) }
        case .cancelRun(let run):
            perform(action, refresh: .gitHub) { try await GitHubProvider.cancel(run) }
        case .stopServer(let server):
            perform(action, refresh: .local) { try await DevServerProvider.stop(server) }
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

    private func perform(_ pending: PendingAction, refresh: RefreshTarget, _ action: @escaping @Sendable () async throws -> Void) {
        let id = pending.rowID
        guard !busyActions.contains(id) else { return }
        busyActions.insert(id)
        actionError = nil
        Task {
            do {
                try await action()
            } catch {
                log("Action", error)
                actionError = ActionFailure.make(for: error, action: pending)
            }
            busyActions.remove(id)
            switch refresh {
            case .local: await refreshLocal()
            case .gitHub: await refreshGitHub()
            }
        }
    }
}
