import Foundation
import Testing
@testable import DevBarCore

private let utc = TimeZone(identifier: "UTC")!
/// 2026-12-01 14:30:00 UTC
private let resetDate = Date(timeIntervalSince1970: 1_796_135_400)

private func ghFailure(_ message: String, status: Int32 = 1) -> CommandError {
    .failed(command: "gh", status: status, message: message)
}

private let coreLimit = "gh: API rate limit exceeded for user ID 42. If you reach out to GitHub Support for help, please include the request ID ABC. (HTTP 403)"
private let secondaryLimit = "gh: You have exceeded a secondary rate limit. Please wait a few minutes before you try again. (HTTP 403)"

private struct Offline: Error {}

/// Counts and records the paths a fake GitHub API was asked for.
private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String) { lock.withLock { paths.append(path) } }
    var all: [String] { lock.withLock { paths } }
}

// MARK: - Understandable errors

@Suite struct ErrorClassifierTests {
    @Test func coreLimitNamesTheResetTimeWhenKnown() {
        let error = ghFailure(coreLimit)
        #expect(ErrorClassifier.kind(of: error, source: .gitHub) == .rateLimited)
        #expect(ErrorClassifier.message(for: error, source: .gitHub, rateLimitReset: resetDate, timeZone: utc) == "GitHub-Kontingent aufgebraucht · wieder frei ab 14:30")
        #expect(ErrorClassifier.message(for: error, source: .gitHub) == "GitHub-Kontingent aufgebraucht", "lookup failed")
    }

    @Test func secondaryLimitIsThrottlingWithoutAResetTime() {
        for text in [secondaryLimit, "gh: You have triggered an abuse detection mechanism (HTTP 403)", "gh: Too Many Requests (HTTP 429)"] {
            let error = ghFailure(text)
            #expect(ErrorClassifier.kind(of: error, source: .gitHub) == .throttled, "\(text)")
            #expect(ErrorClassifier.message(for: error, source: .gitHub, rateLimitReset: resetDate) == "GitHub drosselt Anfragen · kurz warten")
        }
    }

