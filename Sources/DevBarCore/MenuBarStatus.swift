import Foundation

/// The mark next to the menu bar icon. Each kind has its own shape as well as its own color, so
/// the state never rests on color alone (the app draws `.running` as a filled blue disc and
/// `.attention` as a hollow orange ring).
public enum MenuBarMark: Sendable, Equatable {
    /// Something waits, has a problem, or an area's data is stale or unreadable.
    case attention
    /// Something runs and nothing needs attention.
    case running
}

/// What the menu bar item shows: the worst state as a mark (none when idle), the number of entries
/// in "Läuft gerade" (hidden at zero) and the same in words for VoiceOver. Pure rules (Design.md,
/// "Menu bar"); the app only draws the result.
public struct MenuBarStatus: Sendable, Equatable {
    public let mark: MenuBarMark?
    /// Entries of "Läuft gerade" (the very list of the overview); nil when there are none.
    public let count: Int?
    /// "DevBar, 3 aktiv, eine wartet", "DevBar, ruhig", …
    public let label: String

    /// `entries` is the list "Läuft gerade", `tiles` the four area tiles (they carry stale and
    /// loading). Rules:
    ///
    /// - Attention (orange ring) wins: any waiting or problem entry, or any stale area. A stale area means "nothing
    ///   runs" cannot be promised, so even an otherwise empty list gets the mark (never red: red is
    ///   reserved for destructive buttons).
    /// - Blue: something runs and nothing needs attention.
    /// - No mark: idle, and also before the first read finished (loading). The panel says "Wird
    ///   geladen …" there; a mark for a state that is still unknown would be noise, and it is
    ///   corrected by the first read within seconds. Entries already known still show their mark.
    public static func make(entries: [PanelOverview.Entry], tiles: [AreaTile]) -> MenuBarStatus {
        let waiting = entries.filter { $0.level == .waiting }.count
        let problems = entries.filter { $0.level == .problem }.count
        let stale = tiles.contains { if case .stale = $0.subline { true } else { false } }
        let loading = tiles.contains { $0.subline == .loading }

        let mark: MenuBarMark? =
            if waiting > 0 || problems > 0 || stale { .attention }
            else if !entries.isEmpty { .running }
            else { nil }

        var parts = [String(localized: "DevBar")]
        if !entries.isEmpty { parts.append(String(localized: "\(entries.count) aktiv")) }
        if waiting == 1 {
            parts.append(String(localized: "eine wartet"))
        } else if waiting > 1 {
            parts.append(String(localized: "\(waiting) warten"))
        }
        if problems == 1 {
            parts.append(String(localized: "ein Problem"))
        } else if problems > 1 {
            parts.append(String(localized: "\(problems) Probleme"))
        }
        if stale {
            parts.append(String(localized: "Daten teilweise veraltet"))
        } else if entries.isEmpty {
            parts.append(loading ? String(localized: "lädt") : String(localized: "ruhig"))
        }
        return MenuBarStatus(mark: mark, count: entries.isEmpty ? nil : entries.count, label: parts.joined(separator: ", "))
    }
}
