import Foundation

/// Unfinished GitHub Actions runs across recently active repositories, via the `gh` CLI.
public enum GitHubProvider {
    public static let activeStatuses: Set<String> = ["queued", "in_progress", "waiting", "pending", "requested"]
    /// Repositories without a push in this window are skipped to save API calls.
    public static let recentWindow: TimeInterval = 14 * 24 * 3600
    public static let maxRepositories = 15

    public static func ghPath() throws -> String {
        guard let path = CommandRunner.locate("gh") else { throw CommandError.notFound("GitHub-CLI (gh)") }
        return path
    }

    /// Recently pushed repositories the signed-in user can see.
    public static func recentRepositories(now: Date = Date()) async throws -> [String] {
        let result = try await CommandRunner.runChecked(
            try ghPath(),
            ["api", "user/repos?sort=pushed&direction=desc&per_page=50&affiliation=owner,collaborator,organization_member"]
        )
        return try parseRepositories(result.stdout, now: now)
    }

    public static func parseRepositories(_ data: Data, now: Date) throws -> [String] {
        struct Repo: Decodable {
            let full_name: String
            let pushed_at: String?
            let archived: Bool?
        }
        let repos = try JSONDecoder().decode([Repo].self, from: data)
        let iso = ISO8601DateFormatter()
        return repos
            .filter { $0.archived != true }
            .filter { repo in
                guard let pushed = repo.pushed_at.flatMap(iso.date(from:)) else { return false }
                return now.timeIntervalSince(pushed) <= recentWindow
            }
            .prefix(maxRepositories)
            .map(\.full_name)
    }

    /// Reads one GitHub API path and returns the response body.
    public typealias APIFetch = @Sendable (String) async throws -> Data

    /// The API answered 404: the resource is gone (for example a deleted run).
    public struct NotFound: Error {}

    public static let liveFetch: APIFetch = { path in
        do {
            return try await CommandRunner.runChecked(try ghPath(), ["api", path]).stdout
        } catch CommandError.failed(_, _, let message) where message.contains("HTTP 404") {
            throw NotFound()
        }
    }

    public static let pageSize = 100
    /// Upper bound for job lookups per repository and refresh (GitHub API budget).
    public static let maxJobLookups = 10
    /// Upper bound for following pages in a status sweep.
    public static let maxSweepPages = 10

    /// Unfinished runs of one repository.
    ///
    /// The newest page carries recent runs with their current status. An older run can still be
    /// unfinished behind a full page of newer ones, so a `sweep` asks the server for each unfinished
    /// status separately; between sweeps, runs from `previous` that are not on the page are
    /// re-checked by id until they finish.
    ///
    /// `incomplete` is set when a sweep query failed: the fresh page still counts, and runs known
    /// from before are re-checked by id as if no sweep had been due.
    public static func activeRuns(
        in repository: String,
        previous: [WorkflowRun],
        sweep: Bool,
        busyRunners: Set<String> = [],
        fetch: APIFetch = liveFetch
    ) async throws -> (runs: [WorkflowRun], incomplete: Bool) {
        let page = try decodeRuns(try await fetch("repos/\(repository)/actions/runs?per_page=\(pageSize)"))
        var seen = Set(page.map(\.id))
        var runs = page.compactMap { makeRun($0, repository: repository) }

        var incomplete = false
        if sweep {
            sweeping: for status in activeStatuses.sorted() {
                for number in 1...maxSweepPages {
                    let batch: [RawRun]
                    do {
                        batch = try decodeRuns(try await fetch(
                            "repos/\(repository)/actions/runs?status=\(status)&per_page=\(pageSize)&page=\(number)"
                        ))
                    } catch {
                        incomplete = true
                        break sweeping
                    }
                    for raw in batch where seen.insert(raw.id).inserted {
                        if let run = makeRun(raw, repository: repository) { runs.append(run) }
                    }
                    if batch.count < pageSize { break }
                }
            }
        }
        if !sweep || incomplete {
            // A failed re-check must not hide the fresh page: a deleted run (404) is dropped,
            // any other failure keeps that one run as last known until the next check.
            for old in previous where seen.insert(old.id).inserted {
                do {
                    let raw = try JSONDecoder().decode(RawRun.self, from: try await fetch("repos/\(repository)/actions/runs/\(old.id)"))
                    if let run = makeRun(raw, repository: repository) { runs.append(run) }
                } catch is NotFound {
                    continue
                } catch {
                    runs.append(old)
                }
            }
        }
        // Which job each busy local runner works on. Jobs are only looked up while a busy runner of
        // this repository is still unassigned (the GitHub API budget is shared with other tools):
        // running runs first, then the newest (a run GitHub still lists as queued can already have a
        // job on a runner), at most `maxJobLookups` per refresh. A failed lookup leaves the run as is.
        var unassigned = busyRunners
        let order = runs.indices.sorted {
            if runs[$0].phase != runs[$1].phase { return runs[$0].phase == .running }
            return (runs[$0].startedAt ?? .distantPast) > (runs[$1].startedAt ?? .distantPast)
        }
        for index in order.prefix(maxJobLookups) where !unassigned.isEmpty {
            let data: Data
            do {
                data = try await fetch("repos/\(repository)/actions/runs/\(runs[index].id)/jobs?filter=latest&per_page=100")
            } catch is NotFound {
                continue  // the run was deleted meanwhile
            } catch {
                break  // rate limit, timeout or offline: stop instead of trying every remaining run
            }
            guard let jobs = try? parseRunningJobs(data) else { continue }
            runs[index].activeJobs = jobs
            if !jobs.isEmpty { runs[index].phase = .running }
            for job in jobs { if let runner = job.runnerName { unassigned.remove(RunnerKey.normalize(runner)) } }
        }
        return (runs, incomplete)
    }

