#if DEBUG
import AppKit
import DevBarCore
import SwiftUI

/// Debug-only: `DevBar --render-preview <folder>` refreshes once with live data, writes the overview
/// and every area page as `live-<page>-<light|dark>.png`, and quits. Also writes
/// `sample-<page>-<light|dark>.png`: neutral example data with expanded rows, one open
/// confirmation and one action error (the live data may show none of these), `sample-limit-…` with
/// stale CI data (quota used up), `sample-idle-overview-…` with nothing running, and
/// `hover-overview-…` with every symbol button in its hover state. The menu bar item in its states
/// (idle, running, waiting, stale) comes as `menubar-<state>-<light|dark>.png` on a strip that
/// imitates the menu bar, four times enlarged.
/// Used for visual checks without opening the menu bar by hand.
@MainActor
enum PreviewRenderer {
    static var outputFolder: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-preview"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static let pages: [(name: String, page: PanelPage)] = [
        ("overview", .overview),
        ("simulators", .area(.simulators)),
        ("ci", .area(.ci)),
        ("builds", .area(.builds)),
        ("servers", .area(.servers))
    ]
    private static let appearances: [(name: String, appearance: NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    static func run(store: DashboardStore, into folder: String) {
        Task { @MainActor in
            await store.refreshLocal()
            await store.refreshGitHub()
            let sample = sampleStore()
            let limit = sampleStore(limit: true)
            let idle = sampleStore(idle: true)
            let idleLimit = sampleStore(limit: true, idle: true)
            let menuBarStates: [(name: String, store: DashboardStore)] = [
                ("idle", idle), ("running", sampleStore(running: true)), ("waiting", sample), ("stale", idleLimit)
            ]
            for (appearanceName, appearance) in appearances {
                for (stateName, stateStore) in menuBarStates {
                    renderMenuBar(status: stateStore.menuBarStatus, appearance: appearance, scale: 4, to: "\(folder)/menubar-\(stateName)-\(appearanceName).png")
                    renderMenuBar(status: stateStore.menuBarStatus, appearance: appearance, scale: 2, to: "\(folder)/menubar-\(stateName)-\(appearanceName)-2x.png")
                }
                for (pageName, page) in pages {
                    render(store: store, page: page, appearance: appearance, to: "\(folder)/live-\(pageName)-\(appearanceName).png")
                    render(store: sample, page: page, appearance: appearance, expanded: sampleExpanded, to: "\(folder)/sample-\(pageName)-\(appearanceName).png")
                }
                render(store: sample, page: .overview, appearance: appearance, hover: true, to: "\(folder)/hover-overview-\(appearanceName).png")
                render(store: limit, page: .overview, appearance: appearance, to: "\(folder)/sample-limit-overview-\(appearanceName).png")
                render(store: limit, page: .area(.ci), appearance: appearance, to: "\(folder)/sample-limit-ci-\(appearanceName).png")
                render(store: idle, page: .overview, appearance: appearance, to: "\(folder)/sample-idle-overview-\(appearanceName).png")
                render(store: idleLimit, page: .overview, appearance: appearance, to: "\(folder)/sample-idle-limit-overview-\(appearanceName).png")
                render(store: idle, page: .area(.ci), appearance: appearance, to: "\(folder)/sample-idle-ci-\(appearanceName).png")
            }
            NSApplication.shared.terminate(nil)
        }
    }

    /// Rows drawn expanded in the sample render.
    private static let sampleExpanded: Set<String> = ["server-701", "run-482", "sim-POOL-A"]

    /// Neutral example data. Nothing here is read from the machine and nothing can act on it.
    /// `limit`: the GitHub quota is used up, so the CI data is stale. `idle`: nothing runs.
    /// `running`: things run, nothing waits and nothing is stale (the blue menu bar dot).
    private static func sampleStore(limit: Bool = false, idle: Bool = false, running: Bool = false) -> DashboardStore {
        let store = DashboardStore()
        let now = Date()
        let busyRunner = LocalRunner(directory: "/tmp/actions-runner-1", name: "build-mac-1", repositoryURL: URL(string: "https://github.com/example/app"), state: .busy)
        let idleRunner = LocalRunner(directory: "/tmp/actions-runner-2", name: "build-mac-2", repositoryURL: URL(string: "https://github.com/example/web-app"), state: .idle)
        let simulators = [
            Simulator(udid: "SIM-1", name: "CI Sim 1", runtime: "iOS 27.0", isPool: false, usedBy: "xcodebuild"),
            Simulator(udid: "POOL-A", name: "Pool iPhone A", runtime: "iOS 27.2", isPool: true, claim: SimulatorClaim(pid: 42, since: "2026-11-30T10:30:00", note: "acquire iphone")),
            Simulator(udid: "SIM-3", name: "iPhone 17 Pro", runtime: "iOS 27.0", isPool: false),
            // Long state next to a short name: the name must stay whole, the state gives way.
            Simulator(udid: "SIM-4", name: "Pool iPhone B", runtime: "iOS 27.2", isPool: true, usedBy: "xcodebuild · AppCore-Hosted · test-without-building")
        ]
        let runs = [
            WorkflowRun(id: 482, repository: "example/app", workflow: "CI", title: "Add AppCore tests", branch: "main", phase: .running, rawStatus: "in_progress", url: URL(string: "https://github.com/example/app/actions/runs/482"), startedAt: now.addingTimeInterval(-360), activeJobs: [WorkflowJob(name: "Unit Tests", runnerName: "build-mac-1")]),
            WorkflowRun(id: 483, repository: "example/app", workflow: "Release", title: "Release 2.3", branch: "release/2.3", phase: .waiting, rawStatus: "queued", url: URL(string: "https://github.com/example/app/actions/runs/483"), startedAt: now.addingTimeInterval(-60))
        ]
        let tickets = [
            BuildTicket(ticket: "1", pid: 100, summary: "xcodebuild test AppCore-UnitTests", startedAt: now.addingTimeInterval(-180), phase: .building),
            BuildTicket(ticket: "2", pid: 101, summary: "xcodebuild build SampleApp", startedAt: now.addingTimeInterval(-30), phase: .waiting(position: 1))
        ]
        let servers = [
            DevServer(pid: 701, processName: "node", ports: [5173], project: "web-app", commandLine: "node /srv/example/web-app/node_modules/.bin/vite --host 127.0.0.1 --port 5173 --strictPort --config vite.config.ts", startedRaw: "Mon Nov 30 09:12:00 2026"),
            DevServer(pid: 702, processName: "bun", ports: [3000], project: "api", commandLine: "bun run dev", startedRaw: "Mon Nov 30 08:12:00 2026")
        ]
        if running {
            store.simulators = .fresh([simulators[0], simulators[2]], at: now)
            store.runs = .fresh([runs[0]], at: now)
            store.runners = .fresh([busyRunner, idleRunner], at: now)
            store.buildQueue = .fresh([tickets[0]], at: now)
            store.devServers = .fresh([servers[0]], at: now)
            return store
        }
        if idle {
            store.simulators = .fresh([simulators[2]], at: now)
            store.runs = .fresh([], at: now)
            store.runners = .fresh([idleRunner], at: now)
            store.buildQueue = .fresh([], at: now)
            store.devServers = .fresh([], at: now)
            if limit {
                store.runs = SectionState(
                    items: [], error: "GitHub-Kontingent aufgebraucht · wieder frei ab 10:50", errorDetail: nil,
                    updatedAt: now, lastSuccessAt: now.addingTimeInterval(-660), isStale: true
                )
            }
            return store
        }
        store.simulators = .fresh(simulators, at: now)
        store.runs = .fresh(runs, at: now)
        store.runners = .fresh([busyRunner, idleRunner], at: now)
        store.buildQueue = .fresh(tickets, at: now)
        store.devServers = .fresh(servers, at: now)
        if limit {
            store.runs = SectionState(
                items: [], error: "GitHub-Kontingent aufgebraucht · wieder frei ab 10:50", errorDetail: nil,
                updatedAt: now, lastSuccessAt: now.addingTimeInterval(-660), isStale: true
            )
            return store
        }
        store.ask(.shutdownSimulator(simulators[0]))
        store.actionError = ActionFailure(text: "Der Server ließ sich nicht stoppen.", detail: "Operation not permitted")
        return store
    }

    /// The menu bar item on a strip that imitates the bar (light or dark), with neighbours for scale,
    /// four times enlarged. The image is drawn in the given appearance, as the bar would.
    private static func renderMenuBar(status: MenuBarStatus, appearance: NSAppearance.Name, scale: Int, to path: String) {
        let item = MenuBarIcon.image(for: status)
        let points = NSSize(width: 150 + item.size.width, height: 24)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(points.width) * scale, pixelsHigh: Int(points.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap), let named = NSAppearance(named: appearance) else { return }
        bitmap.size = points
        let dark = appearance == .darkAqua
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        named.performAsCurrentDrawingAppearance {
            (dark ? NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.88, alpha: 1)).setFill()
            NSRect(origin: .zero, size: points).fill()
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.menuBarFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
            ("Wi-Fi" as NSString).draw(at: NSPoint(x: 10, y: 4), withAttributes: attributes)
            ("Di 10:42" as NSString).draw(at: NSPoint(x: points.width - 70, y: 4), withAttributes: attributes)
            let target = NSRect(x: 75, y: 4, width: item.size.width, height: item.size.height)
            if item.isTemplate {
                // The system tints a template image with the bar's text color; imitate that here.
                let tinted = NSImage(size: item.size, flipped: false) { rect in
                    item.draw(in: rect)
                    NSColor.labelColor.set()
                    rect.fill(using: .sourceIn)
                    return true
                }
                tinted.draw(in: target)
            } else {
                item.draw(in: target)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// `hover` draws every symbol button in its hover state, to check that feedback without a mouse.
    private static func render(store: DashboardStore, page: PanelPage, appearance: NSAppearance.Name, hover: Bool = false, expanded: Set<String> = [], to path: String) {
        let host = NSHostingView(rootView: DashboardView(store: store, maxHeight: 4000, page: page)
            .environment(\.forceIconHover, hover)
            .environment(\.forceExpanded, expanded)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: appearance)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = appearance == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.display()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
