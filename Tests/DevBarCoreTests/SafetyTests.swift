import Foundation
import Testing
@testable import DevBarCore

/// Counts side effects of a stubbed action, so a test can require "nothing happened".
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func record(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

private func simulator(pool: Bool, claim: SimulatorClaim? = nil, usedBy: String? = nil) -> Simulator {
    Simulator(udid: "U1", name: pool ? "Pool iPhone" : "iPhone 17", runtime: "iOS 27.0", isPool: pool, claim: claim, usedBy: usedBy)
}

private let agentClaim = SimulatorClaim(pid: 4242, since: "2026-11-30T15:00:00", note: "codex")

@Suite struct ConfirmedTargetTests {
    @Test func serverConfirmationExpiresWhenPidIsReused() {
        let a = DevServer(pid: 700, processName: "node", ports: [5173], project: "site", commandLine: "node vite", startedRaw: "Mon Nov 30 15:00:00 2026")
        let b = DevServer(pid: 700, processName: "node", ports: [5173], project: "other", commandLine: "node next", startedRaw: "Mon Nov 30 15:05:00 2026")
        let samePortsChanged = DevServer(pid: 700, processName: "node", ports: [5173, 24678], project: "site", commandLine: "node vite", startedRaw: a.startedRaw)
        #expect(!PendingAction.stopServer(a).hasSameTarget(as: .stopServer(b)))
        #expect(PendingAction.stopServer(a).hasSameTarget(as: .stopServer(samePortsChanged)), "same process, new port")
        #expect(PendingAction.stopServer(a).rowID == PendingAction.stopServer(b).rowID, "busy state stays on the row")
    }

    @Test func simulatorConfirmationExpiresWhenUsageChanges() {
        let free = simulator(pool: false)
        #expect(PendingAction.shutdownSimulator(free).hasSameTarget(as: .shutdownSimulator(free)))
        #expect(!PendingAction.shutdownSimulator(free).hasSameTarget(as: .shutdownSimulator(simulator(pool: false, usedBy: "xcodebuild"))))
        #expect(!PendingAction.shutdownSimulator(free).hasSameTarget(as: .shutdownSimulator(simulator(pool: false, claim: agentClaim))))
    }

    /// Select server A, a refresh shows B under the same pid, confirm: no signal may be sent.
    @Test func confirmingAfterPidReuseSendsNoSignal() async throws {
        let selected = DevServer(pid: 700, processName: "node", ports: [5173], project: "site", commandLine: "node vite", startedRaw: "Mon Nov 30 15:00:00 2026")
        let nowRunning = ProcessSnapshot(processes: [700: ProcessInfoLine(pid: 700, startedRaw: "Mon Nov 30 15:05:00 2026", command: "node next")])
        let signals = Calls()
        await #expect(throws: ActionRefusal.self) {
            try await DevServerProvider.stop(selected, snapshot: { nowRunning }, signal: { pid, _ in signals.record("\(pid)"); return 0 })
        }
        #expect(signals.all.isEmpty)
    }
}

@Suite struct SimulatorShutdownTests {
    @Test func reservedOrBusyPoolDevicesAreNotOffered() {
        #expect(SimulatorProvider.canOfferShutdown(simulator(pool: true)))
        #expect(!SimulatorProvider.canOfferShutdown(simulator(pool: true, claim: agentClaim)))
        #expect(!SimulatorProvider.canOfferShutdown(simulator(pool: true, usedBy: "xcodebuild")))
        #expect(SimulatorProvider.canOfferShutdown(simulator(pool: false, usedBy: "xcodebuild")), "normal devices: stronger question instead")
    }

    @Test func planFollowsCurrentState() {
        let free = simulator(pool: true)
        #expect(SimulatorProvider.plan(selected: free, current: free, poolToolAvailable: true) == .releaseToPool)
        #expect(SimulatorProvider.plan(selected: simulator(pool: false), current: simulator(pool: false), poolToolAvailable: false) == .shutdownDevice)
        guard case .refuse = SimulatorProvider.plan(selected: free, current: free, poolToolAvailable: false) else {
            Issue.record("pool device without sim-pool must not fall back to simctl")
            return
        }
        guard case .refuse = SimulatorProvider.plan(selected: free, current: nil, poolToolAvailable: true) else {
            Issue.record("device gone")
            return
        }
    }