    /// Only the jobs that are running, from a `GET …/actions/runs/{id}/jobs` response.
    public static func parseRunningJobs(_ data: Data) throws -> [WorkflowJob] {
        struct Response: Decodable {
            struct Job: Decodable {
                let name: String
                let status: String?
                let runner_name: String?
            }
            let jobs: [Job]
        }
        return try JSONDecoder().decode(Response.self, from: data).jobs
            .filter { $0.status == "in_progress" }
            .map { WorkflowJob(name: $0.name, runnerName: $0.runner_name.flatMap { $0.isEmpty ? nil : $0 }) }
    }

    /// Repository → names of local runners that are working right now (input for job lookups).
    /// Keys are lowercased (`RunnerKey.normalize`): GitHub treats repository and runner names
    /// case-insensitively, and a `.runner` file may spell them differently from the API.
    public static func busyRunners(_ runners: [LocalRunner]) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for runner in runners where runner.state == .busy {
            guard let repository = runner.repositoryURL.flatMap(repositoryName(from:)) else { continue }
            result[RunnerKey.normalize(repository), default: []].insert(RunnerKey.normalize(runner.name))
        }
        return result
    }

    /// Runner name → the job it runs, for the "Runner auf diesem Mac" rows.
    /// Runner names are unique only within a repository, so the key is repository plus runner.
    /// `runs` must be sorted by relevance (running first, newest first, as `sorted(_:)` returns);
    /// the first job found for a runner wins, so an older run kept from an earlier refresh cannot
    /// override a newer assignment.
    public static func assignments(from runs: [WorkflowRun]) -> [RunnerKey: RunnerAssignment] {
        var result: [RunnerKey: RunnerAssignment] = [:]
        for run in runs {
            for job in run.activeJobs {
                guard let runner = job.runnerName else { continue }
                let key = RunnerKey(repository: run.repository, runner: runner)
                if result[key] == nil {
                    result[key] = RunnerAssignment(job: job.name, workflow: run.workflow, repository: run.repository)
                }
            }
        }
        return result
    }

    /// The key for a local runner's row, or nil when its repository is unknown.
    public static func key(for runner: LocalRunner) -> RunnerKey? {
        runner.repositoryURL.flatMap(repositoryName(from:)).map { RunnerKey(repository: $0, runner: runner.name) }
    }

    /// Only the unfinished runs of a `GET …/actions/runs` response.
    public static func parseRuns(_ data: Data, repository: String) throws -> [WorkflowRun] {
        try decodeRuns(data).compactMap { makeRun($0, repository: repository) }
    }

    struct RawRun: Decodable {
        let id: Int
        let name: String?
        let display_title: String?
        let head_branch: String?
        let status: String?
        let html_url: String?
        let run_started_at: String?
        let created_at: String?
    }

    static func decodeRuns(_ data: Data) throws -> [RawRun] {
        struct Response: Decodable { let workflow_runs: [RawRun] }
        return try JSONDecoder().decode(Response.self, from: data).workflow_runs
    }

    static func makeRun(_ run: RawRun, repository: String) -> WorkflowRun? {
        guard let status = run.status, activeStatuses.contains(status) else { return nil }
        let iso = ISO8601DateFormatter()
        return WorkflowRun(
            id: run.id,
            repository: repository,
            workflow: run.name ?? "Workflow",
            title: run.display_title ?? "",
            branch: run.head_branch ?? "",
            phase: status == "in_progress" ? .running : .waiting,
            rawStatus: status,
            url: run.html_url.flatMap(URL.init(string:)).flatMap { LinkPolicy.isAllowed($0) ? $0 : nil },
            startedAt: (run.run_started_at ?? run.created_at).flatMap(iso.date(from:))
        )
    }

    /// State of the GitHub section between refreshes.
    public struct RunsState: Sendable {
        /// Last good runs per repository; a repository that fails keeps its entry.
        public var byRepository: [String: [WorkflowRun]] = [:]
        /// Last sweep attempt per repository, successful or not, so a failing repository
        /// retries the expensive sweep no more often than a healthy one.
        public var lastSweep: [String: Date] = [:]
        /// Repositories whose last sweep stopped early: older unfinished runs may be missing
        /// until a later sweep for that repository completes.
        public var incomplete: Set<String> = []

        public init() {}
    }

    /// Result of one repository in `refresh`, as a single concrete type for the task group.
    struct RepositoryOutcome: Sendable {
        let repository: String
        let runs: [WorkflowRun]
        let incomplete: Bool
        let error: (any Error)?
    }

    public struct RefreshResult: Sendable {
        public var state: RunsState
        public var failures: Int
        /// Repositories that may miss older unfinished runs (see `RunsState.incomplete`).
        public var incomplete: Int
        public var firstError: (any Error)?
    }

    /// One refresh of all repositories in parallel; each repository decides its own sweep.
    public static func refresh(
        repositories: [String],
        state: RunsState,
        now: Date,
        sweepInterval: TimeInterval,
        busyRunners: [String: Set<String>] = [:],
        fetch: @escaping APIFetch = liveFetch
    ) async -> RefreshResult {
        let due = Set(repositories.filter { state.lastSweep[$0].map { now.timeIntervalSince($0) >= sweepInterval } ?? true })
        // Each child returns one plain struct. A child result of nested generic types (a tuple
        // holding a Result of a labeled tuple) crashed optimized builds in the concurrency runtime
        // ("Pure virtual function called"); `scripts/smoke-release.sh` guards against a relapse.
        let outcomes = await withTaskGroup(of: RepositoryOutcome.self) { group in
            for repository in repositories {
                let known = state.byRepository[repository] ?? []
                let sweep = due.contains(repository)
                let busy = busyRunners[RunnerKey.normalize(repository)] ?? []
                group.addTask {
                    do {
                        let found = try await activeRuns(in: repository, previous: known, sweep: sweep, busyRunners: busy, fetch: fetch)
                        return RepositoryOutcome(repository: repository, runs: found.runs, incomplete: found.incomplete, error: nil)
                    } catch {
                        return RepositoryOutcome(repository: repository, runs: [], incomplete: false, error: error)
                    }
                }
            }
            var outcomes: [RepositoryOutcome] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
        var results: [String: Result<(runs: [WorkflowRun], incomplete: Bool), Error>] = [:]
        for outcome in outcomes {
            results[outcome.repository] = outcome.error.map { .failure($0) } ?? .success((outcome.runs, outcome.incomplete))
        }
        let merged = merge(previous: state.byRepository, repositories: repositories, results: results.mapValues { $0.map(\.runs) })

        var next = RunsState()
        next.byRepository = merged.byRepository
        next.lastSweep = state.lastSweep.filter { repositories.contains($0.key) }
        for repository in due { next.lastSweep[repository] = now }
        next.incomplete = state.incomplete.intersection(repositories)
        for repository in due {
            // Only a sweep that actually ran decides; a failed repository keeps its mark.
            guard case .success(let outcome)? = results[repository] else { continue }
            if outcome.incomplete { next.incomplete.insert(repository) } else { next.incomplete.remove(repository) }
        }
        let incomplete = next.incomplete.count
        let firstError = repositories.lazy.compactMap { if case .failure(let error)? = results[$0] { error } else { nil } }.first
        return RefreshResult(state: next, failures: merged.failures, incomplete: incomplete, firstError: firstError)
    }

    /// Text for the section's notice: failed and partly read repositories are both reported.
    public static func statusMessage(failures: Int, repositories: Int, incomplete: Int, firstError: (any Error)?) -> String? {
        var parts: [String] = []
        if failures > 0 {
            if failures == repositories, let firstError {
                parts.append(firstError.localizedDescription)
            } else {
                parts.append(String(localized: "\(failures) Repos konnten nicht gelesen werden."))
            }
        }
        if incomplete > 0 {
            parts.append(String(localized: "\(incomplete) Repos nur teilweise gelesen; ältere Läufe können fehlen."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Combines one refresh with the last good state: a repository that failed keeps its previous
    /// runs, repositories no longer in the list are dropped.
    public static func merge(
        previous: [String: [WorkflowRun]],
        repositories: [String],
        results: [String: Result<[WorkflowRun], Error>]
    ) -> (byRepository: [String: [WorkflowRun]], failures: Int) {
        var merged: [String: [WorkflowRun]] = [:]
        var failures = 0
        for repository in repositories {
            switch results[repository] {
            case .success(let runs)?:
                merged[repository] = runs
            case .failure?, nil:
                failures += 1
                if let old = previous[repository] { merged[repository] = old }
            }
        }
        return (merged, failures)
    }

    /// Running first, then newest first.
    public static func sorted(_ byRepository: [String: [WorkflowRun]]) -> [WorkflowRun] {
        byRepository.values.flatMap { $0 }.sorted {
            if $0.phase != $1.phase { return $0.phase == .running }
            if $0.startedAt != $1.startedAt { return ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
            return $0.id > $1.id
        }
    }

    /// `owner/repo` from a URL like `https://github.com/owner/repo`.
    public static func repositoryName(from url: URL) -> String? {
        let parts = url.path.split(separator: "/")
        guard url.host?.lowercased() == "github.com", parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    public static func cancel(_ run: WorkflowRun) async throws {
        _ = try await CommandRunner.runChecked(try ghPath(), ["run", "cancel", String(run.id), "-R", run.repository], timeout: 30)
    }
}
