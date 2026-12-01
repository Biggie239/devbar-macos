import Foundation

/// A request that was not sent because another one already hit the quota limit.
public struct QuotaStopped: Error, Sendable {
    public let kind: ErrorClassifier.Kind
}

/// Turns a failed command into one short German sentence for the menu. Raw tool output
/// (stderr, paths, repository names) never reaches the section notice; the app logs it privately
/// and may offer it as a tooltip.
public enum ErrorClassifier {
    /// Where the failed command belongs. GitHub-specific kinds (quota, sign-in, network) are only
    /// recognised for `gh`; a local tool that merely mentions "rate limit" stays "unreadable".
    public enum Source: Sendable, Equatable {
        case gitHub
        /// A local source, named as in "<Quelle> ließ sich nicht lesen", for example "Prozessliste".
        case local(String)

        var name: String {
            switch self {
            case .gitHub: "GitHub"
            case .local(let name): name
            }
        }
    }

    public enum Kind: Sendable, Equatable {
        /// The core quota is used up; it is free again at a fixed time.
        case rateLimited
        /// Secondary rate limit or abuse throttling: no fixed reset time, a short wait helps.
        case throttled
        case notSignedIn
        case offline
        case timeout
        /// A tool that could not be started, by a fixed name (never a path).
        case toolMissing(String)
        case unreadable
    }

    /// The kinds that must stop further GitHub requests.
    public static func quotaKind(of error: Error) -> Kind? {
        let kind = kind(of: error, source: .gitHub)
        return kind == .rateLimited || kind == .throttled ? kind : nil
    }

    public static func kind(of error: Error, source: Source) -> Kind {
        if let stopped = error as? QuotaStopped { return stopped.kind }
        if let command = error as? CommandError {
            switch command {
            case .notFound(let tool):
                return .toolMissing(toolName(tool))
            case .timedOut:
                return .timeout
            case .failed(_, let status, let message):
                if source == .gitHub { return gitHubKind(status: status, text: message) }
                return .unreadable
            }
        }
        if source == .gitHub { return gitHubKind(status: nil, text: error.localizedDescription) }
        return .unreadable
    }

    /// A tool is named by its file name, never by the path it was looked up at.
    static func toolName(_ tool: String) -> String {
        tool.contains("/") ? URL(fileURLWithPath: tool).lastPathComponent : tool
    }

    /// The HTTP status of a `gh` diagnostic: "gh: Bad credentials (HTTP 401)" or "HTTP 404: Not Found (url)".
    public static func httpStatus(in text: String) -> Int? {
        let patterns = [#"\(HTTP (\d{3})\)"#, #"HTTP (\d{3}):"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            return Int(text[range])
        }
        return nil
    }

    /// The structured HTTP status decides first: 401 is a sign-in problem however the text reads,
    /// 403 and 429 are limits only when the text (or 429 itself) says so, any other status is
    /// never a limit. Without a status, only recognizable `gh` limit and sign-in messages count.
    static func gitHubKind(status exit: Int32?, text: String) -> Kind {
        let lower = text.lowercased()
        let secondary = lower.contains("secondary rate limit") || lower.contains("abuse detection")
        let primary = lower.contains("api rate limit exceeded")
        if let http = httpStatus(in: text) {
            switch http {
            case 401:
                return .notSignedIn
            case 403:
                if secondary { return .throttled }
                return primary ? .rateLimited : .unreadable
            case 429:
                return primary && !secondary ? .rateLimited : .throttled
            default:
                return .unreadable
            }
        }
        if secondary { return .throttled }
        if primary { return .rateLimited }
        if lower.contains("gh auth login") || lower.contains("not logged in") || exit == 4 { return .notSignedIn }
        let offlineMarkers = [
            "error connecting to", "no such host", "dial tcp", "network is unreachable", "could not resolve host",
            "connection refused", "connection reset", "i/o timeout", "tls handshake timeout", "appears to be offline",
            "check your internet connection"
        ]
        if offlineMarkers.contains(where: lower.contains) { return .offline }
        return .unreadable
    }

    /// The sentence for the notice. `rateLimitReset` is the time the GitHub quota is free again,
    /// when it could be looked up.
    public static func message(for error: Error, source: Source, rateLimitReset: Date? = nil, timeZone: TimeZone = .current) -> String {
        text(for: kind(of: error, source: source), source: source, rateLimitReset: rateLimitReset, timeZone: timeZone)
    }

    public static func text(for kind: Kind, source: Source, rateLimitReset: Date? = nil, timeZone: TimeZone = .current) -> String {
        switch kind {
        case .rateLimited:
            guard let reset = rateLimitReset else { return String(localized: "GitHub-Kontingent aufgebraucht") }
            return String(localized: "GitHub-Kontingent aufgebraucht · wieder frei ab \(clock(reset, timeZone: timeZone))")
        case .throttled:
            return String(localized: "GitHub drosselt Anfragen · kurz warten")
        case .notSignedIn:
            return String(localized: "GitHub-CLI nicht angemeldet (gh auth login)")
        case .offline:
            return String(localized: "GitHub nicht erreichbar")
        case .timeout:
            let name = source.name
            return String(localized: "\(name) antwortet nicht")
        case .toolMissing(let tool):
            return String(localized: "\(tool) wurde nicht gefunden.")
        case .unreadable:
            let name = source.name
            return String(localized: "\(name) ließ sich nicht lesen")
        }
    }

    /// The notice of a section whose data is not all from the latest read:
    /// "<Meldung> · letzter vollständiger Stand 14:03". Named like this because after a partial
    /// read, parts of the data are newer than that time, never older.
    public static func notice(_ message: String, since: Date?, timeZone: TimeZone = .current) -> String {
        guard let since else { return message }
        return message + " · " + String(localized: "letzter vollständiger Stand \(clock(since, timeZone: timeZone))")
    }

    /// Local time as `HH:mm`.
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
