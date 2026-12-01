import DevBarCore
import SwiftUI

/// The identity of the four areas of the panel (Design.md, "Color"): the color marks where
/// something comes from and is never used for a state. The enum itself lives in `DevBarCore`.
extension Area {
    var name: LocalizedStringResource {
        switch self {
        case .simulators: "Simulatoren"
        case .ci: "CI"
        case .builds: "Builds"
        case .servers: "Server"
        }
    }

    var symbol: String {
        switch self {
        case .simulators: "iphone"
        case .ci: "arrow.triangle.2.circlepath"
        case .builds: "hammer"
        case .servers: "network"
        }
    }

    /// System colors, except teal: the system teal is too light for a white glyph in both
    /// appearances (2.2:1 and 1.9:1), so it uses a darker shade (4.2:1). The others keep at least
    /// 3:1 with white as they are.
    var color: Color {
        switch self {
        case .simulators: .indigo
        case .ci: .purple
        case .builds: Color(red: 0.106, green: 0.529, blue: 0.600)
        case .servers: .brown
        }
    }
}

/// White glyph on a rounded square in the area color.
struct AreaIcon: View {
    let area: Area
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: area.symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(area.color, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}
