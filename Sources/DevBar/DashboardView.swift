import DevBarCore
import ServiceManagement
import SwiftUI

struct DashboardView: View {
    let store: DashboardStore
    var maxHeight: CGFloat = 560

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = store.actionError {
                        Notice(text: error, symbol: "exclamationmark.triangle.fill")
                    }
                    SimulatorSection(store: store)
                    CISection(store: store)
                    DevServerSection(store: store)
                }
                .padding(12)
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            FooterView(store: store)
        }
        .frame(width: 400)
    }
}

// MARK: - Sections

private struct SimulatorSection: View {
    let store: DashboardStore

    var body: some View {
        SectionView(title: "Simulatoren", symbol: "iphone", state: store.simulators, empty: "Kein Simulator gebootet") {
            ForEach(store.simulators.items) { simulator in
                let action = PendingAction.shutdownSimulator(simulator)
                Row(
                    symbol: simulator.usedBy != nil ? "bolt.circle.fill" : (simulator.claim == nil ? "circle.fill" : "lock.fill"),
                    symbolLabel: simulator.usedBy != nil ? "In Benutzung" : (simulator.claim == nil ? "Gebootet" : "Reserviert"),
                    tint: simulator.usedBy != nil ? .blue : .green,
                    title: simulator.name,
                    subtitle: subtitle(for: simulator)
                ) {
                    if store.confirmation.isPending(action) {
                        ConfirmButtons(
                            question: question(for: simulator),
                            action: simulator.isPool ? "Freigeben" : "Herunterfahren",
                            store: store
                        )
                    } else {
                        IconButton(symbol: "macwindow", label: "Simulator-App zeigen") { store.showSimulatorApp() }
                        if SimulatorProvider.canOfferShutdown(simulator) {
                            IconButton(
                                symbol: "power",
                                label: simulator.isPool ? "Freigeben (löscht Apps)" : "Herunterfahren",
                                role: .destructive,
                                busy: store.isBusy(action.rowID)
                            ) { store.ask(action) }
                        }
                    }
                }
            }
        }
    }

    private func question(for simulator: Simulator) -> LocalizedStringKey {
        if simulator.isPool { return "Apps und Schlüsselbund löschen?" }
        return simulator.usedBy != nil || simulator.claim != nil ? "Wird genutzt – trotzdem?" : "Herunterfahren?"
    }

    private func subtitle(for simulator: Simulator) -> String {
        var parts = [simulator.runtime]
        if simulator.isPool { parts.append(String(localized: "Pool")) }
        if let usedBy = simulator.usedBy { parts.append(String(localized: "genutzt von \(usedBy)")) }
        if let claim = simulator.claim {
            let note = claim.note.isEmpty ? String(localized: "Agent") : claim.note
            parts.append(String(localized: "reserviert: \(note)"))
        }
        return parts.joined(separator: " · ")
    }
}

private struct CISection: View {
    let store: DashboardStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionView(title: "GitHub Actions", symbol: "arrow.triangle.2.circlepath", state: store.runs, empty: "Keine laufenden oder wartenden Läufe") {
                ForEach(store.runs.items) { run in
                    let action = PendingAction.cancelRun(run)
                    Row(
                        symbol: run.phase == .running ? "play.circle.fill" : "clock",
                        symbolLabel: run.phase == .running ? "Läuft" : "Wartet",
                        tint: run.phase == .running ? .blue : .orange,
                        title: "\(repositoryShortName(run.repository)) · \(run.workflow)",
                        subtitle: subtitle(for: run)
                    ) {
                        if store.confirmation.isPending(action) {
                            ConfirmButtons(question: "Lauf abbrechen?", action: "Abbrechen", store: store)
                        } else {
                            if run.url != nil {
                                IconButton(symbol: "safari", label: "Auf GitHub öffnen") { store.open(run.url) }
                            }
                            IconButton(symbol: "xmark.circle", label: "Lauf abbrechen", role: .destructive, busy: store.isBusy(action.rowID)) { store.ask(action) }
                        }
                    }
                }
            }

