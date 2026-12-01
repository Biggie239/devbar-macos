import Foundation
import Testing
@testable import DevBarCore

private struct Offline: Error {}

private final class Paths: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ path: String) { lock.withLock { items.append(path) } }
    var all: [String] { lock.withLock { items } }
}

private let t0 = Date(timeIntervalSince1970: 1_000_000)

// MARK: - Refreshes never overlap

/// Class "a quota signal always comes from the latest refresh": there is only ever one refresh
/// running, a request meanwhile becomes one follow-up, and the follow-up honours the gate.
@Suite struct SerializedRefreshTests {
    @Test func requestsWhileOneRunsBecomeOneFollowUp() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let first = try #require(firstResult)
        let b = control.begin(now: t0, cancelled: false)
        let c = control.begin(now: t0, cancelled: false)
        #expect(b == nil && c == nil)
        #expect(control.counter.latest == 1, "nothing overlapped, no generation was taken")
        #expect(control.isCurrent(first, cancelled: false))
        let ended1 = control.end(cancelled: false)
        #expect(ended1, "exactly one follow-up")
        let nextResult = control.begin(now: t0 + 1, cancelled: false)
        let next = try #require(nextResult)
        #expect(next.generation == 2)
        let ended2 = control.end(cancelled: false)
        #expect(!ended2, "the follow-up leaves none behind")
    }

    /// A starts, B is requested, A returns a limit: the follow-up must not send anything.
    @Test func limitOfTheRunningRefreshHoldsTheFollowUpBack() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let a = try #require(firstResult)
        let b = control.begin(now: t0 + 1, cancelled: false)
        #expect(b == nil)
        let accepted = control.accept(quota: .rateLimited, ticket: a, cancelled: false, now: t0 + 2)
        #expect(accepted, "A is the latest: its signal is never lost")
        let ended3 = control.end(cancelled: false)
        #expect(ended3, "B's follow-up is due ...")
        let followUp = control.begin(now: t0 + 3, cancelled: false)
        #expect(followUp == nil, "... but the gate holds")
        #expect(control.gate.isBlocking(at: t0 + 3))
        #expect(control.counter.latest == 1, "no second refresh ever started")
    }

    /// A starts, B is requested, A succeeds, the follow-up hits the limit: it is the latest and is kept.
    @Test func limitOfTheFollowUpIsKept() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let a = try #require(firstResult)
        _ = control.begin(now: t0 + 1, cancelled: false)
        let aOk = control.accept(quota: nil, ticket: a, cancelled: false, now: t0 + 2)
        #expect(aOk)
        let ended4 = control.end(cancelled: false)
        #expect(ended4)
        let nextResult = control.begin(now: t0 + 3, cancelled: false)
        let b = try #require(nextResult)
        let bLimited = control.accept(quota: .throttled, ticket: b, cancelled: false, now: t0 + 4)
        #expect(bLimited)
        #expect(control.gate.isBlocking(at: t0 + 5))
        let ended5 = control.end(cancelled: false)
        #expect(!ended5)
    }

    @Test func anOlderPayloadStillNeverOverwritesANewerOne() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        let a = try #require(firstResult)
        _ = control.end(cancelled: false)
        let nextResult = control.begin(now: t0 + 1, cancelled: false)
        let b = try #require(nextResult)
        #expect(!control.isCurrent(a, cancelled: false))
        let aAccepted = control.accept(quota: nil, ticket: a, cancelled: false, now: t0 + 2)
        #expect(!aAccepted)
        #expect(control.isCurrent(b, cancelled: false))
    }

    @Test func cancellationDropsTheFollowUp() throws {
        var control = GitHubRefreshControl()
        let firstResult = control.begin(now: t0, cancelled: false)
        _ = try #require(firstResult)
        _ = control.begin(now: t0, cancelled: false)
        let ended6 = control.end(cancelled: true)
        #expect(!ended6)
        #expect(!control.isRunning)
    }
}

// MARK: - Partial failure message

@Suite struct PartialFailureMessageTests {
    private static let page = Data(#"{"workflow_runs":[{"id":1,"name":"CI","status":"in_progress"}]}"#.utf8)

    private func twoRefreshes() async -> (full: GitHubProvider.RefreshResult, partial: GitHubProvider.RefreshResult) {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let full = await GitHubProvider.refresh(
            repositories: ["o/app"], state: .init(), now: start, sweepInterval: 10_000,
            fetch: { _ in Data(#"{"workflow_runs":[{"id":5,"name":"CI","status":"in_progress"}]}"#.utf8) }
        )
        let partial = await GitHubProvider.refresh(
            repositories: ["o/app"], state: full.state, now: start + 30, sweepInterval: 10_000,
            fetch: { path in
                if path.contains("/runs/5") { throw Offline() }
                return Self.page
            }
        )
        return (full, partial)
    }

    @Test func aFailedReCheckKeepingAnOldRunProducesANotice() async {
        let (full, partial) = await twoRefreshes()
        #expect(full.isComplete)
        #expect(partial.failures == 0, "the main page was fine")
        #expect(partial.unrefreshedRuns == 1)
        #expect(partial.firstPartialError != nil)
        #expect(!partial.isComplete)
        let message = GitHubProvider.statusMessage(
            failures: partial.failures, repositories: 1, incomplete: partial.incomplete,
            firstError: partial.firstError, quota: partial.quota, unrefreshed: partial.unrefreshedRuns
        )
        #expect(message == "Einige Läufe nicht aktualisiert.")
        #expect(ErrorClassifier.notice(message ?? "", since: t0, timeZone: TimeZone(identifier: "UTC")!).hasSuffix("letzter vollständiger Stand 13:46"))
    }

    @Test func aLimitMessageAlreadyExplainsUnrefreshedRuns() {
        let message = GitHubProvider.statusMessage(failures: 0, repositories: 1, incomplete: 0, firstError: nil, quota: .throttled, unrefreshed: 2)
        #expect(message == "GitHub drosselt Anfragen · kurz warten")
    }

    @Test func aCleanReadHasNoNotice() {
        #expect(GitHubProvider.statusMessage(failures: 0, repositories: 1, incomplete: 0, firstError: nil, unrefreshed: 0) == nil)
    }
}
