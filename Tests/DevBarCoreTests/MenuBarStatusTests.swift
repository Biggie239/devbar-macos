import Foundation
import Testing
@testable import DevBarCore

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private enum Reading { case calm, loading, stale }

private func tiles(_ readings: [Area: Reading] = [:]) -> [AreaTile] {
    Area.allCases.map { area in
        let reading: AreaReading
        switch readings[area, default: .calm] {
        case .calm: reading = AreaReading(count: 0, active: 0, isLoaded: true, isStale: false, lastSuccessAt: when)
        case .loading: reading = AreaReading(count: 0, active: 0, isLoaded: false, isStale: false, lastSuccessAt: nil)
        case .stale: reading = AreaReading(count: 0, active: 0, isLoaded: true, isStale: true, lastSuccessAt: when)
        }
        return PanelOverview.tile(for: area, reading: reading)
    }
}

private func entry(_ id: String, _ level: PanelOverview.Level, area: Area = .builds) -> PanelOverview.Entry {
    let server = DevServer(pid: 1, processName: "node", ports: [1], project: nil, commandLine: "node", startedRaw: "")
    return PanelOverview.Entry(id: id, area: area, level: level, since: nil, subject: .server(server))
}

@Suite struct MenuBarStatusTests {
    @Test func idleHasNoMarkNoCountAndSaysCalm() {
        let status = MenuBarStatus.make(entries: [], tiles: tiles())
        #expect(status.mark == nil)
        #expect(status.count == nil)
        #expect(status.label == "DevBar, ruhig")
    }

    @Test func runningOnlyIsBlueWithCount() {
        let status = MenuBarStatus.make(entries: [entry("a", .running), entry("b", .running), entry("c", .running)], tiles: tiles())
        #expect(status.mark == .running)
        #expect(status.count == 3)
        #expect(status.label == "DevBar, 3 aktiv")
    }

    @Test func oneWaitingEntryMakesItOrangeAndIsNamed() {
        let status = MenuBarStatus.make(entries: [entry("a", .running), entry("b", .running), entry("c", .waiting)], tiles: tiles())
        #expect(status.mark == .attention)
        #expect(status.count == 3)
        #expect(status.label == "DevBar, 3 aktiv, eine wartet")
    }

    @Test func severalWaitingUsePlural() {
        let status = MenuBarStatus.make(entries: [entry("a", .waiting), entry("b", .waiting), entry("c", .running)], tiles: tiles())
        #expect(status.label == "DevBar, 3 aktiv, 2 warten")
    }

    @Test func aProblemEntryIsOrangeAndNamed() {
        let one = MenuBarStatus.make(entries: [entry("a", .problem)], tiles: tiles())
        #expect(one.mark == .attention)
        #expect(one.label == "DevBar, 1 aktiv, ein Problem")
        let two = MenuBarStatus.make(entries: [entry("a", .problem), entry("b", .problem)], tiles: tiles())
        #expect(two.label == "DevBar, 2 aktiv, 2 Probleme")
    }

    @Test func staleAreaIsOrangeEvenWhenNothingIsListed() {
        let status = MenuBarStatus.make(entries: [], tiles: tiles([.ci: .stale]))
        #expect(status.mark == .attention)
        #expect(status.count == nil)
        // Nothing is known to run, but "ruhig" would be a promise the data cannot keep.
        #expect(status.label == "DevBar, Daten teilweise veraltet")
    }

    @Test func staleBeatsRunningForTheColorAndIsNamed() {
        let status = MenuBarStatus.make(entries: [entry("a", .running)], tiles: tiles([.simulators: .stale]))
        #expect(status.mark == .attention)
        #expect(status.count == 1)
        #expect(status.label == "DevBar, 1 aktiv, Daten teilweise veraltet")
    }

    @Test func staleWithWaitingNamesBoth() {
        let status = MenuBarStatus.make(entries: [entry("a", .waiting)], tiles: tiles([.ci: .stale]))
        #expect(status.label == "DevBar, 1 aktiv, eine wartet, Daten teilweise veraltet")
    }

    @Test func loadingBeforeTheFirstReadShowsNoMark() {
        let status = MenuBarStatus.make(entries: [], tiles: tiles([.simulators: .loading, .ci: .loading]))
        #expect(status.mark == nil)
        #expect(status.count == nil)
        #expect(status.label == "DevBar, lädt")
    }

    @Test func staleBeatsLoading() {
        let status = MenuBarStatus.make(entries: [], tiles: tiles([.simulators: .loading, .ci: .stale]))
        #expect(status.mark == .attention)
        #expect(status.label == "DevBar, Daten teilweise veraltet")
    }

    @Test func entriesAlreadyKnownWhileOtherAreasLoadStillShowTheirMark() {
        let status = MenuBarStatus.make(entries: [entry("a", .running)], tiles: tiles([.ci: .loading]))
        #expect(status.mark == .running)
        #expect(status.label == "DevBar, 1 aktiv")
    }
}
