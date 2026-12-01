import SwiftUI

/// The inline confirmation below a row. The question names the action, the buttons are "Zurück"
/// and the action itself. Esc triggers "Zurück"; nothing is confirmed by default.
struct ConfirmBar: View {
    let prompt: ConfirmationPrompt
    @FocusState private var backFocused: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                question
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 6) {
                question
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .font(.callout)
        .padding(.leading, 36)
        .padding(.trailing, 4)
        .padding(.top, 2)
        .padding(.bottom, 8)
        // The safe choice is focused, so a stray Return never ends something.
        .onAppear { backFocused = true }
        .accessibilityElement(children: .contain)
    }

    private var question: some View {
        Text(prompt.question)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Zurück", action: prompt.cancel)
                .keyboardShortcut(.cancelAction)
                .focused($backFocused)
                .controlSize(.small)
            Button(action: prompt.confirm) {
                Text(prompt.actionTitle)
            }
            .buttonStyle(DangerButtonStyle())
            .accessibilityLabel(Text(verbatim: prompt.actionLabel))
        }
    }
}

/// White text on a dark red: 5.5:1 in light and dark. The bright dark-mode `.red` would not reach 4.5:1.
struct DangerButtonStyle: ButtonStyle {
    static let fill = Color(red: 0.769, green: 0.188, blue: 0.169)

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Self.fill.opacity(isEnabled ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 6))
            .brightness(configuration.isPressed ? -0.1 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// A short message in an orange box. `detail` is the raw text behind it, offered only as a tooltip.
struct Notice: View {
    let text: String
    var detail: String?
    let symbol: String

    var body: some View {
        Label {
            Text(text).font(.callout)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.orange)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .help(detail ?? "")
    }
}
