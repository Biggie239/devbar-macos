import Foundation
import Testing
@testable import DevBarCore

private let base = Date(timeIntervalSince1970: 1_800_000_000)

private func simulator(_ id: String, usedBy: String? = nil, claim: Bool = false) -> Simulator {
    Simulator(
        udid: id, name: "Sim \(id)", runtime: "iOS 27.0", isPool: false,
        claim: claim ? SimulatorClaim(pid: 42, since: "2026-11-30T10:30:00", note: "acquire") : nil, usedBy: usedBy
    )
}

private func runner(_ name: String, _ state: LocalRunner.State) -> LocalRunner {
    LocalRunner(directory: "/tmp/actions-runner-\(name)", name: name, repositoryURL: nil, state: state)
}

private func run(_ id: Int, _ phase: WorkflowRun.Phase, ago: TimeInterval?) -> WorkflowRun {
    WorkflowRun(
        id: id, repository: "example/app", workflow: "CI", title: "t", branch: "main", phase: phase,
        rawStatus: "x", url: nil, startedAt: ago.map { base.addingTimeInterval(-$0) }
    )
}

private func ticket(_ id: String, _ phase: BuildTicket.Phase, ago: TimeInterval?) -> BuildTicket {
    BuildTicket(ticket: id, pid: 100, summary: "xcodebuild \(id)", startedAt: ago.map { base.addingTimeInterval(-$0) }, phase: phase)
}

private func server(_ pid: Int32, started: String = "Mon Nov 30 09:12:00 2026") -> DevServer {
    DevServer(pid: pid, processName: "node", ports: [5173], project: "web-app", commandLine: "node vite", startedRaw: started)
}

private func ids(_ entries: [PanelOverview.Entry]) -> [String] { entries.map(\.id) }

@Suite struct PanelOverviewListTests {
    @Test func onlyThingsThatDoSomethingAreListed() {
        let entries = PanelOverview.runningNow(
            simulators: [simulator("A"), simulator("B", usedBy: "xcodebuild"), simulator("C", claim: true)],
            runners: [runner("idle", .idle), runner("off", .offline), runner("busy", .busy)],
            runs: [],
            builds: [],
            servers: []
        )
        #expect(Set(ids(entries)) == ["sim-B", "sim-C", "runner-/tmp/actions-runner-busy"])
    }

    @Test func waitingComesBeforeRunningAndServersAreLast() {
        let entries = PanelOverview.runningNow(
            simulators: [simulator("A", usedBy: "xcodebuild")],
            runners: [],
            runs: [run(1, .running, ago: 60), run(2, .waiting, ago: 600)],
            builds: [ticket("b1", .building, ago: 30), ticket("b2", .waiting(position: 1), ago: 5)],
            servers: [server(700)]
        )
        // waiting (newest first): b2 (5 s), run 2 (600 s); then running (newest first): b1 (30 s), run 1 (60 s),
        // the simulator without a known start; the dev server last.
        #expect(ids(entries) == ["build-b2", "run-2", "build-b1", "run-1", "sim-A", "server-700"])
    }

    @Test func newestFirstWithinALevelAndUnknownStartsBehindKnownOnes() {
        let entries = PanelOverview.runningNow(
            simulators: [],
            runners: [],
            runs: [run(1, .running, ago: 600), run(2, .running, ago: nil), run(3, .running, ago: 30)],
            builds: [],
            servers: []
        )
        #expect(ids(entries) == ["run-3", "run-1", "run-2"])
    }

    @Test func serversAreOrderedAmongThemselvesNewestFirst() {
        let entries = PanelOverview.runningNow(
            simulators: [], runners: [], runs: [], builds: [],
            servers: [server(1, started: "Mon Nov 30 08:12:00 2026"), server(2, started: "Mon Nov 30 09:12:00 2026")]
        )
        #expect(ids(entries) == ["server-2", "server-1"])
    }

    @Test func busyRunnerUsesItsJobStartAndOrdersByIt() {
        let a = runner("a", .busy), b = runner("b", .busy)
        let entries = PanelOverview.runningNow(
            simulators: [], runners: [a, b],
            runs: [run(1, .running, ago: 120)], builds: [], servers: [],
            runnerSince: [a.id: base.addingTimeInterval(-600), b.id: base.addingTimeInterval(-10)]
        )
        #expect(ids(entries) == ["runner-\(b.id)", "run-1", "runner-\(a.id)"])
    }