            let assignments = GitHubProvider.assignments(from: store.runs.items)
            SectionView(title: "Runner auf diesem Mac", symbol: "server.rack", state: store.runners, empty: "Keine selbst gehosteten Runner gefunden") {
                ForEach(store.runners.items) { runner in
                    Row(
                        symbol: symbol(for: runner.state),
                        symbolLabel: LocalizedStringKey(label(for: runner.state)),
                        tint: tint(for: runner.state),
                        title: runner.name,
                        subtitle: subtitle(for: runner, assignment: runner.state == .busy ? GitHubProvider.key(for: runner).flatMap { assignments[$0] } : nil)
                    ) {
                        if let url = runner.repositoryURL {
                            IconButton(symbol: "safari", label: "Actions auf GitHub öffnen") {
                                store.open(url.appending(path: "actions"))
                            }
                        }
                    }
                }
            }

            SectionView(title: "Build-Warteschlange", symbol: "list.number", state: store.buildQueue, empty: "Keine lokalen Builds") {
                ForEach(store.buildQueue.items) { ticket in
                    Row(
                        symbol: ticket.phase == .building ? "hammer.fill" : "hourglass",
                        symbolLabel: LocalizedStringKey(phaseLabel(ticket.phase)),
                        tint: ticket.phase == .building ? .blue : .orange,
                        title: ticket.summary,
                        subtitle: [phaseLabel(ticket.phase), ticket.startedAt.map { elapsedText(since: $0) }]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                    ) { EmptyView() }
                }
            }
        }
    }


    /// "Arbeitet · app-builds (package-tests)" when the job is known, otherwise the repository.
    private func subtitle(for runner: LocalRunner, assignment: RunnerAssignment?) -> String {
        if let assignment {
            return [label(for: runner.state), String(localized: "\(assignment.job) (\(assignment.workflow))")].joined(separator: " · ")
        }
        return [label(for: runner.state), runner.repositoryURL.flatMap(GitHubProvider.repositoryName(from:))]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func subtitle(for run: WorkflowRun) -> String {
        let phase = run.phase == .running ? String(localized: "Läuft") : String(localized: "Wartet")
        let jobs = run.activeJobs.count > 1 ? String(localized: "\(run.activeJobs.count) Jobs aktiv") : nil
        return [phase, jobs, run.startedAt.map { elapsedText(since: $0) }, run.branch, run.title]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func repositoryShortName(_ repository: String) -> String {
        repository.split(separator: "/").last.map(String.init) ?? repository
    }

    private func phaseLabel(_ phase: BuildTicket.Phase) -> String {
        switch phase {
        case .building: String(localized: "Baut")
        case .waiting(let position): String(localized: "Wartet · Platz \(position)")
        }
    }

    private func symbol(for state: LocalRunner.State) -> String {
        switch state {
        case .busy: "gearshape.2.fill"
        case .idle: "checkmark.circle"
        case .offline: "minus.circle"
        }
    }

    private func label(for state: LocalRunner.State) -> String {
        switch state {
        case .busy: String(localized: "Arbeitet")
        case .idle: String(localized: "Bereit")
        case .offline: String(localized: "Offline")
        }
    }

    private func tint(for state: LocalRunner.State) -> Color {
        switch state {
        case .busy: .blue
        case .idle: .green
        case .offline: .secondary
        }
    }
}

private struct DevServerSection: View {
    let store: DashboardStore

    var body: some View {
        SectionView(title: "Dev-Server", symbol: "network", state: store.devServers, empty: "Kein Dev-Server aktiv") {
            ForEach(store.devServers.items) { server in
                let action = PendingAction.stopServer(server)
                Row(
                    symbol: "antenna.radiowaves.left.and.right",
                    symbolLabel: "Lauscht",
                    tint: .green,
                    title: title(for: server),
                    subtitle: server.commandLine
                ) {
                    if store.confirmation.isPending(action) {
                        ConfirmButtons(question: "Server stoppen?", action: "Stoppen", store: store)
                    } else {
                        if let port = server.primaryPort {
                            IconButton(symbol: "safari", label: "Im Browser öffnen") {
                                store.open(URL(string: "http://localhost:\(port)"))
                            }
                        }
                        IconButton(symbol: "stop.circle", label: "Server stoppen", role: .destructive, busy: store.isBusy(action.rowID)) { store.ask(action) }
                    }
                }
            }
        }
    }

    private func title(for server: DevServer) -> String {
        let ports = server.ports.map { ":\($0)" }.joined(separator: " ")
        return [server.project ?? server.processName, ports].joined(separator: "  ")
    }
}

// MARK: - Building blocks

private struct SectionView<Item: Sendable, Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let state: SectionState<Item>
    let empty: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                Spacer()
                if state.updatedAt != nil {
                    Text(state.items.count, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .accessibilityLabel(Text("\(state.items.count) Einträge"))
                }
            }
            .accessibilityAddTraits(.isHeader)

            if let error = state.error {
                Notice(text: error, symbol: "exclamationmark.triangle")
            }
            if state.updatedAt == nil, state.error == nil {
                Text("Wird geladen …")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if state.items.isEmpty, state.error == nil {
                Text(empty)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 2) { content }
            }
        }
    }
}

