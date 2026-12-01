import DevBarCore
import SwiftUI

// The row grid of Design.md: status 22 pt | flexible text | two fixed 28 pt action slots, one line
// high (at least 30 pt), 8 pt gap, 7 pt corner radius. A click on the text part opens the detail
// below the row; the action buttons are siblings of that button, never inside it.

/// The state of a row. Each state has its own symbol shape, its own color and always a text.
enum RowStatus {
    case ready, running, waiting, problem, idle

    var symbol: String {
        switch self {
        case .ready: "checkmark.circle"
        case .running: "play.circle.fill"
        case .waiting: "clock"
        case .problem: "exclamationmark.triangle"
        case .idle: "circle"
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .running: .blue
        case .waiting, .problem: .orange
        case .idle: .secondary
        }
    }

    var text: String {
        switch self {
        case .ready: String(localized: "bereit")
        case .running: String(localized: "läuft")
        case .waiting: String(localized: "wartet")
        case .problem: String(localized: "Problem")
        case .idle: String(localized: "ruhig")
        }
    }
}

/// One label/value pair of the detail block.
struct DetailItem: Identifiable {
    let label: String
    let value: String
    var id: String { label }

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// An icon button in one of the two action slots.
struct RowAction {
    let symbol: String
    /// Names action and target, for example "Simulator beenden: iPhone 17".
    let label: String
    var role: ButtonRole?
    var busy = false
    let perform: () -> Void
}

/// The inline question below a row: names the action, offers "Zurück" and the named action.
struct ConfirmationPrompt {
    let question: String
    let actionTitle: String
    /// Names action and target for VoiceOver.
    let actionLabel: String
    let confirm: () -> Void
    let cancel: () -> Void
}

#if DEBUG
extension EnvironmentValues {
    /// Debug preview only: draws every symbol button in its hover state.
    @Entry var forceIconHover = false
    /// Debug preview only: rows with these ids are drawn expanded.
    @Entry var forceExpanded: Set<String> = []
}
#endif

struct DashboardRow: View {
    let id: String
    let area: Area
    /// True in the overview list: a small dot in the area color shows where the row comes from.
    /// Decorative; the spoken label names the area in words.
    var showsOrigin = false
    let status: RowStatus
    let name: String
    /// Short state in secondary color, for example "xcodebuild · seit 4 min".
    let state: String
    let details: [DetailItem]
    var first: RowAction?
    var second: RowAction?
    var confirmation: ConfirmationPrompt?

    @State private var expanded = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    @Environment(\.forceExpanded) private var forceExpanded
    private var isExpanded: Bool { expanded || forceExpanded.contains(id) }
    #else
    private var isExpanded: Bool { expanded }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        StatusSymbol(status: status)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            // The name keeps its width up to the available space; the short state
                            // gives way first (and may disappear), then the name truncates.
                            if showsOrigin {
                                Circle()
                                    .fill(area.color)
                                    .frame(width: 7, height: 7)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                                    .layoutPriority(3)
                                    .accessibilityHidden(true)
                            }
                            Text(name)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(2)
                            Text(state)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isExpanded)
                                .layoutPriority(3)
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: spokenLabel))
                .accessibilityValue(Text(isExpanded ? LocalizedStringKey("aufgeklappt") : LocalizedStringKey("zugeklappt")))
                .accessibilityHint(Text("Zeigt oder verbirgt die Details"))
                .help(Text(verbatim: [name, state].filter { !$0.isEmpty }.joined(separator: "\n")))

                ActionSlot(action: first)
                ActionSlot(action: second)
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)
            .background(hovering ? AnyShapeStyle(Color.primary.opacity(0.06)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovering = $0 }

            if isExpanded {
                DetailBlock(items: details)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if let confirmation {
                ConfirmBar(prompt: confirmation)
            }
        }
    }

    private var spokenLabel: String {
        RowSpeech.label(area: String(localized: area.name), name: name, status: status.text, state: state)
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { expanded.toggle() }
    }
}

private struct StatusSymbol: View {
    let status: RowStatus

    var body: some View {
        Image(systemName: status.symbol)
            .font(.system(size: 15))
            .foregroundStyle(status.color)
            .frame(width: 22)
            .help(Text(verbatim: status.text))
            .accessibilityHidden(true)
    }
}

/// Label/value pairs; values wrap and are never cut off.
private struct DetailBlock: View {
    let items: [DetailItem]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 2) {
            ForEach(items) { item in
                // VoiceOver reads each pair as one phrase ("System: iOS 27.0"): the label cell is
                // hidden and the value cell carries both.
                GridRow {
                    Text(item.label)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.leading)
                        .accessibilityHidden(true)
                    Text(item.value)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text(verbatim: RowSpeech.pair(label: item.label, value: item.value)))
                }
            }
        }
        .font(.callout)
        .padding(.leading, 36)
        .padding(.trailing, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }
}

/// A fixed 28 pt column: an empty slot keeps its space, so every control sits at the same x in every row.
private struct ActionSlot: View {
    let action: RowAction?

    var body: some View {
        ZStack {
            if let action {
                IconButton(action: action)
            }
        }
        .frame(width: 28, height: 28)
    }
}

private struct IconButton: View {
    let action: RowAction

    var body: some View {
        Button(role: action.role, action: action.perform) {
            if action.busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: action.symbol)
            }
        }
        .buttonStyle(HoverIconButtonStyle())
        .disabled(action.busy)
        .help(Text(verbatim: action.label))
        .accessibilityLabel(Text(verbatim: action.label))
    }
}

/// Shows that a symbol is clickable: on hover a rounded fill appears and the symbol takes on the
/// accent color (red for ending actions); while pressed the fill gets stronger. The change is a
/// fill plus a color, not color alone.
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
            .frame(width: 26, height: 26)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(configuration.isPressed && isEnabled ? 0.2 : (highlighted ? 0.1 : 0)))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
