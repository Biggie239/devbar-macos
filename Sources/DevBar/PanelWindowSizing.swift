import AppKit
import SwiftUI

/// The `MenuBarExtra` window grows with its content but does not shrink when the content gets
/// smaller (for example going from the overview to a short area page): the window keeps the old
/// height and the content floats in the middle. This keeps the window exactly as tall as the panel,
/// with its top edge fixed under the menu bar.
extension View {
    func sizesMenuBarWindow() -> some View {
        modifier(MenuBarWindowSizing())
    }
}

private struct MenuBarWindowSizing: ViewModifier {
    /// Held weakly: the window owns this view, so a strong reference would keep it alive.
    @State private var window = WeakWindow()
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(WindowReader { found in
                window.value = found
                fit(found, to: height)
            })
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                height = newHeight
                fit(window.value, to: newHeight)
            }
    }

    private func fit(_ window: NSWindow?, to height: CGFloat) {
        guard let window, height > 0 else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - height) > 0.5 else { return }
        var frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.minY, width: content.width, height: height))
        frame.origin.y = window.frame.maxY - frame.height  // keep the top edge in place
        window.setFrame(frame, display: true)
    }
}

/// Hands the hosting `NSWindow` to SwiftUI once the view is in a window.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        // Forget the old window at once when the view leaves it, so no height change in between
        // can resize a window the panel is no longer in.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== window { found(nil) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Read the window when the hand-over runs, not when it was scheduled: a later move
            // (closed and reopened popover) must not hand over a window the view already left.
            DispatchQueue.main.async { [weak self, found] in found(self?.window) }
        }
    }
}

/// A weak reference that SwiftUI state can hold without keeping the window alive.
private final class WeakWindow {
    weak var value: NSWindow?
}