    /// The device was free when selected; before the action runs an agent reserves it or a test starts.
    @Test(arguments: [
        simulator(pool: true, claim: agentClaim),
        simulator(pool: true, usedBy: "xcodebuild · Notes · test"),
        simulator(pool: false, usedBy: "xcodebuild · Notes · test"),
        simulator(pool: false, claim: agentClaim)
    ])
    func takenOverDeviceGetsNoCommand(current: Simulator) async {
        let selected = simulator(pool: current.isPool)
        let commands = Calls()
        await #expect(throws: ActionRefusal.self) {
            try await SimulatorProvider.shutdown(
                selected,
                current: { current },
                poolToolAvailable: true,
                run: { tool, arguments, _ in commands.record(([tool] + arguments).joined(separator: " ")) }
            )
        }
        #expect(commands.all.isEmpty)
    }

    @Test func freeDeviceGetsExactlyOneCommandByUDID() async throws {
        let commands = Calls()
        let free = simulator(pool: false)
        try await SimulatorProvider.shutdown(free, current: { free }, poolToolAvailable: true, run: { tool, arguments, _ in
            commands.record(([tool] + arguments).joined(separator: " "))
        })
        #expect(commands.all == ["/usr/bin/xcrun simctl shutdown U1"])
    }
}

@Suite struct CommandRunnerTests {
    @Test func timeoutEndsProcessThatIgnoresSIGTERM() async {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: CommandError.self) {
            _ = try await CommandRunner.run("/bin/sh", ["-c", "trap '' TERM; sleep 6"], timeout: 0.3, killGrace: 0.3, drainGrace: 0.3)
        }
        #expect(clock.now - start < .seconds(3))
    }

    @Test func childHoldingThePipesDoesNotBlock() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await CommandRunner.run("/bin/sh", ["-c", "sleep 6 & echo ready"], timeout: 5, drainGrace: 0.3)
        #expect(result.status == 0)
        #expect(result.stdoutText == "ready\n")
        #expect(clock.now - start < .seconds(3))
    }

    @Test func collectsLargeOutputFromBothPipes() async throws {
        let result = try await CommandRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero; echo oops >&2; exit 3"])
        #expect(result.stdout.count == 300_000)
        #expect(result.stderrText == "oops\n")
        #expect(result.status == 3)
    }
}

@Suite struct ListenerResultTests {
    private func result(_ status: Int32, out: String = "", err: String = "") -> CommandResult {
        CommandResult(status: status, stdout: Data(out.utf8), stderr: Data(err.utf8))
    }

    @Test func emptyListIsNotAnError() throws {
        #expect(try DevServerProvider.listenerOutput(result(1)) == "")
        #expect(try DevServerProvider.listenerOutput(result(0, out: "p1\n")) == "p1\n")
    }

    @Test func failedQueryIsAnError() {
        #expect(throws: CommandError.self) { try DevServerProvider.listenerOutput(result(1, err: "lsof: unsupported option")) }
        #expect(throws: CommandError.self) { try DevServerProvider.listenerOutput(result(2)) }
        #expect(throws: CommandError.self) { try DevServerProvider.listenerOutput(result(1, out: "p1\n")) }
    }
}

@Suite struct GitHubCompletenessTests {
    private struct Failure: Error {}

