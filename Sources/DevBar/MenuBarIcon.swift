import AppKit
import DevBarCore
import SwiftUI

/// The menu bar item's image, drawn in code from the shapes of the approved menu bar glyph
/// (viewBox 16 × 16: rounded frame, three text lines), so no extra asset is published.
///
/// Idle: a template image, which macOS tints for light, dark and wallpaper-tinted menu bars.
///
/// With a status dot (or a count): a template image cannot carry a colored dot, so the image is
/// not a template and draws everything itself, glyph, dot and count, in a drawing handler. The
/// handler runs with the appearance of the place it is drawn in, so the glyph and the count use
/// `NSColor.labelColor` and follow the menu bar's light or dark look, while the dot keeps its
/// color. A small gap around the dot is cut out of the glyph (not painted in a guessed bar color). The mark is a filled disc for running and a hollow ring for attention..
enum MenuBarIcon {
    static let side: CGFloat = 16
    private static let countGap: CGFloat = 3
    private static func countFont() -> NSFont { .monospacedDigitSystemFont(ofSize: 11, weight: .semibold) }

    static func image(for status: MenuBarStatus) -> NSImage {
        guard status.mark != nil || status.count != nil else {
            let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
                NSColor.black.setStroke()
                drawGlyph(cutout: nil)
                return true
            }
            image.isTemplate = true
            return image
        }
        let countText = status.count.map(String.init)
        let countWidth = countText.map { ceil(($0 as NSString).size(withAttributes: [.font: countFont()]).width) + countGap } ?? 0
        let image = NSImage(size: NSSize(width: side + countWidth, height: side), flipped: true) { _ in
            NSColor.labelColor.setStroke()
            drawGlyph(cutout: status.mark == nil ? nil : dotCenter)
            if let mark = status.mark { drawMark(mark) }
            if let countText {
                let attributes: [NSAttributedString.Key: Any] = [.font: countFont(), .foregroundColor: NSColor.labelColor]
                let size = (countText as NSString).size(withAttributes: attributes)
                (countText as NSString).draw(at: NSPoint(x: side + countGap, y: (side - size.height) / 2), withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Running: a filled blue disc. Attention: a hollow orange ring of the same outer size, so the
    /// two states differ in shape and not only in color. The ring's hollow center stays empty
    /// (the cutout of the glyph reaches over it).
    private static func drawMark(_ mark: MenuBarMark) {
        switch mark {
        case .running:
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: dotRect(radius: outerRadius)).fill()
        case .attention:
            NSColor.systemOrange.setStroke()
            let ring = NSBezierPath(ovalIn: dotRect(radius: outerRadius - ringWidth / 2))
            ring.lineWidth = ringWidth
            ring.stroke()
        }
    }

    private static let outerRadius: CGFloat = 3
    private static let ringWidth: CGFloat = 1.5

    private static let dotCenter = NSPoint(x: 13, y: 3)

    private static func dotRect(radius: CGFloat) -> NSRect {
        NSRect(x: dotCenter.x - radius, y: dotCenter.y - radius, width: radius * 2, height: radius * 2)
    }

    /// The frame and the three lines of the SVG, stroked in the current stroke color. With a
    /// cutout, a ring of 1 pt around the dot (radius 4) is left empty.
    private static func drawGlyph(cutout: NSPoint?) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if cutout != nil {
            let clip = NSBezierPath(rect: NSRect(x: -4, y: -4, width: side + 8, height: side + 8))
            clip.append(NSBezierPath(ovalIn: dotRect(radius: 4)))
            clip.windingRule = .evenOdd
            clip.addClip()
        }
        let frame = NSBezierPath(roundedRect: NSRect(x: 1, y: 1.5, width: 14, height: 13), xRadius: 3.2, yRadius: 3.2)
        frame.lineWidth = 1.3
        frame.stroke()
        let lines = NSBezierPath()
        for (y, endX) in [(5.5, 11.0), (8.0, 9.0), (10.5, 10.0)] {
            lines.move(to: NSPoint(x: 4, y: y))
            lines.line(to: NSPoint(x: endX, y: y))
        }
        lines.lineWidth = 1.3
        lines.lineCapStyle = .round
        lines.stroke()
    }
}

/// The scene's label: one image that carries the dot and the count, with the status in words for VoiceOver.
struct MenuBarLabel: View {
    let status: MenuBarStatus

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: status))
            .accessibilityLabel(Text(verbatim: status.label))
    }
}
