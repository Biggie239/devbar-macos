import Foundation

/// An action that DevBar itself refuses before or instead of running a tool, because the target is
/// no longer what the user confirmed. It carries a finished German sentence for the panel; it is
/// not a tool failure and has no exit status.
public struct ActionRefusal: LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}

/// What the panel shows when a confirmed action (shut down, release, cancel, stop) fails: one short
/// German sentence, plus the raw text only for the private log and a tooltip.
public struct ActionFailure: Sendable, Equatable {
    /// The sentence for the panel.
    public let text: String
    /// The raw text behind it; nil when the sentence already is our own text.
    public let detail: String?

    public init(text: String, detail: String? = nil) {
        self.text = text
        self.detail = detail
    }

    /// Sentences of our own (refusals such as "Der Server läuft nicht mehr.") are thrown as
    /// `ActionRefusal` and shown as they are. Everything a tool said (non-zero
    /// status, timeouts, a missing tool, foreign error types) goes through `ErrorClassifier`; what it
    /// cannot name becomes a sentence for the action, and the raw text stays out of the panel.
    public static func make(for error: Error, action: PendingAction) -> ActionFailure {
        if let refusal = error as? ActionRefusal {
            let own = refusal.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { return ActionFailure(text: own) }
        }
        let source = errorSource(for: action)
        let kind = ErrorClassifier.kind(of: error, source: source)
        let raw = error.localizedDescription
        if kind == .unreadable {
            return ActionFailure(text: fallback(for: action), detail: raw)
        }
        return ActionFailure(text: ErrorClassifier.text(for: kind, source: source), detail: raw)
    }

    private static func errorSource(for action: PendingAction) -> ErrorClassifier.Source {
        switch action {
        case .cancelRun: .gitHub
        case .shutdownSimulator: .local(String(localized: "Simulator"))
        case .stopServer: .local(String(localized: "Server"))
        }
    }

    private static func fallback(for action: PendingAction) -> String {
        switch action {
        case .cancelRun: String(localized: "Der Lauf ließ sich nicht abbrechen.")
        case .shutdownSimulator(let simulator):
            simulator.isPool
                ? String(localized: "Der Simulator ließ sich nicht freigeben.")
                : String(localized: "Der Simulator ließ sich nicht beenden.")
        case .stopServer: String(localized: "Der Server ließ sich nicht stoppen.")
        }
    }
}