    @Test func equalStartsKeepAStableOrder() {
        let runs = [run(5, .running, ago: 60), run(3, .running, ago: 60), run(4, .running, ago: 60)]
        let forward = PanelOverview.runningNow(simulators: [], runners: [], runs: runs, builds: [], servers: [])
        let backward = PanelOverview.runningNow(simulators: [], runners: [], runs: runs.reversed(), builds: [], servers: [])
        #expect(ids(forward) == ["run-3", "run-4", "run-5"])
        #expect(ids(backward) == ids(forward))
    }

    @Test func entriesKeepTheirAreaAndLevel() {
        let entries = PanelOverview.runningNow(
            simulators: [simulator("A", usedBy: "x")], runners: [runner("r", .busy)],
            runs: [run(1, .waiting, ago: 1)], builds: [ticket("b", .waiting(position: 2), ago: 1)], servers: [server(9)]
        )
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        #expect(byID["sim-A"]?.area == .simulators)
        #expect(byID["runner-/tmp/actions-runner-r"]?.area == .ci)
        #expect(byID["run-1"]?.area == .ci)
        #expect(byID["run-1"]?.level == .waiting)
        #expect(byID["build-b"]?.area == .builds)
        #expect(byID["build-b"]?.level == .waiting)
        #expect(byID["server-9"]?.area == .servers)
    }

    @Test func nothingRunningGivesAnEmptyList() {
        let entries = PanelOverview.runningNow(
            simulators: [simulator("A")], runners: [runner("r", .idle)], runs: [], builds: [], servers: []
        )
        #expect(entries.isEmpty)
    }

    @Test func problemLevelSortsFirst() {
        #expect(PanelOverview.Level.problem < .waiting)
        #expect(PanelOverview.Level.waiting < .running)
    }
}

@Suite struct PanelOverviewTileTests {
    private func reading(count: Int = 0, active: Int = 0, loaded: Bool = true, stale: Bool = false, at: Date? = nil) -> AreaReading {
        AreaReading(count: count, active: active, isLoaded: loaded, isStale: stale, lastSuccessAt: at)
    }

    @Test func activeEntriesAreCounted() {
        let tile = PanelOverview.tile(for: .builds, reading: reading(count: 3, active: 2))
        #expect(tile.count == 3)
        #expect(tile.subline == .active(2))
    }

    @Test func nothingActiveIsQuiet() {
        #expect(PanelOverview.tile(for: .servers, reading: reading(count: 1)).subline == .quiet)
        #expect(PanelOverview.tile(for: .servers, reading: reading()).subline == .quiet)
    }

    @Test func staleDataShowsTheLastCompleteReadInsteadOfACalmCount() {
        let tile = PanelOverview.tile(for: .ci, reading: reading(count: 2, active: 2, stale: true, at: base))
        #expect(tile.subline == .stale(since: base))
        #expect(tile.count == 2)
    }

    @Test func staleWithoutAnyCompleteReadSaysSo() {
        #expect(PanelOverview.tile(for: .ci, reading: reading(stale: true)).subline == .stale(since: nil))
    }

    @Test func beforeTheFirstReadItIsLoadingNotQuiet() {
        #expect(PanelOverview.tile(for: .simulators, reading: reading(loaded: false)).subline == .loading)
    }

    @Test func usedAndReservedSimulatorsCountAsActive() {
        let sims = [simulator("A"), simulator("B", usedBy: "x"), simulator("C", claim: true)]
        #expect(PanelOverview.simulatorsActive(sims) == 2)
    }

    @Test func onlyBusyRunnersCountAsActive() {
        #expect(PanelOverview.runnersActive([runner("a", .busy), runner("b", .idle), runner("c", .offline)]) == 1)
    }

    @Test func ciCombinesRunsAndRunners() {
        let runs = reading(count: 2, active: 2, at: base)
        let runners = reading(count: 3, active: 1, at: base)
        let combined = runs.combined(with: runners)
        #expect(combined.count == 5)
        #expect(combined.active == 3)
        #expect(!combined.isStale)
    }

    @Test func ciIsStaleWhenEitherPartIsAndNamesTheOldestStaleRead() {
        let old = base.addingTimeInterval(-600)
        let runs = reading(count: 1, active: 1, stale: true, at: old)
        let runners = reading(count: 1, active: 0, at: base)
        let combined = runs.combined(with: runners)
        #expect(combined.isStale)
        // Only the stale part counts: the fresh runner list does not make the runs newer.
        #expect(combined.lastSuccessAt == old)

        let both = runs.combined(with: reading(stale: true, at: base))
        #expect(both.lastSuccessAt == old)
    }

