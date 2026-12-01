import Foundation
import Testing
@testable import DevBarCore

private struct Offline: Error {}

private let t0 = Date(timeIntervalSince1970: 1_000_000)

/// A busy runner shows a job only if this refresh found a fresh job on its name, the local worker is
/// the same right before and right after the GitHub fetch, and the job started no earlier than that
/// worker (within a tolerance).
@Suite struct RunnerJobBindingTests {
    private static let workerA = ProcessIdentity(pid: 500, startedRaw: "Mon Nov 30 15:00:00 2026")
    private static let workerB = ProcessIdentity(pid: 501, startedRaw: "Mon Nov 30 15:20:00 2026")
    private static let key = RunnerKey(repository: "o/app", runner: "mac")

    private func start(_ worker: ProcessIdentity) -> Date { ProcessSnapshot.parseStart(worker.startedRaw)! }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private func runner(_ state: LocalRunner.State = .busy, worker: ProcessIdentity?) -> LocalRunner {
        LocalRunner(directory: "/tmp/runner", name: "Mac", repositoryURL: URL(string: "https://github.com/O/App"), state: state, worker: worker)
    }

    /// One refresh whose only running job is on runner `mac`; `started_at` is left out for a nil
    /// `jobStart` without `raw`, or taken as the given raw text.
    private func refresh(
        jobStart: Date?, raw: String? = nil, sweepFails: Bool = false, workers: [RunnerKey: ProcessIdentity]
    ) async -> GitHubProvider.RefreshResult {
        let stamp = (raw ?? jobStart.map(iso)).map { ",\"started_at\":\"\($0)\"" } ?? ""
        let jobs = "{\"jobs\":[{\"name\":\"build\",\"status\":\"in_progress\",\"runner_name\":\"MAC\"\(stamp)}]}"
        return await GitHubProvider.refresh(
            repositories: ["o/app"], state: .init(), now: t0, sweepInterval: 600,
            busyRunners: ["o/app": ["mac"]], workers: workers,
            fetch: { path in
                if path.contains("/jobs") { return Data(jobs.utf8) }
                if path.contains("status="), sweepFails { throw Offline() }
                return Data(#"{"workflow_runs":[{"id":1,"status":"in_progress"}]}"#.utf8)
            }
        )
    }

    private func shown(_ runner: LocalRunner, _ assignments: [RunnerKey: GitHubProvider.BoundAssignment], localCurrent: Bool = true) -> String? {
        switch GitHubProvider.job(for: runner, assignments: assignments, localCurrent: localCurrent) {
        case .assigned(let assignment)?: assignment.job
        case .unknown?: "unknown"
        case nil: nil
        }
    }

    @Test func stableWorkerWithAJobThatStartedAfterItIsShown() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), kept) == "build")
    }

    @Test func freshMatchAfterAPartialSweepStillShows() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, sweepFails: true, workers: [Self.key: Self.workerA])
        #expect(result.incomplete == 1)
        let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), kept) == "build")
    }

    /// A ends and B starts while the fetch runs, and GitHub already returns B's job.
    @Test func workerChangeDuringTheFetchIsUnknown() async {
        let result = await refresh(jobStart: start(Self.workerB) + 20, workers: [Self.key: Self.workerA])
        let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: [Self.key: Self.workerB])
        #expect(kept.isEmpty, "before and after samples differ")
        #expect(shown(runner(worker: Self.workerB), kept) == "unknown")
        #expect(shown(runner(worker: Self.workerB), result.freshAssignments) == "unknown", "bound to A, not B")
    }

    /// GitHub still reports A's job while the local sample already has B.
    @Test func olderJobWhileTheLocalWorkerIsAlreadyNewIsUnknown() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerB])
        let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: [Self.key: Self.workerB])
        #expect(kept[Self.key] != nil, "the worker is stable around the fetch")
        #expect(shown(runner(worker: Self.workerB), kept) == "unknown", "the job started 20 minutes before this worker")
    }

    @Test func failedLocalReadAfterTheFetchIsUnknown() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        #expect(!result.freshAssignments.isEmpty)
        let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: nil)
        #expect(kept.isEmpty)
        #expect(shown(runner(worker: Self.workerA), kept) == "unknown")
    }

    @Test func workerMissingAfterTheFetchIsUnknown() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        #expect(GitHubProvider.confirmed(result.freshAssignments, workersAfter: [:]).isEmpty)
    }

    @Test func missingOrUnreadableStartedAtIsUnknown() async {
        let missing = await refresh(jobStart: nil, workers: [Self.key: Self.workerA])
        let unreadable = await refresh(jobStart: nil, raw: "yesterday-ish", workers: [Self.key: Self.workerA])
        for result in [missing, unreadable] {
            let kept = GitHubProvider.confirmed(result.freshAssignments, workersAfter: [Self.key: Self.workerA])
            #expect(shown(runner(worker: Self.workerA), kept) == "unknown")
        }
    }

    @Test func aJobMayHaveStartedSlightlyBeforeItsWorkerButNotMuchEarlier() async {
        let skew = await refresh(jobStart: start(Self.workerA) - 1, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), skew.freshAssignments) == "build", "within the 2 s clock tolerance")
        // A predecessor's job that started 30 s before the new worker must not be attributed to it.
        let predecessor = await refresh(jobStart: start(Self.workerA) - 30, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), predecessor.freshAssignments) == "unknown")
        let tooEarly = await refresh(jobStart: start(Self.workerA) - 90, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), tooEarly.freshAssignments) == "unknown")
    }

    @Test func aStaleLocalSampleShowsNoJob() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), result.freshAssignments, localCurrent: false) == "unknown")
        #expect(shown(runner(worker: Self.workerA), result.freshAssignments, localCurrent: true) == "build")
    }

    @Test func newWorkerOnTheSameRunnerNameIsUnknownUntilItsOwnFreshMatch() async {
        let first = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: Self.workerA), first.freshAssignments) == "build")
        #expect(shown(runner(.idle, worker: nil), first.freshAssignments) == nil, "idle runners are unchanged")
        #expect(shown(runner(worker: Self.workerB), first.freshAssignments) == "unknown")
        let second = await refresh(jobStart: start(Self.workerB) + 20, workers: [Self.key: Self.workerB])
        #expect(shown(runner(worker: Self.workerB), second.freshAssignments) == "build")
    }

    @Test func reusedPidWithAnotherStartTimeIsAnotherWorker() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        let reused = ProcessIdentity(pid: 500, startedRaw: "Mon Nov 30 16:00:00 2026")
        #expect(shown(runner(worker: reused), result.freshAssignments) == "unknown")
    }

    @Test func aRunnerThatHadNoWorkerBeforeTheFetchHasNoBinding() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [:])
        #expect(result.freshAssignments.isEmpty)
    }

    @Test func busyRunnerWithoutAWorkerOrRepositoryIsUnknown() async {
        let result = await refresh(jobStart: start(Self.workerA) + 20, workers: [Self.key: Self.workerA])
        #expect(shown(runner(worker: nil), result.freshAssignments) == "unknown")
        let noRepo = LocalRunner(directory: "/tmp/r", name: "mac", repositoryURL: nil, state: .busy, worker: Self.workerA)
        #expect(shown(noRepo, result.freshAssignments) == "unknown")
    }

    @Test func workersAreReadFromAProcessSnapshot() {
        let snapshot = ProcessSnapshot.parse("""
          500     1 Mon Nov 30 15:00:00 2026     /Users/me/actions-runner-a/bin/Runner.Worker spawnclient 1 2
          501     1 Mon Nov 30 15:00:00 2026     /Users/me/actions-runner-b/bin/Runner.Listener run
        """)
        let a = LocalRunner(directory: "/Users/me/actions-runner-a", name: "mac", repositoryURL: URL(string: "https://github.com/o/app"), state: .busy)
        let b = LocalRunner(directory: "/Users/me/actions-runner-b", name: "mac-2", repositoryURL: URL(string: "https://github.com/o/app"), state: .idle)
        let workers = GitHubProvider.workers(of: [a, b], in: snapshot)
        #expect(workers == [RunnerKey(repository: "o/app", runner: "mac"): ProcessIdentity(pid: 500, startedRaw: "Mon Nov 30 15:00:00 2026")])
    }

    @Test func aFailedRepositoryOrCarriedOverRunYieldsNoFreshJob() async {
        let failed = await GitHubProvider.refresh(
            repositories: ["o/app"], state: .init(), now: t0, sweepInterval: 600,
            busyRunners: ["o/app": ["mac"]], workers: [Self.key: Self.workerA], fetch: { _ in throw Offline() }
        )
        #expect(failed.freshAssignments.isEmpty)
        var old = WorkflowRun(id: 9, repository: "o/app", workflow: "CI", title: "", branch: "", phase: .running, rawStatus: "in_progress", url: nil, startedAt: nil)
        old.activeJobs = [WorkflowJob(name: "build", runnerName: "mac", startedAt: start(Self.workerA) + 20)]
        var state = GitHubProvider.RunsState()
        state.byRepository = ["o/app": [old]]
        state.lastSweep = ["o/app": t0]
        let carried = await GitHubProvider.refresh(
            repositories: ["o/app"], state: state, now: t0 + 30, sweepInterval: 600,
            busyRunners: ["o/app": ["mac"]], workers: [Self.key: Self.workerA],
            fetch: { path in
                if path.contains("/runs/9") && !path.contains("/jobs") { throw Offline() }
                if path.contains("/jobs") { return Data(#"{"jobs":[]}"#.utf8) }
                return Data(#"{"workflow_runs":[]}"#.utf8)
            }
        )
        #expect(carried.unrefreshedRuns == 1)
        #expect(carried.freshAssignments.isEmpty, "the old job is not this refresh's finding")
    }
}
