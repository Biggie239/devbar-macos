import DevBarCore
import SwiftUI

// The panel's pages (Design.md, "Panel structure"): the overview with its four tiles and the list
// "Läuft gerade", and one page per area. The order and selection logic lives in
// `DevBarCore.PanelOverview` (tested); the views here only render it.

enum PanelPage: Hashable {
    case overview
    case area(Area)
}

/// What can hold the keyboard focus after a navigation step.
enum PanelFocus: Hashable {
    case back
    case tile(Area)
}

// MARK: - Readings

extension SectionState {
    func reading(active: Int) -> AreaReading {
        AreaReading(count: items.count, active: active, isLoaded: updatedAt != nil || error != nil, isStale: isStale, lastSuccessAt: lastSuccessAt)
    }
}

extension DashboardStore {
    func reading(of area: Area) -> AreaReading {
        switch area {
        case .simulators: simulators.reading(active: PanelOverview.simulatorsActive(simulators.items))
        case .ci: runs.reading(active: runs.items.count).combined(with: runners.reading(active: PanelOverview.runnersActive(runners.items)))
        case .builds: buildQueue.reading(active: buildQueue.items.count)
        case .servers: devServers.reading(active: devServers.items.count)
        }
    }

    /// Start of the job of each busy runner, where the evidence rules of `GitHubProvider.job` allow it.
    var runnerStarts: [String: Date] {
        var result: [String: Date] = [:]
        for runner in runners.items {
            if case .assigned(let assignment)? = GitHubProvider.job(for: runner, assignments: jobAssignments, localCurrent: !runners.isStale),
               let started = assignment.startedAt {
                result[runner.id] = started
            }
        }
        return result
    }

    var runningNow: [PanelOverview.Entry] {
        PanelOverview.runningNow(
            simulators: simulators.items,
            runners: runners.items,
            runs: runs.items,
            builds: buildQueue.items,
            servers: devServers.items,
            runnerSince: runnerStarts
        )
    }
}

extension DashboardStore {
    /// The menu bar item: built from the very list and tiles the overview shows, so the number next
    /// to the icon is always the number of entries under "Läuft gerade".
    var menuBarStatus: MenuBarStatus {
        MenuBarStatus.make(
            entries: runningNow,
            tiles: Area.allCases.map { PanelOverview.tile(for: $0, reading: reading(of: $0)) }
        )
    }
}

// MARK: - Overview

struct OverviewPage: View {
    let store: DashboardStore
    var focus: FocusState<PanelFocus?>.Binding
    let open: (Area) -> Void

    var body: some View {
        let tiles = Area.allCases.map { PanelOverview.tile(for: $0, reading: store.reading(of: $0)) }
        let entries = store.runningNow
        let factory = RowFactory(store: store)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ForEach(tiles, id: \.area) { tile in
                    TileButton(tile: tile) { open(tile.area) }
                        .focused(focus, equals: .tile(tile.area))
                }
            }

            HStack {
                Text("Läuft gerade")
                Spacer()
                Text(entries.count, format: .number).monospacedDigit()
                    .accessibilityLabel(Text(entryCount(entries.count)))
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if entries.isEmpty {
                switch PanelOverview.emptyState(tiles: tiles) {
                case .loading: EmptyLine(text: "Wird geladen …")
                case .stale: EmptyLine(text: "Gerade läuft nichts Bekanntes – einige Daten sind veraltet.")
                case .quiet: EmptyLine(text: "Gerade läuft nichts.")
                }
            } else {
                VStack(spacing: 1) {
                    ForEach(entries) { entry in
                        row(for: entry, factory: factory)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(for entry: PanelOverview.Entry, factory: RowFactory) -> some View {
        switch entry.subject {
        case .simulator(let simulator): factory.simulatorRow(simulator, origin: true)
        case .runner(let runner): factory.runnerRow(runner, origin: true)
        case .run(let run): factory.runRow(run, origin: true)
        case .build(let ticket): factory.buildRow(ticket, origin: true)
        case .server(let server): factory.serverRow(server, origin: true)
        }
    }
}

private struct TileButton: View {
    let tile: AreaTile
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                AreaIcon(area: tile.area, size: 28)
                Text(tile.count, format: .number)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Text(tile.area.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(subline)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 9)
            .padding(.bottom, 8)
            .padding(.horizontal, 2)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(hovering ? AnyShapeStyle(Color.primary.opacity(0.06)) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)))
            )
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
            .overlay(alignment: .topTrailing) {
                if isStale {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(verbatim: spokenLabel))
        .accessibilityLabel(Text(verbatim: spokenLabel))
        .accessibilityHint(Text("Öffnet den Bereich"))
    }

    private var isStale: Bool {
        if case .stale = tile.subline { true } else { false }
    }

    private var subline: String {
        switch tile.subline {
        case .active(let count): String(localized: "\(count) aktiv")
        case .quiet: String(localized: "ruhig")
        case .loading: String(localized: "lädt …")
        case .stale(let since):
            since.map { String(localized: "Stand \($0.formatted(date: .omitted, time: .shortened))") } ?? String(localized: "nicht lesbar")
        }
    }

    private var spokenLabel: String {
        let base = "\(String(localized: tile.area.name)): \(tile.count), \(subline)"
        return isStale ? "\(base), \(String(localized: "Daten veraltet"))" : base
    }
}

// MARK: - Area pages

struct AreaPage: View {
    let store: DashboardStore
    let area: Area
    var focus: FocusState<PanelFocus?>.Binding
    let back: () -> Void

