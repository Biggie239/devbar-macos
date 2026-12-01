#if DEBUG
import AppKit
import SwiftUI

/// Debug-only: `DevBar --render-preview <folder>` refreshes once with live data, writes the panel
/// as `devbar-light.png` and `devbar-dark.png` (plus `devbar-hover-…` with every symbol button in
/// its hover state), and quits. Used for visual checks without
/// opening the menu bar by hand.
@MainActor
enum PreviewRenderer {
    static var outputFolder: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-preview"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func run(store: DashboardStore, into folder: String) {
        Task { @MainActor in
            await store.refreshLocal()
            await store.refreshGitHub()
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                render(store: store, appearance: appearance, hover: false, to: "\(folder)/devbar-\(name).png")
                render(store: store, appearance: appearance, hover: true, to: "\(folder)/devbar-hover-\(name).png")
            }
            NSApplication.shared.terminate(nil)
        }
    }

    /// `hover` draws every symbol button in its hover state, to check that feedback without a mouse.
    private static func render(store: DashboardStore, appearance: NSAppearance.Name, hover: Bool, to path: String) {
        let host = NSHostingView(rootView: DashboardView(store: store, maxHeight: 4000)
            .environment(\.forceIconHover, hover)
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
