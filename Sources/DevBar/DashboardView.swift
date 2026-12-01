import DevBarCore
import ServiceManagement
import SwiftUI

struct DashboardView: View {
    let store: DashboardStore
    var maxHeight: CGFloat = 560

    @State private var page: PanelPage
    @FocusState private var focus: PanelFocus?
    @State private var focusTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: DashboardStore, maxHeight: CGFloat = 560, page: PanelPage = .overview) {
        self.store = store
        self.maxHeight = maxHeight
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Stays visible on the overview and on every page.
                        if let failure = store.actionError {
                            Notice(text: failure.text, detail: failure.detail, symbol: "exclamationmark.triangle")
                        }
                        // Both pages overlap while one slides in over the other. The clip only
                        // serves that slide; its inner margin keeps focus rings inside it.
                        ZStack(alignment: .top) {
                            switch page {
                            case .overview:
                                OverviewPage(store: store, focus: $focus) { go(to: .area($0), focusing: .back) }
                                    .transition(.opacity)
                            case .area(let area):
                                AreaPage(store: store, area: area, focus: $focus) { go(to: .overview, focusing: .tile(area)) }
                                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding(Self.ringMargin)
                        .clipped()
                        .padding(-Self.ringMargin)
                    }
                    .padding(12)
                    .id(Self.topID)
                }
                .onChange(of: page) { scroll.scrollTo(Self.topID, anchor: .top) }
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            FooterView(store: store)
        }
        .frame(width: 400)
        // Esc is taken only when there is something to close: an open confirmation (its "Zurück"
        // key equivalent normally handles that first) or an area page. On the overview it passes
        // through, so the system can close the popover.
        .onKeyPress(.escape) {
            if store.confirmation.pending != nil {
                store.cancelConfirmation()
                return .handled
            }
            if case .area(let area) = page {
                go(to: .overview, focusing: .tile(area))
                return .handled
            }
            return .ignored
        }
        .onDisappear { focusTask?.cancel() }
    }

    private static let ringMargin: CGFloat = 6
    private static let topID = "top"

    /// Leaving a page drops an open confirmation: it must not wait unseen behind another page. A
    /// focus move still pending from an earlier step is replaced, so only the latest one applies.
    private func go(to target: PanelPage, focusing: PanelFocus) {
        store.cancelConfirmation()
        focusTask?.cancel()
        withAnimation(.easeInOut(duration: reduceMotion ? 0.12 : 0.22)) { page = target }
        focusTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            focus = focusing
        }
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