    @Test func ciStaleTimeIsUnknownIfAStalePartNeverReadCompletely() {
        let combined = reading(stale: true).combined(with: reading(stale: true, at: base))
        #expect(combined.lastSuccessAt == nil)
    }

    @Test func ciIsLoadedOnlyWhenBothPartsAre() {
        #expect(!reading(loaded: false).combined(with: reading()).isLoaded)
        #expect(reading().combined(with: reading()).isLoaded)
    }

    @Test func tilesCoverTheFourAreasInOrder() {
        #expect(Area.allCases == [.simulators, .ci, .builds, .servers])
    }

    // MARK: combined: every combination keeps the time honest

    @Test func freshAndFreshKeepTheOlderCompleteRead() {
        let old = base.addingTimeInterval(-600)
        let combined = reading(at: old).combined(with: reading(at: base))
        #expect(!combined.isStale)
        #expect(combined.lastSuccessAt == old)
        #expect(reading(at: base).combined(with: reading(at: old)).lastSuccessAt == old)
    }

    @Test func freshAndFreshWithAPartNeverReadHaveNoTime() {
        #expect(reading(at: base).combined(with: reading()).lastSuccessAt == nil)
        #expect(reading().combined(with: reading()).lastSuccessAt == nil)
    }

    @Test func freshAndStaleNameTheStalePartOnlyInBothOrders() {
        let old = base.addingTimeInterval(-600)
        let stale = reading(stale: true, at: old)
        let fresh = reading(at: base)
        #expect(stale.combined(with: fresh).lastSuccessAt == old)
        #expect(fresh.combined(with: stale).lastSuccessAt == old)
        #expect(fresh.combined(with: stale).isStale)
    }

    @Test func staleAndStaleNameTheOldestRead() {
        let old = base.addingTimeInterval(-600)
        let combined = reading(stale: true, at: base).combined(with: reading(stale: true, at: old))
        #expect(combined.lastSuccessAt == old)
    }

    @Test func staleNeverReadAndFreshHasNoTime() {
        let combined = reading(stale: true).combined(with: reading(at: base))
        #expect(combined.isStale)
        #expect(combined.lastSuccessAt == nil)
    }

    @Test func staleBeatsLoadingInATile() {
        let tile = PanelOverview.tile(for: .ci, reading: reading(loaded: false, stale: true, at: base))
        #expect(tile.subline == .stale(since: base))
    }

    // MARK: empty list

    private func tiles(_ readings: [AreaReading]) -> [AreaTile] {
        zip(Area.allCases, readings).map { PanelOverview.tile(for: $0, reading: $1) }
    }

    @Test func emptyListIsQuietOnlyWhenEveryAreaWasReadCompletely() {
        #expect(PanelOverview.emptyState(tiles: tiles([reading(), reading(), reading(), reading()])) == .quiet)
    }

    @Test func emptyListAdmitsStaleAreas() {
        let all = tiles([reading(), reading(stale: true, at: base), reading(), reading()])
        #expect(PanelOverview.emptyState(tiles: all) == .stale)
        // Never read completely is stale too.
        #expect(PanelOverview.emptyState(tiles: tiles([reading(stale: true), reading(), reading(), reading()])) == .stale)
    }

    @Test func emptyListIsLoadingBeforeTheFirstRead() {
        #expect(PanelOverview.emptyState(tiles: tiles([reading(loaded: false), reading(), reading(), reading()])) == .loading)
    }

    @Test func staleBeatsLoadingInTheEmptyList() {
        let all = tiles([reading(loaded: false), reading(stale: true, at: base), reading(), reading()])
        #expect(PanelOverview.emptyState(tiles: all) == .stale)
    }
}

@Suite struct PanelOverviewServerOrderTests {
    @Test func serverWithUnreadableStartSortsBehindKnownOnes() {
        let entries = PanelOverview.runningNow(
            simulators: [], runners: [], runs: [], builds: [],
            servers: [server(1, started: ""), server(2, started: "Mon Nov 30 09:12:00 2026")]
        )
        #expect(ids(entries) == ["server-2", "server-1"])
    }
}
