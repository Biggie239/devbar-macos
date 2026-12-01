import DevBarCore
import SwiftUI

// Rows of every area: they turn the store's data into the one-line grid row plus its detail. The
// overview list and the area pages build their rows here, so both show the same row (grid, expand,
// actions, confirmation). Only the rows read the store; the data parsing lives in DevBarCore.

private extension DashboardStore {
    /// The inline question for `action`, only while it is the open confirmation.
    func prompt(for action: PendingAction, question: String, title: String, label: String) -> ConfirmationPrompt? {
        guard confirmation.isPending(action) else { return nil }
        return ConfirmationPrompt(
            question: question,
            actionTitle: title,
            actionLabel: label,
            confirm: { self.confirm() },
            cancel: { self.cancelConfirmation() }
        )
    }
}

@MainActor
struct RowFactory {
    let store: DashboardStore

    // MARK: Simulators

    func simulatorRow(_ simulator: Simulator, origin: Bool = false) -> some View {
        let action = PendingAction.shutdownSimulator(simulator)
        let inUse = PanelOverview.isInUse(simulator)
        let verb = simulator.isPool ? String(localized: "Simulator freigeben") : String(localized: "Simulator beenden")
        let question: String
        if simulator.isPool {
            question = String(localized: "Simulator freigeben? Apps und Schlüsselbund werden gelöscht.")
        } else if inUse {
            question = String(localized: "Simulator beenden? Er wird gerade genutzt.")
        } else {
            question = String(localized: "Simulator beenden?")
        }
        return DashboardRow(
            id: action.rowID,
            area: .simulators,
            showsOrigin: origin,
            status: inUse ? .running : .idle,
            name: simulator.name,
            state: state(for: simulator),
            details: details(for: simulator),
            first: RowAction(symbol: "macwindow", label: String(localized: "Simulator-App zeigen")) { store.showSimulatorApp() },
            second: SimulatorProvider.canOfferShutdown(simulator)
                ? RowAction(
                    symbol: "power",
                    label: "\(simulator.isPool ? String(localized: "Simulator freigeben (löscht Apps)") : verb): \(simulator.name)",
                    role: .destructive,
                    busy: store.isBusy(action.rowID)
                ) { store.ask(action) }
                : nil,
            confirmation: store.prompt(for: action, question: question, title: verb, label: "\(verb): \(simulator.name)")
        )
    }

    private func state(for simulator: Simulator) -> String {
        if let usedBy = simulator.usedBy { return usedBy }
        if simulator.claim != nil { return String(localized: "reserviert") }
        return simulator.runtime
    }

    private func details(for simulator: Simulator) -> [DetailItem] {
        var items = [DetailItem(String(localized: "System"), simulator.runtime)]
        if simulator.isPool { items.append(DetailItem(String(localized: "Pool"), String(localized: "ja"))) }
        if let usedBy = simulator.usedBy { items.append(DetailItem(String(localized: "Genutzt von"), usedBy)) }
        if let claim = simulator.claim {
            let note = claim.note.isEmpty ? String(localized: "Agent") : claim.note
            items.append(DetailItem(String(localized: "Reserviert"), note))
            items.append(DetailItem(String(localized: "Reserviert seit"), claim.since))
        }
        if simulator.usedBy == nil, simulator.claim == nil {
            items.append(DetailItem(String(localized: "Status"), String(localized: "gebootet, von niemandem benutzt")))
        }
        if simulator.isPool {
            items.append(DetailItem(String(localized: "Hinweis"), String(localized: "Freigeben löscht Apps und Schlüsselbund.")))
        }
        items.append(DetailItem(String(localized: "Kennung"), simulator.udid))
        return items
    }

    // MARK: GitHub runs

    func runRow(_ run: WorkflowRun, origin: Bool = false) -> some View {
        let action = PendingAction.cancelRun(run)
        let name = "\(repositoryShortName(run.repository)) · \(run.workflow)"
        let phase = run.phase == .running ? String(localized: "läuft") : String(localized: "wartet")
        return DashboardRow(
            id: action.rowID,
            area: .ci,
            showsOrigin: origin,
            status: run.phase == .running ? .running : .waiting,
            name: name,
            state: [phase, run.startedAt.map { elapsedText(since: $0) }].compactMap { $0 }.joined(separator: " · "),
            details: details(for: run),
            first: RowAction(
                symbol: "stop.circle",
                label: "\(String(localized: "Lauf abbrechen")): \(name)",
                role: .destructive,
                busy: store.isBusy(action.rowID)
            ) { store.ask(action) },
            second: run.url.map { url in
                RowAction(symbol: "arrow.up.right.square", label: "\(String(localized: "Auf GitHub öffnen")): \(name)") { store.open(url) }
            },
            confirmation: store.prompt(
                for: action,
                question: String(localized: "Lauf abbrechen?"),
                title: String(localized: "Lauf abbrechen"),
                label: "\(String(localized: "Lauf abbrechen")): \(name)"
            )
        )
    }

    private func details(for run: WorkflowRun) -> [DetailItem] {
        var items = [
            DetailItem(String(localized: "Repository"), run.repository),
            DetailItem(String(localized: "Workflow"), run.workflow)
        ]
        if !run.title.isEmpty { items.append(DetailItem(String(localized: "Titel"), run.title)) }
        if !run.branch.isEmpty { items.append(DetailItem(String(localized: "Branch"), run.branch)) }
        items.append(DetailItem(String(localized: "Status"), run.phase == .running ? String(localized: "läuft") : String(localized: "wartet auf einen Runner")))
        if !run.activeJobs.isEmpty {
            items.append(DetailItem(String(localized: "Aktive Jobs"), run.activeJobs.map(\.name).joined(separator: ", ")))
        }
        if let started = run.startedAt { items.append(DetailItem(String(localized: "Seit"), sinceText(started))) }
        return items
    }

