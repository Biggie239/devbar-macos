import Foundation

/// Booted simulators from `simctl`, enriched with sim-pool reservations.
public enum SimulatorProvider {
    public static let poolPrefix = "Pool "
    public static let simPoolTool = NSHomeDirectory() + "/.agents/bin/sim-pool"
    public static let claimsDirectory = NSHomeDirectory() + "/Library/Caches/agents-sim-pool/claims"

    public static func fetch(processes: ProcessSnapshot, now: Date = Date()) async throws -> [Simulator] {
        let result = try await CommandRunner.runChecked("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"])
        var simulators = try parseBooted(result.stdout)
        for index in simulators.indices {
            let path = "\(claimsDirectory)/\(simulators[index].udid.uppercased()).json"
            if let data = FileManager.default.contents(atPath: path) {
                simulators[index].claim = parseClaim(data, now: now, processes: processes)
            }
            applyUsage(to: &simulators[index], processes: processes)
        }
        return simulators
    }

    /// A process outside the simulator itself whose command line names the device,
    /// such as `xcodebuild … -destination id=<UDID>` from a CI job. Returns a short label of the
    /// program really running: a shell or launcher that only carries the command line is resolved
    /// to the program behind it (see `ProgramLabel`); the shell's own name appears only when
    /// nothing better is found.
    public static func user(of udid: String, processes: ProcessSnapshot) -> String? {
        guard let match = ProgramLabel.preferred(users(of: udid, processes: processes)) else { return nil }
        let label = ProgramLabel.summary(of: match, in: processes)
        return label.isEmpty ? nil : label
    }

    /// Every process outside the simulator whose command line names the device.
    static func users(of udid: String, processes: ProcessSnapshot) -> [ProcessInfoLine] {
        processes.processes.values
            .filter { $0.command.localizedCaseInsensitiveContains(udid) && !$0.command.contains("/CoreSimulator/") }
            .sorted { $0.pid < $1.pid }
    }

    /// Identity of the usage: every process that names the device plus everything running below
    /// them (pid, start time and full command line of each; an `exec` keeps the first two), from one
    /// snapshot. It does not look at labels at all, so any change in the subtree differs.
    public static func usageIdentity(of udid: String, processes: ProcessSnapshot) -> [ProcessIdentity] {
        let subtree = processes.subtree(of: users(of: udid, processes: processes))
        return Set(subtree.map { ProcessIdentity(pid: $0.pid, startedRaw: $0.startedRaw, command: $0.command) }).sorted()
    }

    /// False when any process of the usage subtree has an unreadable start time: pid reuse cannot be
    /// ruled out, so the identity proves nothing.
    public static func usageProvable(of udid: String, processes: ProcessSnapshot) -> Bool {
        processes.subtree(of: users(of: udid, processes: processes)).allSatisfy { $0.startedAt != nil }
    }

    /// Label and identity come from the same process list, so they always describe the same users.
    static func applyUsage(to simulator: inout Simulator, processes: ProcessSnapshot) {
        simulator.usedBy = user(of: simulator.udid, processes: processes)
        simulator.usageIdentity = usageIdentity(of: simulator.udid, processes: processes)
        simulator.usageProvable = usageProvable(of: simulator.udid, processes: processes)
    }

    /// Parses `simctl list devices booted -j`.
    public static func parseBooted(_ data: Data) throws -> [Simulator] {
        struct Listing: Decodable {
            struct Device: Decodable {
                let udid: String
                let name: String
                let state: String
            }
            let devices: [String: [Device]]
        }
        let listing = try JSONDecoder().decode(Listing.self, from: data)
        return listing.devices
            .flatMap { runtime, devices in
                devices
                    .filter { $0.state == "Booted" }
                    .map { Simulator(udid: $0.udid, name: $0.name, runtime: runtimeName(runtime), isPool: $0.name.hasPrefix(poolPrefix)) }
            }
            .sorted { ($0.name, $0.udid) < ($1.name, $1.udid) }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → `iOS 27.0`.
    public static func runtimeName(_ identifier: String) -> String {
        let short = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = short.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return short }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }

    /// Mirrors `claim_valid` in sim-pool: not expired, and the owning process (pid 0 = held by the user)
    /// is still the same process that wrote the claim.
    public static func parseClaim(_ data: Data, now: Date, processes: ProcessSnapshot) -> SimulatorClaim? {
        struct Raw: Decodable {
            let pid: Int32?
            let start: String?
            let expires: Double?
            let since: String?
            let note: String?
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data),
              let expires = raw.expires, expires >= now.timeIntervalSince1970 else { return nil }
        let pid = raw.pid ?? 0
        if pid != 0, !processes.isAlive(pid, startedRaw: raw.start ?? "") {
            return nil
        }
        return SimulatorClaim(pid: pid, since: raw.since ?? "", note: raw.note ?? "")
    }

    /// What a confirmed shutdown may do, decided against the device's state right now.
    public enum ShutdownPlan: Sendable, Equatable {
        /// Give a pool device back through `sim-pool release` (wipes apps and keychain).
        case releaseToPool
        /// `simctl shutdown <UDID>` for a device outside the pool.
        case shutdownDevice
        case refuse(String)
    }

    /// Reserved or busy pool devices are never offered: releasing one wipes another session's apps.
    public static func canOfferShutdown(_ simulator: Simulator) -> Bool {
        !simulator.isPool || (simulator.claim == nil && simulator.usedBy == nil)
    }

    /// `selected` is the device as the user confirmed it, `current` the same UDID read again just now.
    /// Any change in between (new reservation, new user, gone) cancels the action.
    public static func plan(selected: Simulator, current: Simulator?, poolToolAvailable: Bool) -> ShutdownPlan {
        guard let current else {
            return .refuse(String(localized: "Der Simulator läuft nicht mehr."))
        }
        guard current.usageProvable else {
            return .refuse(String(localized: "Die Nutzung des Simulators lässt sich nicht sicher zuordnen."))
        }
        guard current == selected else {
            return .refuse(String(localized: "Der Simulator wird inzwischen anders genutzt. Bitte erneut auswählen."))
        }
        guard current.isPool else { return .shutdownDevice }
        guard canOfferShutdown(current) else {
            return .refuse(String(localized: "Das Pool-Gerät ist reserviert oder in Benutzung."))
        }
        guard poolToolAvailable else {
            return .refuse(String(localized: "sim-pool fehlt; Pool-Geräte werden nur darüber freigegeben."))
        }
        return .releaseToPool
    }

    /// Shuts down or releases exactly the confirmed device, after reading its state again.
    /// Never `shutdown all`.
    public static func shutdown(
        _ selected: Simulator,
        current: (@Sendable () async throws -> Simulator?)? = nil,
        poolToolAvailable: Bool = FileManager.default.isExecutableFile(atPath: simPoolTool),
        run: @Sendable (String, [String], TimeInterval) async throws -> Void = { _ = try await CommandRunner.runChecked($0, $1, timeout: $2) }
    ) async throws {
        let now: Simulator?
        if let current { now = try await current() } else { now = try await currentState(of: selected.udid) }
        switch plan(selected: selected, current: now, poolToolAvailable: poolToolAvailable) {
        case .releaseToPool:
            try await run(simPoolTool, ["release", selected.udid], 120)
        case .shutdownDevice:
            try await run("/usr/bin/xcrun", ["simctl", "shutdown", selected.udid], 60)
        case .refuse(let reason):
            throw ActionRefusal(reason)
        }
    }

    /// The device with a fresh claim and usage check, or nil when it is no longer booted.
    ///
    /// The claim file is read before and after the process list. A claim that appears or changes in
    /// between, or a file that exists but cannot be read, refuses the action; otherwise the owner of
    /// the claim is judged against a process list taken after the claim was written.
    public static func currentState(
        of udid: String,
        listBooted: @Sendable () async throws -> [Simulator] = { try parseBooted(try await CommandRunner.runChecked("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"]).stdout) },
        readClaim: @Sendable (String) throws -> Data? = { try readClaimFile(udid: $0) },
        snapshot: @Sendable () async throws -> ProcessSnapshot = { try await ProcessSnapshot.capture() },
        now: Date = Date()
    ) async throws -> Simulator? {
        guard var simulator = try await listBooted().first(where: { $0.udid == udid }) else { return nil }
        let before = try readClaim(udid)
        let processes = try await snapshot()
        let after = try readClaim(udid)
        guard before == after else {
            throw ActionRefusal(String(localized: "Die Reservierung hat sich während der Prüfung geändert. Bitte erneut auswählen."))
        }
        simulator.claim = after.flatMap { parseClaim($0, now: now, processes: processes) }
        applyUsage(to: &simulator, processes: processes)
        return simulator
    }

    /// nil when there is no claim file; an error when it exists but cannot be read.
    public static func readClaimFile(udid: String) throws -> Data? {
        let path = "\(claimsDirectory)/\(udid.uppercased()).json"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ActionRefusal(String(localized: "Die Reservierung ist nicht lesbar."))
        }
        return data
    }
}