    private static func runsJSON(_ runs: [(id: Int, status: String)]) -> Data {
        let items = runs.map { #"{"id":\#($0.id),"name":"CI","status":"\#($0.status)","created_at":"2026-11-30T10:00:00Z"}"# }
        return Data(#"{"workflow_runs":[\#(items.joined(separator: ","))]}"#.utf8)
    }

    /// A full first page of finished runs and one queued run behind it.
    private static func fakeAPI(oldRunStatus: String, requests: Calls) -> GitHubProvider.APIFetch {
        { path in
            requests.record(path)
            if path.hasSuffix("/runs/7") {
                return Data(#"{"id":7,"name":"Release","status":"\#(oldRunStatus)"}"#.utf8)
            }
            if path.contains("status=queued") { return runsJSON([(7, "queued")]) }
            if path.contains("status=") { return runsJSON([]) }
            return runsJSON((1000..<1100).map { ($0, "completed") })
        }
    }

    @Test func sweepFindsActiveRunBehindFullPage() async throws {
        let requests = Calls()
        let runs = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: true, fetch: Self.fakeAPI(oldRunStatus: "queued", requests: requests)).runs
        #expect(runs.map(\.id) == [7])
        #expect(requests.all.allSatisfy { !$0.contains("page=2") }, "short pages end the sweep")
    }

    @Test func knownOldRunIsRecheckedUntilItFinishes() async throws {
        let requests = Calls()
        let found = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: true, fetch: Self.fakeAPI(oldRunStatus: "queued", requests: requests)).runs
        let running = try await GitHubProvider.activeRuns(in: "a/b", previous: found, sweep: false, fetch: Self.fakeAPI(oldRunStatus: "in_progress", requests: requests)).runs
        #expect(running.map(\.id) == [7])
        #expect(running.first?.phase == .running)
        let finished = try await GitHubProvider.activeRuns(in: "a/b", previous: running, sweep: false, fetch: Self.fakeAPI(oldRunStatus: "completed", requests: requests)).runs
        #expect(finished.isEmpty)
    }

    @Test func partialFailureKeepsLastGoodRunsPerRepository() throws {
        let old = try GitHubProvider.parseRuns(Self.runsJSON([(1, "in_progress")]), repository: "a/one")
        let fresh = try GitHubProvider.parseRuns(Self.runsJSON([(2, "queued")]), repository: "a/two")
        let previous = ["a/one": old, "a/gone": old]

        let partial = GitHubProvider.merge(previous: previous, repositories: ["a/one", "a/two"], results: ["a/one": .failure(Failure()), "a/two": .success(fresh)])
        #expect(partial.failures == 1)
        #expect(GitHubProvider.sorted(partial.byRepository).map(\.id) == [1, 2], "running first; failed repo keeps its run")
        #expect(partial.byRepository["a/gone"] == nil, "repositories that left the list are dropped")

        let recovered = GitHubProvider.merge(previous: partial.byRepository, repositories: ["a/one", "a/two"], results: ["a/one": .success([]), "a/two": .success(fresh)])
        #expect(recovered.failures == 0)
        #expect(GitHubProvider.sorted(recovered.byRepository).map(\.id) == [2])
    }
}

@Suite struct LinkPolicyTests {
    @Test func allowsOnlyGitHubAndLocalServers() throws {
        let allowed = ["https://github.com/a/b/actions/runs/1", "http://localhost:5173", "http://127.0.0.1:8000/x"]
        let refused = ["file:///etc/passwd", "http://github.com/a/b", "https://github.com.evil.example/a", "https://evil.example",
                       "x-apple.systempreferences:com.apple.preference", "http://localhost", "https://user@github.com/a"]
        for text in allowed { #expect(LinkPolicy.isAllowed(try #require(URL(string: text))), "\(text)") }
        for text in refused { #expect(!LinkPolicy.isAllowed(try #require(URL(string: text))), "\(text)") }
    }

    @Test func parsersDropLinksOutsideThePolicy() throws {
        let json = #"{"workflow_runs":[{"id":1,"status":"queued","html_url":"file:///tmp/x"}]}"#
        #expect(try GitHubProvider.parseRuns(Data(json.utf8), repository: "a/b").first?.url == nil)
        let runner = #"{"agentName":"mac","gitHubUrl":"javascript:alert(1)"}"#
        #expect(RunnerProvider.parseConfig(Data(runner.utf8))?.url == nil)
    }
}

@Suite struct LoggingTests {
    @Test func errorCategoryCarriesNoDetails() {
        let error = CommandError.failed(command: "gh", status: 1, message: "HTTP 404: secret-org/private-repo")
        #expect(error.category == "failed")
        #expect(!error.category.contains("private"))
    }
}

@Suite struct ConfirmationStateTests {
    private let a = DevServer(pid: 700, processName: "node", ports: [5173], project: "site", commandLine: "node vite", startedRaw: "Mon Nov 30 15:00:00 2026")
    private let b = DevServer(pid: 700, processName: "node", ports: [5173], project: "other", commandLine: "node next", startedRaw: "Mon Nov 30 15:05:00 2026")

    /// Select → target changes → the earlier state returns: the question stays closed.
    @Test func droppedConfirmationDoesNotComeBack() {
        var state = ConfirmationState()
        state.select(.stopServer(a))
        state.update(current: [.stopServer(a)])
        #expect(state.isPending(.stopServer(a)))
        state.update(current: [.stopServer(b)])
        #expect(state.pending == nil)
        state.update(current: [.stopServer(a)])
        #expect(!state.isPending(.stopServer(a)))
    }

    @Test func vanishedTargetDropsConfirmation() {
        var state = ConfirmationState()
        state.select(.stopServer(a))
        state.update(current: [])
        #expect(state.pending == nil)
    }

    @Test func confirmRunsOnce() {
        var state = ConfirmationState()
        state.select(.stopServer(a))
        #expect(state.confirm() == .stopServer(a))
        #expect(state.confirm() == nil)
    }
}

@Suite struct SimulatorRecheckTests {
    private static let claimJSON = Data(#"{"pid":900,"start":"Mon Nov 30 16:00:00 2026","expires":9999999999,"since":"now","note":"codex"}"#.utf8)

    /// A new owner writes its claim while the re-check runs. The process list is taken after the
    /// claim was read, so the owner is in it and the claim counts.
    @Test func claimWrittenDuringRecheckBlocksRelease() async throws {
        let order = Calls()
        let free = simulator(pool: true)
        let current = try await SimulatorProvider.currentState(
            of: "U1",
            listBooted: { order.record("list"); return [free] },
            readClaim: { _ in order.record("claim"); return Self.claimJSON },
            snapshot: {
                order.record("ps")
                return ProcessSnapshot(processes: [900: ProcessInfoLine(pid: 900, startedRaw: "Mon Nov 30 16:00:00 2026", command: "sim-pool acquire")])
            },
            now: Date(timeIntervalSince1970: 0)
        )
        #expect(order.all == ["list", "claim", "ps", "claim"])
        #expect(current?.claim?.pid == 900)

        let commands = Calls()
        await #expect(throws: ActionRefusal.self) {
            try await SimulatorProvider.shutdown(free, current: { current }, poolToolAvailable: true, run: { tool, _, _ in commands.record(tool) })
        }
        #expect(commands.all.isEmpty)
    }
}

@Suite struct GitHubRefreshTests {
    private static func runsJSON(_ ids: [(Int, String)]) -> Data {
        let items = ids.map { #"{"id":\#($0.0),"name":"CI","status":"\#($0.1)","created_at":"2026-11-30T10:00:00Z"}"# }
        return Data(#"{"workflow_runs":[\#(items.joined(separator: ","))]}"#.utf8)
    }

    private struct Offline: Error {}

    /// A failing repository retries its sweep no more often than a healthy one.
    @Test func failingRepositoryDoesNotForceSweepsEveryRefresh() async {
        let requests = Calls()
        let fetch: GitHubProvider.APIFetch = { path in
            requests.record(path)
            if path.hasPrefix("repos/a/broken") { throw Offline() }
            return Self.runsJSON([(1, "queued")])
        }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let first = await GitHubProvider.refresh(repositories: ["a/ok", "a/broken"], state: .init(), now: start, sweepInterval: 600, fetch: fetch)
        #expect(first.failures == 1)
        let sweepsAfterFirst = requests.all.filter { $0.contains("status=") }.count
        #expect(sweepsAfterFirst > 0)

        let second = await GitHubProvider.refresh(repositories: ["a/ok", "a/broken"], state: first.state, now: start + 30, sweepInterval: 600, fetch: fetch)
        #expect(second.failures == 1)
        #expect(requests.all.filter { $0.contains("status=") }.count == sweepsAfterFirst, "no sweep within the interval")

        _ = await GitHubProvider.refresh(repositories: ["a/ok", "a/broken"], state: second.state, now: start + 601, sweepInterval: 600, fetch: fetch)
        #expect(requests.all.filter { $0.contains("status=") }.count > sweepsAfterFirst, "sweeps again after the interval")
    }

    /// Fresh page with a new run, an older known run whose re-check fails.
    @Test func failedRecheckDoesNotFreezeTheRepository() async throws {
        let old = try #require(GitHubProvider.parseRuns(Self.runsJSON([(7, "queued")]), repository: "a/b").first)
        let page: GitHubProvider.APIFetch = { path in
            if path.hasSuffix("/runs/7") { throw GitHubProvider.NotFound() }
            return Self.runsJSON([(50, "in_progress")])
        }
        let deleted = try await GitHubProvider.activeRuns(in: "a/b", previous: [old], sweep: false, fetch: page).runs
        #expect(deleted.map(\.id) == [50], "deleted run dropped, new run shown")

        let flaky: GitHubProvider.APIFetch = { path in
            if path.hasSuffix("/runs/7") { throw Offline() }
            return Self.runsJSON([(50, "in_progress")])
        }
        let transient = try await GitHubProvider.activeRuns(in: "a/b", previous: [old], sweep: false, fetch: flaky).runs
        #expect(Set(transient.map(\.id)) == [50, 7], "new run shown, old run kept as last known")
    }
}

@Suite struct RoundThreeTests {
    private static let claimJSON = Data(#"{"pid":0,"expires":9999999999,"since":"now","note":"manuell"}"#.utf8)

    /// The claim appears while the process list is taken: the action is refused, no command runs.
    @Test func claimAppearingDuringProcessListRefuses() async {
        let reads = Calls()
        let free = simulator(pool: true)
        let commands = Calls()
        await #expect(throws: ActionRefusal.self) {
            try await SimulatorProvider.shutdown(
                free,
                current: {
                    try await SimulatorProvider.currentState(
                        of: "U1",
                        listBooted: { [free] },
                        readClaim: { _ in
                            reads.record("read")
                            return reads.all.count == 1 ? nil : Self.claimJSON
                        },
                        snapshot: { ProcessSnapshot(processes: [:]) }
                    )
                },
                poolToolAvailable: true,
                run: { tool, _, _ in commands.record(tool) }
            )
        }
        #expect(reads.all.count == 2)
        #expect(commands.all.isEmpty)
    }

    @Test func unreadableClaimRefuses() async {
        struct Unreadable: Error {}
        let free = simulator(pool: true)
        await #expect(throws: Unreadable.self) {
            _ = try await SimulatorProvider.currentState(of: "U1", listBooted: { [free] }, readClaim: { _ in throw Unreadable() }, snapshot: { ProcessSnapshot(processes: [:]) })
        }
    }

    private static func runsJSON(_ ids: [(Int, String)]) -> Data {
        let items = ids.map { #"{"id":\#($0.0),"name":"CI","status":"\#($0.1)","created_at":"2026-11-30T10:00:00Z"}"# }
        return Data(#"{"workflow_runs":[\#(items.joined(separator: ","))]}"#.utf8)
    }

    /// The fresh page loads, a sweep query fails: the page still counts and the repository is
    /// reported as partly read.
    @Test func failedSweepKeepsFreshPage() async throws {
        struct Offline: Error {}
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("status=") { throw Offline() }
            return Self.runsJSON([(50, "in_progress")])
        }
        let direct = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: true, fetch: fetch)
        #expect(direct.runs.map(\.id) == [50])
        #expect(direct.incomplete)

        let result = await GitHubProvider.refresh(repositories: ["a/b"], state: .init(), now: Date(), sweepInterval: 600, fetch: fetch)
        #expect(result.failures == 0)
        #expect(result.incomplete == 1)
        #expect(GitHubProvider.sorted(result.state.byRepository).map(\.id) == [50])
    }

    /// Register fails: exactly one call, the error stays, the shown state comes from the system.
    @Test func loginSwitchCallsTheSystemOnce() {
        struct Denied: Error {}
        let calls = Calls()
        let result = LaunchAtLogin.set(
            true,
            register: { calls.record("register"); throw Denied() },
            unregister: { calls.record("unregister") },
            isEnabled: { false }
        )
        #expect(calls.all == ["register"])
        #expect(result.enabled == false)
        #expect(result.error != nil)
    }
}

@Suite struct RoundFourTests {
    private struct Offline: Error {}

    private static func runsJSON(_ ids: [(Int, String)]) -> Data {
        let items = ids.map { #"{"id":\#($0.0),"name":"CI","status":"\#($0.1)","created_at":"2026-11-30T10:00:00Z"}"# }
        return Data(#"{"workflow_runs":[\#(items.joined(separator: ","))]}"#.utf8)
    }

    /// The warning stays until a later sweep for that repository completes.
    @Test func partlyReadWarningLastsUntilSuccessfulSweep() async {
        let sweepWorks = Calls()
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("status="), sweepWorks.all.isEmpty { throw Offline() }
            return Self.runsJSON([(50, "in_progress")])
        }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let first = await GitHubProvider.refresh(repositories: ["a/b"], state: .init(), now: start, sweepInterval: 600, fetch: fetch)
        #expect(first.incomplete == 1)
        let between = await GitHubProvider.refresh(repositories: ["a/b"], state: first.state, now: start + 30, sweepInterval: 600, fetch: fetch)
        #expect(between.incomplete == 1, "no sweep yet, the gap is still there")
        sweepWorks.record("on")
        let later = await GitHubProvider.refresh(repositories: ["a/b"], state: between.state, now: start + 601, sweepInterval: 600, fetch: fetch)
        #expect(later.incomplete == 0)
    }

    @Test func messageReportsFailuresAndGapsTogether() {
        struct Denied: LocalizedError { var errorDescription: String? { "gh nicht angemeldet" } }
        let both = GitHubProvider.statusMessage(failures: 2, repositories: 2, incomplete: 1, firstError: Denied())
        #expect(both?.contains("GitHub ließ sich nicht lesen") == true, "a described kind, not the raw text")
        #expect(both?.contains("gh nicht angemeldet") == false)
        #expect(both?.contains("teilweise") == true)
        #expect(GitHubProvider.statusMessage(failures: 1, repositories: 3, incomplete: 0, firstError: Denied())?.contains("1 Repos") == true)
        #expect(GitHubProvider.statusMessage(failures: 0, repositories: 3, incomplete: 0, firstError: nil) == nil)
    }
}

@Suite struct RunnerJobTests {
    private static let jobsJSON = Data(#"""
    {"total_count":3,"jobs":[
      {"name":"package-tests","status":"in_progress","runner_name":"build-mac-2"},
      {"name":"app-builds","status":"in_progress","runner_name":"build-mac"},
      {"name":"lint","status":"completed","runner_name":"build-mac"}]}
    """#.utf8)

    @Test func parsesOnlyRunningJobs() throws {
        let jobs = try GitHubProvider.parseRunningJobs(Self.jobsJSON)
        #expect(jobs == [WorkflowJob(name: "package-tests", runnerName: "build-mac-2"), WorkflowJob(name: "app-builds", runnerName: "build-mac")])
    }

    /// One run, two jobs on two runners: both runners name their job.
    @Test func runningRunCarriesJobsAndRunnersGetAssignments() async throws {
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/runs/9/jobs") { return Self.jobsJSON }
            if path.contains("/jobs") { return Data(#"{"jobs":[]}"#.utf8) }
            return Data(#"{"workflow_runs":[{"id":9,"name":"package-tests","status":"in_progress"},{"id":10,"name":"CI","status":"queued"}]}"#.utf8)
        }
        let runs = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: false, busyRunners: ["build-mac", "build-mac-2"], fetch: fetch).runs
        #expect(runs.first { $0.id == 9 }?.activeJobs.count == 2)
        #expect(runs.first { $0.id == 10 }?.phase == .waiting, "no job of run 10 runs yet")
        let assignments = GitHubProvider.assignments(from: runs)
        #expect(assignments[RunnerKey(repository: "o/app", runner: "build-mac")] == RunnerAssignment(job: "app-builds", workflow: "package-tests", repository: "o/app"))
        #expect(assignments[RunnerKey(repository: "o/app", runner: "build-mac-2")]?.job == "package-tests")
    }

    @Test func failedJobLookupKeepsTheRun() async throws {
        struct Offline: Error {}
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/jobs") { throw Offline() }
            return Data(#"{"workflow_runs":[{"id":9,"name":"package-tests","status":"in_progress"}]}"#.utf8)
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: false, busyRunners: ["build-mac"], fetch: fetch)
        #expect(result.runs.map(\.id) == [9])
        #expect(result.runs[0].activeJobs.isEmpty)
    }
}

@Suite struct QueuedRunJobTests {
    /// GitHub lists the run as queued, but one of its jobs already runs on a local runner.
    @Test func queuedRunWithRunningJobIsShownAsRunning() async throws {
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/runs/20/jobs") {
                return Data(#"{"jobs":[{"name":"app-builds","status":"in_progress","runner_name":"build-mac"},{"name":"hosted-tests","status":"queued","runner_name":null}]}"#.utf8)
            }
            if path.contains("/jobs") { return Data(#"{"jobs":[]}"#.utf8) }
            return Data(#"{"workflow_runs":[{"id":20,"name":"package-tests","status":"queued"},{"id":21,"name":"package-tests","status":"queued"}]}"#.utf8)
        }
        let runs = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: false, busyRunners: ["build-mac"], fetch: fetch).runs
        #expect(runs.first { $0.id == 20 }?.phase == .running)
        #expect(runs.first { $0.id == 21 }?.phase == .waiting)
        #expect(GitHubProvider.assignments(from: runs)[RunnerKey(repository: "o/app", runner: "build-mac")]?.job == "app-builds")
    }

    @Test func jobLookupsAreCapped() async throws {
        let calls = Calls()
        let ids = (1...25).map { #"{"id":\#($0),"name":"CI","status":"queued"}"# }.joined(separator: ",")
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/jobs") { calls.record(path); return Data(#"{"jobs":[]}"#.utf8) }
            return Data(#"{"workflow_runs":[\#(ids)]}"#.utf8)
        }
        _ = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: false, busyRunners: ["never-found"], fetch: fetch)
        #expect(calls.all.count == GitHubProvider.maxJobLookups)
    }

    @Test func noBusyRunnerNoJobLookups() async throws {
        let calls = Calls()
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/jobs") { calls.record(path); return Data(#"{"jobs":[]}"#.utf8) }
            return Data(#"{"workflow_runs":[{"id":1,"name":"CI","status":"in_progress"}]}"#.utf8)
        }
        _ = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: false, fetch: fetch)
        #expect(calls.all.isEmpty)
    }

    /// Lookups stop as soon as every busy runner is assigned.
    @Test func lookupsStopWhenAllBusyRunnersAreAssigned() async throws {
        let calls = Calls()
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/runs/1/jobs") { calls.record(path); return Data(#"{"jobs":[{"name":"t","status":"in_progress","runner_name":"mac-a"}]}"#.utf8) }
            if path.contains("/jobs") { calls.record(path); return Data(#"{"jobs":[]}"#.utf8) }
            return Data(#"{"workflow_runs":[{"id":1,"name":"CI","status":"in_progress"},{"id":2,"name":"CI","status":"queued"},{"id":3,"name":"CI","status":"queued"}]}"#.utf8)
        }
        _ = try await GitHubProvider.activeRuns(in: "a/b", previous: [], sweep: false, busyRunners: ["mac-a"], fetch: fetch)
        #expect(calls.all.count == 1)
    }

    @Test func busyRunnersAreGroupedByRepository() {
        let runners = [
            LocalRunner(directory: "/r/1", name: "mac-a", repositoryURL: URL(string: "https://github.com/o/app"), state: .busy),
            LocalRunner(directory: "/r/2", name: "mac-b", repositoryURL: URL(string: "https://github.com/o/app"), state: .idle),
            LocalRunner(directory: "/r/3", name: "mac-c", repositoryURL: URL(string: "https://github.com/o/web"), state: .busy)
        ]
        #expect(GitHubProvider.busyRunners(runners) == ["o/app": ["mac-a"], "o/web": ["mac-c"]])
    }
}

@Suite struct RunnerKeyTests {
    private static func run(_ id: Int, repository: String, startedAt: TimeInterval, jobs: [WorkflowJob]) -> WorkflowRun {
        WorkflowRun(id: id, repository: repository, workflow: "CI \(id)", title: "", branch: "", phase: .running,
                    rawStatus: "in_progress", url: nil, startedAt: Date(timeIntervalSince1970: startedAt), activeJobs: jobs)
    }

    /// Two repositories with a runner of the same name (both default to the Mac's host name).
    @Test func sameRunnerNameInTwoRepositoriesStaysApart() {
        let runs = [
            Self.run(1, repository: "o/app", startedAt: 100, jobs: [WorkflowJob(name: "build", runnerName: "mac")]),
            Self.run(2, repository: "o/web", startedAt: 90, jobs: [WorkflowJob(name: "deploy", runnerName: "mac")])
        ]
        let assignments = GitHubProvider.assignments(from: runs)
        #expect(assignments[RunnerKey(repository: "o/app", runner: "mac")]?.job == "build")
        #expect(assignments[RunnerKey(repository: "o/web", runner: "mac")]?.job == "deploy")
    }

    /// `.runner` files may spell owner and repository differently from the API.
    @Test func repositoryAndRunnerMatchCaseInsensitively() throws {
        let runner = LocalRunner(directory: "/r", name: "Mac-A", repositoryURL: URL(string: "https://GitHub.com/owner/APP"), state: .busy)
        let runs = [Self.run(1, repository: "Owner/App", startedAt: 1, jobs: [WorkflowJob(name: "t", runnerName: "mac-a")])]
        let key = try #require(GitHubProvider.key(for: runner))
        #expect(GitHubProvider.assignments(from: runs)[key]?.job == "t")
        #expect(GitHubProvider.busyRunners([runner]) == ["owner/app": ["mac-a"]])
    }

    /// The sorted list puts the newest run first; an older run kept from an earlier refresh that
    /// still lists the same runner must not override it.
    @Test func newestRunWinsForARunner() {
        let byRepository = ["o/app": [
            Self.run(1, repository: "o/app", startedAt: 10, jobs: [WorkflowJob(name: "old", runnerName: "mac")]),
            Self.run(2, repository: "o/app", startedAt: 20, jobs: [WorkflowJob(name: "new", runnerName: "mac")])
        ]]
        let assignments = GitHubProvider.assignments(from: GitHubProvider.sorted(byRepository))
        #expect(assignments[RunnerKey(repository: "o/app", runner: "mac")]?.job == "new")
    }

    /// A failure other than 404 stops further job lookups for this refresh.
    @Test func jobLookupsStopOnFailure() async throws {
        struct RateLimited: Error {}
        let calls = Calls()
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/runs/2/jobs") { calls.record(path); throw GitHubProvider.NotFound() }
            if path.contains("/jobs") { calls.record(path); throw RateLimited() }
            return Data(#"{"workflow_runs":[{"id":1,"name":"CI","status":"queued","created_at":"2026-11-30T10:00:00Z"},{"id":2,"name":"CI","status":"queued","created_at":"2026-11-30T11:00:00Z"},{"id":3,"name":"CI","status":"queued","created_at":"2026-11-30T09:00:00Z"}]}"#.utf8)
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: false, busyRunners: ["mac"], fetch: fetch)
        #expect(result.runs.count == 3, "runs are kept")
        #expect(calls.all.count == 2, "404 on the newest run continues, the next failure stops")
    }
}