    @Test func structuredStatusDecidesBeforeText() {
        #expect(ErrorClassifier.kind(of: ghFailure("gh: Bad credentials, see the rate limit documentation (HTTP 401)"), source: .gitHub) == .notSignedIn,
                "401 is never a quota error, whatever the text says")
        #expect(ErrorClassifier.kind(of: ghFailure("HTTP 401: Requires authentication (https://api.github.com/user/repos) API rate limit exceeded"), source: .gitHub) == .notSignedIn)
        #expect(ErrorClassifier.kind(of: ghFailure("gh: Resource not accessible by integration (HTTP 403)"), source: .gitHub) == .unreadable, "generic 403")
        #expect(ErrorClassifier.kind(of: ghFailure("gh: Not Found, API rate limit exceeded elsewhere (HTTP 404)"), source: .gitHub) == .unreadable, "another status is no quota")
        #expect(ErrorClassifier.kind(of: ghFailure("gh: Server Error (HTTP 502)"), source: .gitHub) == .unreadable)
    }

    @Test func statusIsReadFromBothGhFormats() {
        #expect(ErrorClassifier.httpStatus(in: "gh: Bad credentials (HTTP 401)") == 401)
        #expect(ErrorClassifier.httpStatus(in: "HTTP 404: Not Found (https://api.github.com/x)") == 404)
        #expect(ErrorClassifier.httpStatus(in: "error connecting to api.github.com") == nil)
    }

    @Test func withoutAStatusOnlyRecognizableGhMessagesCount() {
        #expect(ErrorClassifier.kind(of: ghFailure("gh: API rate limit exceeded for user ID 1."), source: .gitHub) == .rateLimited)
        #expect(ErrorClassifier.kind(of: ghFailure("something about a rate limit somewhere"), source: .gitHub) == .unreadable)
        let expected = "GitHub-CLI nicht angemeldet (gh auth login)"
        #expect(ErrorClassifier.message(for: ghFailure("To get started with GitHub CLI, please run:  gh auth login", status: 4), source: .gitHub) == expected)
        #expect(ErrorClassifier.message(for: ghFailure("gh: Bad credentials (HTTP 401)"), source: .gitHub) == expected)
    }

    @Test func networkErrorsSayUnreachable() {
        let error = ghFailure("error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com")
        #expect(ErrorClassifier.message(for: error, source: .gitHub) == "GitHub nicht erreichbar")
        #expect(ErrorClassifier.message(for: ghFailure("Get \"https://api.github.com\": dial tcp: lookup api.github.com: no such host"), source: .gitHub) == "GitHub nicht erreichbar")
    }

    @Test func timeoutNamesTheSourceNotTheCommand() {
        let error = CommandError.timedOut("/usr/bin/xcrun simctl list devices booted -j")
        #expect(ErrorClassifier.message(for: error, source: .local("Simulator-Liste")) == "Simulator-Liste antwortet nicht")
        #expect(ErrorClassifier.message(for: error, source: .gitHub) == "GitHub antwortet nicht")
    }

    @Test func missingToolShowsAFixedNameNeverAPath() {
        #expect(ErrorClassifier.message(for: CommandError.notFound("GitHub-CLI (gh)"), source: .gitHub) == "GitHub-CLI (gh) wurde nicht gefunden.")
        let withPath = ErrorClassifier.message(for: CommandError.notFound("/Users/me/tools/bin/xcrun"), source: .local("Simulator-Liste"))
        #expect(withPath == "xcrun wurde nicht gefunden.")
        #expect(!withPath.contains("/"))
    }

    @Test func anythingElseNeverShowsRawOutput() {
        let raw = "gh: something odd happened in /Users/me/secret-project (exit 7)"
        let message = ErrorClassifier.message(for: ghFailure(raw), source: .gitHub)
        #expect(message == "GitHub ließ sich nicht lesen")
        #expect(!message.contains("secret"))
        struct Strange: LocalizedError { var errorDescription: String? { "raw /private/path" } }
        #expect(ErrorClassifier.message(for: Strange(), source: .local("Prozessliste")) == "Prozessliste ließ sich nicht lesen")
    }

    @Test func gitHubWordingAppliesOnlyToGitHub() {
        let error = CommandError.failed(command: "simctl", status: 1, message: "API rate limit exceeded, gh auth login, error connecting to")
        #expect(ErrorClassifier.message(for: error, source: .local("Simulator-Liste")) == "Simulator-Liste ließ sich nicht lesen")
    }

    @Test func quotaKindIsOnlyForLimits() {
        #expect(ErrorClassifier.quotaKind(of: ghFailure(coreLimit)) == .rateLimited)
        #expect(ErrorClassifier.quotaKind(of: ghFailure(secondaryLimit)) == .throttled)
        #expect(ErrorClassifier.quotaKind(of: ghFailure("gh: Bad credentials (HTTP 401)")) == nil)
        #expect(ErrorClassifier.quotaKind(of: Offline()) == nil)
        #expect(ErrorClassifier.quotaKind(of: QuotaStopped(kind: .throttled)) == .throttled, "a request that was held back keeps the signal")
    }

    @Test func noticeNamesTheLastCompleteRead() {
        #expect(ErrorClassifier.notice("GitHub nicht erreichbar", since: resetDate, timeZone: utc) == "GitHub nicht erreichbar · letzter vollständiger Stand 14:30")
        #expect(ErrorClassifier.notice("GitHub nicht erreichbar", since: nil) == "GitHub nicht erreichbar", "never read completely")
    }

    @Test func clockUsesTwentyFourHourLocalTime() {
        #expect(ErrorClassifier.clock(resetDate, timeZone: utc) == "14:30")
        #expect(ErrorClassifier.clock(resetDate, timeZone: TimeZone(secondsFromGMT: 3600 * 9 + 5 * 60)!) == "23:35")
        #expect(ErrorClassifier.clock(resetDate - 3600 * 13, timeZone: utc) == "01:30", "leading zero")
    }
}

// MARK: - Rate limit: signal, gate, ownership