    var body: some View {
        let factory = RowFactory(store: store)
        VStack(alignment: .leading, spacing: 6) {
            head
            switch area {
            case .simulators:
                AreaList(state: store.simulators, empty: "Kein Simulator gebootet.") { simulator in
                    factory.simulatorRow(simulator)
                }
            case .ci:
                // The runners of this Mac first (a busy one names its job), then the other runs.
                AreaList(title: "Runner auf diesem Mac", state: store.runners, empty: "Keine selbst gehosteten Runner gefunden.") { runner in
                    factory.runnerRow(runner)
                }
                AreaList(title: "Weitere Runs auf GitHub", state: store.runs, empty: "Keine laufenden oder wartenden Läufe.") { run in
                    factory.runRow(run)
                }
            case .builds:
                AreaList(state: store.buildQueue, empty: "Keine lokalen Builds.") { ticket in
                    factory.buildRow(ticket)
                }
            case .servers:
                AreaList(state: store.devServers, empty: "Kein Dev-Server aktiv.") { server in
                    factory.serverRow(server)
                }
            }
        }
    }

    private var head: some View {
        ZStack {
            HStack(spacing: 7) {
                AreaIcon(area: area, size: 20)
                Text(area.name)
                    .font(.headline)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            HStack {
                Button(action: back) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Übersicht")
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused(focus, equals: .back)
                .accessibilityLabel(Text("Zurück zur Übersicht"))
                Spacer()
            }
        }
        .padding(.bottom, 2)
    }
}

/// One list of an area page: optional heading with count, the notice of its data, then the rows or
/// the one-line empty text.
private struct AreaList<Item: Sendable & Identifiable, Row: View>: View {
    var title: LocalizedStringKey?
    let state: SectionState<Item>
    let empty: LocalizedStringKey
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                HStack {
                    Text(title)
                    Spacer()
                    if state.updatedAt != nil {
                        Text(state.items.count, format: .number).monospacedDigit()
                            .accessibilityLabel(Text(entryCount(state.items.count)))
                    }
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.top, 8)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            if let error = state.error {
                Notice(
                    text: state.isStale ? ErrorClassifier.notice(error, since: state.lastSuccessAt) : error,
                    detail: state.errorDetail,
                    symbol: "exclamationmark.triangle"
                )
            }
            if state.updatedAt == nil, state.error == nil {
                EmptyLine(text: "Wird geladen …")
            } else if state.items.isEmpty, state.error == nil {
                EmptyLine(text: empty)
            } else {
                VStack(spacing: 1) {
                    ForEach(state.items) { item in row(item) }
                }
            }
        }
    }
}

/// "1 Eintrag" / "3 Einträge" for VoiceOver.
func entryCount(_ count: Int) -> String {
    count == 1 ? String(localized: "1 Eintrag") : String(localized: "\(count) Einträge")
}

struct EmptyLine: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.leading, 36)
            .padding(.vertical, 4)
    }
}
