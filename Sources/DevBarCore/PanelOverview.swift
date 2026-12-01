import Foundation

/// The four areas of the panel, in tile order. Colors and symbols belong to the app target.
public enum Area: CaseIterable, Sendable, Hashable {
    case simulators, ci, builds, servers
}

/// What one area's data says about itself, reduced to what a tile needs.
public struct AreaReading: Sendable, Equatable {
    /// Entries of the area (booted simulators, runs plus runners, tickets, servers).
    public var count: Int
    /// Entries that are doing something right now.
    public var active: Int
    /// True once the area has data or an error; false while the first read is still running.
    public var isLoaded: Bool
    /// The last read failed (wholly or partly), so the data shown may be older.
    public var isStale: Bool
    /// When the area was last read completely; nil if never.
    public var lastSuccessAt: Date?

    public init(count: Int, active: Int, isLoaded: Bool, isStale: Bool, lastSuccessAt: Date?) {
        self.count = count
        self.active = active
        self.isLoaded = isLoaded
        self.isStale = isStale
        self.lastSuccessAt = lastSuccessAt
    }

    /// Two sources of one tile (CI: GitHub runs plus the runners of this Mac). The tile is stale
    /// if either part is; its time is the oldest known last complete read of the stale parts, and
    /// unknown if one stale part never had one (it is never newer than any part shown).
    public func combined(with other: AreaReading) -> AreaReading {
        let stale = [self, other].filter(\.isStale)
        // Stale parts decide the time; with none, the oldest complete read of both parts.
        let basis = stale.isEmpty ? [self, other] : stale
        let times = basis.compactMap(\.lastSuccessAt)
        return AreaReading(
            count: count + other.count,
            active: active + other.active,
            isLoaded: isLoaded && other.isLoaded,
            isStale: !stale.isEmpty,
            lastSuccessAt: times.count == basis.count ? times.min() : nil
        )
    }
}

/// The one sub line of a tile.
public enum TileSubline: Sendable, Equatable {
    /// "N aktiv"
    case active(Int)
    /// "ruhig"
    case quiet
    /// "Stand HH:MM" with a warning symbol; nil when no complete read is known.
    case stale(since: Date?)
    /// The first read is still running.
    case loading
}

public struct AreaTile: Sendable, Equatable {
    public let area: Area
    public let count: Int
    public let subline: TileSubline
}

public enum PanelOverview {
    /// Stale data wins over everything: a calm count would be a false promise then.
    public static func tile(for area: Area, reading: AreaReading) -> AreaTile {
        let subline: TileSubline
        if reading.isStale {
            subline = .stale(since: reading.lastSuccessAt)
        } else if !reading.isLoaded {
            subline = .loading
        } else if reading.active > 0 {
            subline = .active(reading.active)
        } else {
            subline = .quiet
        }
        return AreaTile(area: area, count: reading.count, subline: subline)
    }

    /// What the list says when it has no entries. Stale beats loading beats quiet: "nothing runs"
    /// is only honest if every area was read completely.
    public enum EmptyState: Sendable, Equatable {
        case loading, stale, quiet
    }

    public static func emptyState(tiles: [AreaTile]) -> EmptyState {
        if tiles.contains(where: { if case .stale = $0.subline { true } else { false } }) { return .stale }
        if tiles.contains(where: { $0.subline == .loading }) { return .loading }
        return .quiet
    }

    // MARK: - Reading per area

    /// A used or reserved simulator counts as active (the same rule as its row's status).
    public static func isInUse(_ simulator: Simulator) -> Bool {
        simulator.usedBy != nil || simulator.claim != nil
    }

    public static func simulatorsActive(_ simulators: [Simulator]) -> Int {
        simulators.filter(isInUse).count
    }

    public static func runnersActive(_ runners: [LocalRunner]) -> Int {
        runners.filter { $0.state == .busy }.count
    }

    // MARK: - "Läuft gerade"

    /// Where an entry sits in the list; lower comes first.
    public enum Level: Int, Sendable, Comparable {
        case problem = 0, waiting, running

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Subject: Sendable, Equatable {
        case simulator(Simulator)
        case runner(LocalRunner)
        case run(WorkflowRun)
        case build(BuildTicket)
        case server(DevServer)
    }

    public struct Entry: Identifiable, Sendable, Equatable {
        /// Stable across refreshes (the same key the row uses).
        public let id: String
        public let area: Area
        public let level: Level
        /// When it started; nil if unknown (sorted behind the known ones of its level).
        public let since: Date?
        public let subject: Subject
    }

    /// Everything that is doing something, across all areas: used simulators, busy runners,
    /// running or waiting runs and builds, dev servers. Order: problem, waiting, running; dev
    /// servers last; within a level the newest first, unknown start times last, then by id so the
    /// order never flickers.
    ///
    /// `runnerSince` gives the start of a busy runner's job (by `LocalRunner.id`), where known.
    public static func runningNow(
        simulators: [Simulator],
        runners: [LocalRunner],
        runs: [WorkflowRun],
        builds: [BuildTicket],
        servers: [DevServer],
        runnerSince: [String: Date] = [:]
    ) -> [Entry] {
        var entries: [Entry] = []
        for simulator in simulators where isInUse(simulator) {
            entries.append(Entry(id: PendingAction.shutdownSimulator(simulator).rowID, area: .simulators, level: .running, since: nil, subject: .simulator(simulator)))
        }
        for runner in runners where runner.state == .busy {
            entries.append(Entry(id: "runner-\(runner.id)", area: .ci, level: .running, since: runnerSince[runner.id], subject: .runner(runner)))
        }
        for run in runs {
            entries.append(Entry(id: PendingAction.cancelRun(run).rowID, area: .ci, level: run.phase == .running ? .running : .waiting, since: run.startedAt, subject: .run(run)))
        }
        for ticket in builds {
            let level: Level = if case .waiting = ticket.phase { .waiting } else { .running }
            entries.append(Entry(id: "build-\(ticket.id)", area: .builds, level: level, since: ticket.startedAt, subject: .build(ticket)))
        }
        for server in servers {
            entries.append(Entry(id: PendingAction.stopServer(server).rowID, area: .servers, level: .running, since: ProcessSnapshot.parseStart(server.startedRaw), subject: .server(server)))
        }
        return entries.sorted(by: precedes)
    }

    private static func precedes(_ a: Entry, _ b: Entry) -> Bool {
        let aServer = a.area == .servers, bServer = b.area == .servers
        if aServer != bServer { return bServer }
        if a.level != b.level { return a.level < b.level }
        switch (a.since, b.since) {
        case let (x?, y?) where x != y: return x > y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.id < b.id
        }
    }
}