    // MARK: Runners

    func runnerRow(_ runner: LocalRunner, origin: Bool = false) -> some View {
        let job = GitHubProvider.job(for: runner, assignments: store.jobAssignments, localCurrent: !store.runners.isStale)
        let repository = runner.repositoryURL.flatMap(GitHubProvider.repositoryName(from:))
        var items: [DetailItem] = []
        if let repository { items.append(DetailItem(String(localized: "Repository"), repository)) }
        let state: String
        switch runner.state {
        case .idle:
            state = String(localized: "bereit")
            items.append(DetailItem(String(localized: "Status"), String(localized: "wartet auf Jobs")))
        case .offline:
            state = String(localized: "offline")
            items.append(DetailItem(String(localized: "Status"), String(localized: "nicht gestartet")))
        case .busy:
            switch job {
            case .assigned(let assignment)?:
                state = [assignment.job, assignment.startedAt.map { elapsedText(since: $0) }].compactMap { $0 }.joined(separator: " · ")
                items.append(DetailItem(String(localized: "Job"), assignment.job))
                items.append(DetailItem(String(localized: "Workflow"), assignment.workflow))
                if let started = assignment.startedAt { items.append(DetailItem(String(localized: "Seit"), sinceText(started))) }
            case .unknown?, nil:
                state = String(localized: "arbeitet · Job unbekannt")
                items.append(DetailItem(String(localized: "Job"), String(localized: "unbekannt")))
            }
        }
        items.append(DetailItem(String(localized: "Ordner"), DevServerProvider.abbreviateHome(runner.directory)))
        return DashboardRow(
            id: "runner-\(runner.id)",
            area: .ci,
            showsOrigin: origin,
            status: runner.state == .busy ? .running : (runner.state == .idle ? .ready : .idle),
            name: runner.name,
            state: state,
            details: items,
            second: runner.repositoryURL.map { url in
                RowAction(symbol: "arrow.up.right.square", label: "\(String(localized: "Actions auf GitHub öffnen")): \(runner.name)") {
                    store.open(url.appending(path: "actions"))
                }
            }
        )
    }

    // MARK: Build queue

    func buildRow(_ ticket: BuildTicket, origin: Bool = false) -> some View {
        let building: Bool
        let phase: String
        switch ticket.phase {
        case .building:
            building = true
            phase = String(localized: "baut")
        case .waiting(let position):
            building = false
            phase = String(localized: "wartet · Platz \(position)")
        }
        var items = [DetailItem(String(localized: "Prozess"), ticket.summary), DetailItem(String(localized: "Status"), phase)]
        if let started = ticket.startedAt { items.append(DetailItem(String(localized: "Seit"), sinceText(started))) }
        items.append(DetailItem(String(localized: "Prozess-ID"), String(ticket.pid)))
        return DashboardRow(
            id: "build-\(ticket.id)",
            area: .builds,
            showsOrigin: origin,
            status: building ? .running : .waiting,
            name: ticket.summary,
            state: [phase, ticket.startedAt.map { elapsedText(since: $0) }].compactMap { $0 }.joined(separator: " · "),
            details: items
        )
    }

    private func repositoryShortName(_ repository: String) -> String {
        repository.split(separator: "/").last.map(String.init) ?? repository
    }

    // MARK: Dev servers

    func serverRow(_ server: DevServer, origin: Bool = false) -> some View {
        let action = PendingAction.stopServer(server)
        let name = server.project ?? server.processName
        let ports = server.ports.map { ":\($0)" }.joined(separator: " ")
        var items = [DetailItem(String(localized: "Programm"), server.processName)]
        if let project = server.project { items.append(DetailItem(String(localized: "Projekt"), project)) }
        if !server.ports.isEmpty {
            items.append(DetailItem(String(localized: "Port"), server.ports.map { "localhost:\($0)" }.joined(separator: ", ")))
        }
        if !server.commandLine.isEmpty { items.append(DetailItem(String(localized: "Befehl"), server.commandLine)) }
        if !server.startedRaw.isEmpty { items.append(DetailItem(String(localized: "Gestartet"), server.startedRaw)) }
        items.append(DetailItem(String(localized: "Prozess-ID"), String(server.pid)))
        return DashboardRow(
            id: action.rowID,
            area: .servers,
            showsOrigin: origin,
            status: .running,
            name: name,
            state: [ports, server.project == nil ? nil : server.processName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            details: items,
            first: RowAction(
                symbol: "stop.circle",
                label: "\(String(localized: "Server stoppen")): \(name)",
                role: .destructive,
                busy: store.isBusy(action.rowID)
            ) { store.ask(action) },
            second: server.primaryPort.map { port in
                RowAction(symbol: "arrow.up.right.square", label: "\(String(localized: "Im Browser öffnen")): \(name)") {
                    store.open(URL(string: "http://localhost:\(port)"))
                }
            },
            confirmation: store.prompt(
                for: action,
                question: String(localized: "Server stoppen?"),
                title: String(localized: "Server stoppen"),
                label: "\(String(localized: "Server stoppen")): \(name)"
            )
        )
    }
}

// MARK: - Formatting

func elapsedText(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute] : [.second])
    formatter.maximumUnitCount = 2
    let value = formatter.string(from: TimeInterval(seconds)) ?? ""
    return String(localized: "seit \(value)")
}

/// Clock time plus how long ago, for the detail: "10:38 (seit 4 min)".
func sinceText(_ date: Date, now: Date = Date()) -> String {
    "\(date.formatted(date: .omitted, time: .shortened)) (\(elapsedText(since: date, now: now)))"
}