private struct Row<Trailing: View>: View {
    let symbol: String
    let symbolLabel: LocalizedStringKey
    let tint: Color
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: Trailing

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityLabel(Text(symbolLabel))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help(subtitle)
            Spacer(minLength: 4)
            HStack(spacing: 2) { trailing }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct IconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    /// Destructive actions (shut down, cancel, stop) tint red on hover, all others with the accent color.
    var role: ButtonRole?
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol)
            }
        }
        .buttonStyle(HoverIconButtonStyle())
        .disabled(busy)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

/// Shows that a symbol is clickable: on hover a rounded fill appears and the symbol takes on the
/// accent color (red for destructive actions); while pressed the fill gets stronger. The change is
/// a fill plus a color, not color alone.
private struct HoverIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverIconLabel(configuration: configuration)
    }
}

private struct HoverIconLabel: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    @Environment(\.forceIconHover) private var forceHover
    #else
    private let forceHover = false
    #endif
    @State private var hovering = false

    private var isDestructive: Bool { configuration.role == .destructive }
    private var highlighted: Bool { isEnabled && (hovering || forceHover) }

    var body: some View {
        configuration.label
            .foregroundStyle(highlighted ? (isDestructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color.accentColor)) : AnyShapeStyle(.secondary))
            .frame(width: 24, height: 24)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(configuration.isPressed && isEnabled ? 0.2 : (highlighted ? 0.1 : 0)))
            }
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

#if DEBUG
extension EnvironmentValues {
    /// Debug preview only: draws every symbol button in its hover state.
    @Entry var forceIconHover = false
}
#endif

private struct ConfirmButtons: View {
    let question: LocalizedStringKey
    let action: LocalizedStringKey
    let store: DashboardStore

    var body: some View {
        HStack(spacing: 6) {
            Text(question)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Button("Nein") { store.cancelConfirmation() }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            Button(action, role: .destructive) { store.confirm() }
            .controlSize(.small)
            .tint(.red)
        }
    }
}

private struct Notice: View {
    let text: String
    let symbol: String

    var body: some View {
        Label {
            Text(text).font(.caption)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.orange)
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct FooterView: View {
    let store: DashboardStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // The system call is bound to the click itself; showing the result never calls again.
                Toggle("Beim Login starten", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("DevBar beenden") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            if let loginError {
                Text(loginError).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let result = LaunchAtLogin.set(
            enabled,
            register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() },
            isEnabled: { SMAppService.mainApp.status == .enabled }
        )
        launchAtLogin = result.enabled
        loginError = result.error
    }
}

// MARK: - Formatting

private func elapsedText(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(date)))
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute] : [.second])
    formatter.maximumUnitCount = 2
    let value = formatter.string(from: TimeInterval(seconds)) ?? ""
    return String(localized: "seit \(value)")
}