@Suite struct RateLimitTests {
    private static let exhausted = Data(#"{"resources":{"core":{"limit":5000,"used":5000,"remaining":0,"reset":1796135400},"graphql":{"remaining":10,"reset":1}}}"#.utf8)
    private static let available = Data(#"{"resources":{"core":{"limit":5000,"used":10,"remaining":4990,"reset":1796135400}}}"#.utf8)

    @Test func parsesTheCoreResetOnlyWhileTheQuotaIsUsedUp() {
        #expect(GitHubProvider.parseRateLimitReset(Self.exhausted) == resetDate)
        #expect(GitHubProvider.parseRateLimitReset(Self.available) == nil, "a secondary limit has no fixed time")
        #expect(GitHubProvider.parseRateLimitReset(Data("nonsense".utf8)) == nil)
        #expect(GitHubProvider.parseRateLimitReset(Data(#"{"resources":{}}"#.utf8)) == nil)
    }

    @Test func lookupUsesRateLimitEndpointAndSurvivesFailure() async {
        let asked = Requests()
        let reset = await GitHubProvider.rateLimitReset { path in
            asked.add(path)
            return Self.exhausted
        }
        #expect(reset == resetDate)
        #expect(asked.all == ["rate_limit"])
        #expect(await GitHubProvider.rateLimitReset { _ in throw Offline() } == nil)
    }

    @Test func statusMessageNamesTheLimitWhereverItCameFrom() {
        let limited = ghFailure(coreLimit)
        let all = GitHubProvider.statusMessage(failures: 3, repositories: 3, incomplete: 0, firstError: limited, rateLimitReset: resetDate, timeZone: utc)
        #expect(all == "GitHub-Kontingent aufgebraucht · wieder frei ab 14:30")
        let some = GitHubProvider.statusMessage(failures: 1, repositories: 3, incomplete: 0, firstError: limited, rateLimitReset: resetDate, timeZone: utc)
        #expect(some == all, "the limit explains a partial failure too")
        let sweepOnly = GitHubProvider.statusMessage(failures: 0, repositories: 3, incomplete: 1, firstError: nil, quota: .throttled)
        #expect(sweepOnly?.hasPrefix("GitHub drosselt Anfragen · kurz warten") == true, "no failed repository, still named")
        let other = GitHubProvider.statusMessage(failures: 1, repositories: 3, incomplete: 0, firstError: ghFailure("boom"))
        #expect(other == "1 Repos konnten nicht gelesen werden.")
        #expect(GitHubProvider.statusMessage(failures: 2, repositories: 2, incomplete: 0, firstError: ghFailure("boom /x/y")) == "GitHub ließ sich nicht lesen")
    }
}

/// Class "a detected quota limit is never lost and stops further requests", path by path:
/// main page, status sweep, per-run re-check, job lookup, and the other repositories of the refresh.
@Suite struct QuotaSignalTests {
    private static let runPage = Data(#"{"workflow_runs":[{"id":1,"name":"CI","status":"in_progress"}]}"#.utf8)
    private static let oldRun = WorkflowRun(
        id: 99, repository: "o/app", workflow: "CI", title: "", branch: "", phase: .waiting, rawStatus: "queued", url: nil, startedAt: nil,
        activeJobs: [WorkflowJob(name: "old-job", runnerName: "mac")]
    )

    @Test func limitInTheSweepKeepsTheFreshPageAndStopsFurtherRequests() async throws {
        let requests = Requests()
        let fetch: GitHubProvider.APIFetch = { path in
            requests.add(path)
            if path.contains("status=") { throw ghFailure(coreLimit) }
            return Self.runPage
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [Self.oldRun], sweep: true, fetch: fetch)
        #expect(result.quota == .rateLimited)
        #expect(result.incomplete)
        #expect(result.runs.map(\.id).sorted() == [1, 99], "fresh page kept, the known run carried over")
        #expect(result.unrefreshedRuns == 1, "the carried-over run was not re-read")
        #expect(requests.all.count == 2, "the page and the one failed sweep query; no re-check, no more statuses: \(requests.all)")
    }

    @Test func limitInAReCheckKeepsTheRunsAndStopsFurtherReChecks() async throws {
        let requests = Requests()
        let second = WorkflowRun(id: 98, repository: "o/app", workflow: "CI", title: "", branch: "", phase: .waiting, rawStatus: "queued", url: nil, startedAt: nil)
        let fetch: GitHubProvider.APIFetch = { path in
            requests.add(path)
            if path.contains("/runs/9") { throw ghFailure(secondaryLimit) }
            return Self.runPage
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [Self.oldRun, second], sweep: false, fetch: fetch)
        #expect(result.quota == .throttled)
        #expect(Set(result.runs.map(\.id)) == [1, 98, 99])
        #expect(result.unrefreshedRuns == 2, "both known runs were carried over")
        #expect(requests.all.filter { $0.contains("/runs/9") }.count == 1, "the second re-check was not sent: \(requests.all)")
    }

    @Test func limitInAJobLookupIsReportedAndStopsTheLookups() async throws {
        let requests = Requests()
        let fetch: GitHubProvider.APIFetch = { path in
            requests.add(path)
            if path.contains("/jobs") { throw ghFailure(coreLimit) }
            return Data(#"{"workflow_runs":[{"id":1,"status":"in_progress"},{"id":2,"status":"in_progress"}]}"#.utf8)
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: false, busyRunners: ["mac"], fetch: fetch)
        #expect(result.quota == .rateLimited)
        #expect(requests.all.filter { $0.contains("/jobs") }.count == 1)
    }

    @Test func aPlainFailureIsNoQuotaSignalButIsCarriedToTheNotice() async throws {
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("/runs/99") { throw Offline() }
            return Self.runPage
        }
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [Self.oldRun], sweep: false, fetch: fetch)
        #expect(result.quota == nil)
        #expect(result.unrefreshedRuns == 1)
        #expect(result.partialError != nil, "the concrete error is carried to the notice")
        #expect(result.runs.first { $0.id == 99 }?.activeJobs.isEmpty == true, "old job data is never shown as current")
    }

    @Test func aCleanReadCarriesNothingOver() async throws {
        let result = try await GitHubProvider.activeRuns(in: "o/app", previous: [], sweep: true, fetch: { _ in Self.runPage })
        #expect(result.quota == nil)
        #expect(result.unrefreshedRuns == 0)
    }

    @Test func refreshStopsAllRepositoriesAfterTheFirstLimit() async {
        let requests = Requests()
        // Two repositories in parallel: whichever hits the limit first holds the other back.
        let fetch: GitHubProvider.APIFetch = { path in
            requests.add(path)
            if path.contains("repos/a/one/") { throw ghFailure(coreLimit) }
            try? await Task.sleep(for: .milliseconds(100))
            return Data(#"{"workflow_runs":[]}"#.utf8)
        }
        let result = await GitHubProvider.refresh(repositories: ["a/one", "b/two", "c/three"], state: .init(), now: Date(), sweepInterval: 600, fetch: fetch)
        #expect(result.quota == .rateLimited)
        #expect(result.firstError.flatMap(ErrorClassifier.quotaKind(of:)) == .rateLimited)
        #expect(!result.isComplete)
        #expect(requests.all.count <= 3, "at most the first page per repository, nothing after the limit: \(requests.all)")
        #expect(!requests.all.contains { $0.contains("status=") }, "no sweep after the limit")
    }

    @Test func refreshReportsALimitThatOnlyCameFromASweep() async {
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("status=") { throw ghFailure(secondaryLimit) }
            return Data(#"{"workflow_runs":[]}"#.utf8)
        }
        let result = await GitHubProvider.refresh(repositories: ["a/one"], state: .init(), now: Date(), sweepInterval: 600, fetch: fetch)
        #expect(result.failures == 0, "no repository failed, yet the signal must not be lost")
        #expect(result.quota == .throttled)
        #expect(!result.isComplete)
    }

    @Test func refreshPrefersALimitError() async {
        let fetch: GitHubProvider.APIFetch = { path in
            if path.contains("repos/a/one/") { throw Offline() }
            if path.contains("repos/b/Two/") { throw ghFailure(coreLimit) }
            return Data(#"{"workflow_runs":[]}"#.utf8)
        }
        let result = await GitHubProvider.refresh(repositories: ["a/one", "b/Two", "c/three"], state: .init(), now: Date(), sweepInterval: 600, fetch: fetch)
        #expect(result.failures >= 2)
        #expect(result.firstError.flatMap(ErrorClassifier.quotaKind(of:)) == .rateLimited, "the limit wins over an earlier plain failure")
    }

    @Test func aFullyReadRefreshIsComplete() async {
        let result = await GitHubProvider.refresh(
            repositories: ["a/one", "B/Two"], state: .init(), now: Date(), sweepInterval: 600,
            fetch: { _ in Data(#"{"workflow_runs":[]}"#.utf8) }
        )
        #expect(result.isComplete)
    }
}

/// The store's ordering rules (`GitHubRefreshControl`): who may write, who may start the wait,
/// who may change it. Each scenario is a path through overlap and cancellation.
@Suite struct RefreshControlTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func aDetectedLimitWaitsImmediatelyAndBlocksNewRefreshes() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let first = try #require(firstResult)
        let call1 = control.accept(quota: .rateLimited, ticket: first, cancelled: false, now: t0 + 1)
        #expect(call1)
        #expect(control.gate.isBlocking(at: t0 + 2), "before any reset lookup finished")
        _ = control.end(cancelled: false)
        let call2 = control.begin(now: t0 + 2, cancelled: false)
        #expect(call2 == nil, "a refresh requested after a cancel action cannot start meanwhile")
        #expect(control.isCurrent(first, cancelled: false), "the skipped start replaced nothing")
    }

    @Test func theResetLookupMayOnlyAdjustTheDeadlineOfTheSameRefresh() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let first = try #require(firstResult)
        _ = control.accept(quota: .rateLimited, ticket: first, cancelled: false, now: t0)
        let call3 = control.applyReset(t0 + 1800, ticket: first, cancelled: false, now: t0 + 1)
        #expect(call3)
        #expect(control.gate.until == t0 + 1800)
        #expect(control.gate.isBlocking(at: t0 + 1799))
        #expect(!control.gate.isBlocking(at: t0 + 1800))
    }

    @Test func aStaleResetAnswerChangesNothing() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let first = try #require(firstResult)
        _ = control.end(cancelled: false)
        let secondResult = control.begin(now: t0, cancelled: false)
        let second = try #require(secondResult)
        // `first` was replaced before its quota signal arrived: dropped completely.
        let call4 = control.accept(quota: .rateLimited, ticket: first, cancelled: false, now: t0 + 1)
        #expect(!call4)
        #expect(!control.gate.isBlocking(at: t0 + 1))
        let call5 = control.applyReset(t0 + 1800, ticket: first, cancelled: false, now: t0 + 1)
        #expect(!call5)
        let call6 = control.accept(quota: .rateLimited, ticket: second, cancelled: false, now: t0 + 1)
        #expect(call6, "the newer refresh decides")
        #expect(control.gate.isBlocking(at: t0 + 2))
        // The answer for the replaced refresh arrives late and must not move the newer wait.
        let call7 = control.applyReset(t0 + 5, ticket: first, cancelled: false, now: t0 + 2)
        #expect(!call7)
        #expect(control.gate.until == t0 + 1 + RateLimitGate.fallbackBackoff)
    }

    @Test func anOlderRefreshThatSucceededCannotDropADetectedLimit() throws {
        var control = GitHubRefreshControl()
        let olderResult = control.begin(now: t0, cancelled: false)
        let older = try #require(olderResult)
        // The limit is detected by a refresh that returned first ...
        control.gateForTest(.rateLimited, generation: older.generation, now: t0 + 1)
        // ... and the older (still latest) refresh finishes without a signal, having started before the wait ended.
        let call8 = control.accept(quota: nil, ticket: older, cancelled: false, now: t0 + 2)
        #expect(call8)
        #expect(control.gate.isBlocking(at: t0 + 3), "success from before the reset proves nothing")
    }

    @Test func aRefreshStartedAfterTheResetEndsTheWait() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let first = try #require(firstResult)
        _ = control.accept(quota: .throttled, ticket: first, cancelled: false, now: t0)
        _ = control.end(cancelled: false)
        let after = t0 + RateLimitGate.throttleBackoff
        let nextResult = control.begin(now: after, cancelled: false)
        let next = try #require(nextResult)
        let call9 = control.accept(quota: nil, ticket: next, cancelled: false, now: after + 1)
        #expect(call9)
        #expect(control.gate.until == nil)
    }

    @Test func throttlingWaitsShortAndNeedsNoResetTime() throws {
        var control = GitHubRefreshControl()
        let ticketResult = control.begin(now: t0, cancelled: false)
        let ticket = try #require(ticketResult)
        _ = control.accept(quota: .throttled, ticket: ticket, cancelled: false, now: t0)
        #expect(control.gate.until == t0 + RateLimitGate.throttleBackoff)
    }

    @Test func aCancelledRefreshWritesNothingAndSetsNoGate() throws {
        var control = GitHubRefreshControl()
        let ticketResult = control.begin(now: t0, cancelled: false)
        let ticket = try #require(ticketResult)
        #expect(!control.isCurrent(ticket, cancelled: true))
        let call10 = control.accept(quota: .rateLimited, ticket: ticket, cancelled: true, now: t0 + 1)
        #expect(!call10)
        #expect(!control.gate.isBlocking(at: t0 + 2))
        // Cancelled while the reset lookup was running: the provisional wait stays, the section is not written.
        _ = control.end(cancelled: true)
        let liveResult = control.begin(now: t0 + 3, cancelled: false)
        let live = try #require(liveResult)
        let call11 = control.accept(quota: .rateLimited, ticket: live, cancelled: false, now: t0 + 4)
        #expect(call11)
        let call12 = control.applyReset(t0 + 900, ticket: live, cancelled: true, now: t0 + 5)
        #expect(!call12)
        #expect(control.gate.until == t0 + 4 + RateLimitGate.fallbackBackoff, "deadline untouched by the cancelled continuation")
        #expect(control.gate.isBlocking(at: t0 + 6))
    }

    @Test func aCancelledTaskDoesNotStartARefresh() {
        var control = GitHubRefreshControl()
        let call13 = control.begin(now: t0, cancelled: true)
        #expect(call13 == nil)
        #expect(control.counter.latest == 0)
    }

    @Test func aPastResetTimeIsNotTrusted() throws {
        var control = GitHubRefreshControl()
        let ticketResult = control.begin(now: t0, cancelled: false)
        let ticket = try #require(ticketResult)
        _ = control.accept(quota: .rateLimited, ticket: ticket, cancelled: false, now: t0)
        _ = control.applyReset(t0 - 10, ticket: ticket, cancelled: false, now: t0 + 1)
        #expect(control.gate.until == t0 + RateLimitGate.fallbackBackoff)
        _ = control.applyReset(nil, ticket: ticket, cancelled: false, now: t0 + 1)
        #expect(control.gate.until == t0 + RateLimitGate.fallbackBackoff)
    }

    @Test func localGenerationsRejectReplacedAndCancelledResults() {
        var counter = GenerationCounter()
        let first = counter.next()
        let second = counter.next()
        #expect(!counter.accepts(first, cancelled: false))
        #expect(counter.accepts(second, cancelled: false))
        #expect(!counter.accepts(second, cancelled: true), "latest but cancelled, also on the error path")
    }
}

private extension GitHubRefreshControl {
    /// Puts the gate into the state another refresh's accepted signal leaves behind.
    mutating func gateForTest(_ kind: ErrorClassifier.Kind, generation: Int, now: Date) {
        let ticket = Ticket(generation: generation, startedAt: now)
        _ = accept(quota: kind, ticket: ticket, cancelled: false, now: now)
    }
}

@Suite struct RefreshLoopTests {
    @Test func aCancelledSleepEndsTheLoopWithoutAnotherRefresh() async {
        let count = Requests()
        let task = Task {
            await RefreshLoop.run(
                every: .seconds(1), sleepFirst: true,
                sleep: { _ in throw CancellationError() },
                refresh: { count.add("refresh") }
            )
        }
        await task.value
        #expect(count.all.isEmpty, "sleepFirst: nothing runs after the sleep failed")
    }

    @Test func refreshThenSleepStopsAfterTheCancelledSleep() async {
        let count = Requests()
        await RefreshLoop.run(
            every: .seconds(1), sleepFirst: false,
            sleep: { _ in throw CancellationError() },
            refresh: { count.add("refresh") }
        )
        #expect(count.all == ["refresh"], "one refresh, then the loop ends")
    }

    @Test func aTaskCancelledDuringARefreshDoesNotRefreshAgain() async {
        let count = Requests()
        let started = AsyncStream<Void>.makeStream()
        let task = Task {
            await RefreshLoop.run(every: .milliseconds(1), sleepFirst: true) {
                count.add("refresh")
                started.continuation.yield()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in started.stream { break }
        task.cancel()
        await task.value
        #expect(count.all == ["refresh"])
    }
}

