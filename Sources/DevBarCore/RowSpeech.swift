import Foundation

/// What VoiceOver reads for a row and for the pairs of its detail block. Pure text rules, so they
/// can be tested without the UI.
public enum RowSpeech {
    /// "Area: name, status, state". The status word is dropped when the state already starts with it
    /// ("läuft" and "läuft · seit 4 min" say it once), and an empty state adds nothing, so there is
    /// neither a repetition nor a dangling comma.
    public static func label(area: String, name: String, status: String, state: String) -> String {
        let state = state.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [name]
        if !state.isEmpty, startsWithWord(state, status) {
            parts.append(state)
        } else {
            parts.append(status)
            if !state.isEmpty, state != name { parts.append(state) }
        }
        return "\(area): \(parts.filter { !$0.isEmpty }.joined(separator: ", "))"
    }

    /// One label/value pair of the detail block as one phrase: "System: iOS 27.0".
    public static func pair(label: String, value: String) -> String {
        "\(label): \(value)"
    }

    /// True if `text` begins with `word` as a whole word (case-insensitive), so "wartet · Platz 1"
    /// starts with "wartet" but "wartet" does not start with "wart".
    private static func startsWithWord(_ text: String, _ word: String) -> Bool {
        guard !word.isEmpty, text.lowercased().hasPrefix(word.lowercased()) else { return false }
        let rest = text.dropFirst(word.count)
        guard let next = rest.first else { return true }
        return !next.isLetter && !next.isNumber
    }
}
