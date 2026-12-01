import Foundation

/// Numbers refreshes so only the newest, not cancelled one may write its result.
public struct GenerationCounter: Sendable, Equatable {
    public private(set) var latest = 0

    public init() {}

    public mutating func next() -> Int {
        latest += 1
        return latest
    }

    /// A result belongs to the latest refresh and nobody cancelled it.
    public func accepts(_ generation: Int, cancelled: Bool) -> Bool {
        !cancelled && generation == latest
    }
}

/// Remembers until when GitHub refuses requests so refreshes stay away until then
/// (which also saves quota), and which refresh set that wait.
public struct RateLimitGate: Sendable, Equatable {
    /// Wait for a used-up quota whose reset time could not be looked up.
    public static let fallbackBackoff: TimeInterval = 5 * 60
    /// Wait after secondary throttling, which has no fixed reset time.
    public static let throttleBackoff: TimeInterval = 60

    public private(set) var until: Date?
    /// The refresh (generation) whose signal set the wait; only it may adjust the deadline.
    public private(set) var owner: Int?

    public init() {}

    public func isBlocking(at now: Date) -> Bool {
        until.map { now < $0 } ?? false
    }

    /// A quota signal was accepted: wait right away, with the fallback time of its kind.
    public mutating func recordProvisional(_ kind: ErrorClassifier.Kind, generation: Int, now: Date) {
        let wait = kind == .throttled ? Self.throttleBackoff : Self.fallbackBackoff
        let deadline = now + wait
        // A later signal never shortens a wait that is already running.
        if let until, until > deadline { self.owner = generation; return }
        until = deadline
        owner = generation
    }

    /// Replaces the provisional deadline by the real reset time. Only the refresh that set the wait
    /// may do this, and only with a time in the future.
    @discardableResult
    public mutating func updateDeadline(resetAt: Date?, generation: Int, now: Date) -> Bool {
        guard owner == generation, let resetAt, resetAt > now else { return false }
        until = resetAt
        return true
    }

    public mutating func clear() {
        until = nil
        owner = nil
    }
}

/// The decisions of the GitHub refresh that depend on order and overlap, without any I/O:
/// which result may be written, when a quota signal starts a wait, who may change it.
public struct GitHubRefreshControl: Sendable, Equatable {
    public struct Ticket: Sendable, Equatable {
        public let generation: Int
        public let startedAt: Date
    }

    public private(set) var counter = GenerationCounter()
    public private(set) var gate = RateLimitGate()
    /// A refresh is running. Refreshes never overlap: one requested meanwhile is coalesced into a
    /// single follow-up after the running one, so a quota signal always comes from the latest.
    public private(set) var isRunning = false
    public private(set) var followUpRequested = false

    public init() {}

    /// Starts a refresh. nil when it is cancelled already, GitHub is refusing requests, or one is
    /// running (then a follow-up is remembered); in all cases no generation is taken.
    public mutating func begin(now: Date, cancelled: Bool) -> Ticket? {
        if cancelled { return nil }
        if isRunning {
            followUpRequested = true
            return nil
        }
        if gate.isBlocking(at: now) { return nil }
        isRunning = true
        return Ticket(generation: counter.next(), startedAt: now)
    }

    /// The running refresh is over (whatever its result). True when one was requested meanwhile and
    /// must run now; cancellation drops the follow-up.
    public mutating func end(cancelled: Bool) -> Bool {
        isRunning = false
        let followUp = followUpRequested && !cancelled
        followUpRequested = false
        return followUp
    }

    /// Whether a result may be written: still the latest refresh and not cancelled.
    public func isCurrent(_ ticket: Ticket, cancelled: Bool) -> Bool {
        counter.accepts(ticket.generation, cancelled: cancelled)
    }

    /// Takes the quota signal of a returned refresh. Returns false when the result is not valid
    /// (replaced or cancelled) and must be dropped completely. A valid signal starts the wait
    /// immediately, before any slow reset lookup. A valid result without a signal ends a wait only
    /// if that refresh started after the wait was over, so an older overlapping refresh that
    /// happened to succeed cannot cancel a limit detected meanwhile.
    public mutating func accept(quota: ErrorClassifier.Kind?, ticket: Ticket, cancelled: Bool, now: Date) -> Bool {
        guard isCurrent(ticket, cancelled: cancelled) else { return false }
        if let quota {
            gate.recordProvisional(quota, generation: ticket.generation, now: now)
        } else if let until = gate.until, ticket.startedAt >= until {
            gate.clear()
        }
        return true
    }

    /// The reset time arrived. Valid only for the refresh that set the wait and only while it is
    /// still the latest and not cancelled. Returns whether the section may be written.
    public mutating func applyReset(_ resetAt: Date?, ticket: Ticket, cancelled: Bool, now: Date) -> Bool {
        guard isCurrent(ticket, cancelled: cancelled) else { return false }
        gate.updateDeadline(resetAt: resetAt, generation: ticket.generation, now: now)
        return true
    }
}

/// A refresh loop that stops when its task is cancelled: a cancelled sleep ends the loop instead of
/// starting one more refresh.
public enum RefreshLoop {
    public static func run(
        every interval: Duration,
        sleepFirst: Bool,
        isolation: isolated (any Actor)? = #isolation,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refresh: () async -> Void
    ) async {
        while !Task.isCancelled {
            if sleepFirst {
                do { try await sleep(interval) } catch { return }
                if Task.isCancelled { return }
            }
            await refresh()
            if !sleepFirst {
                do { try await sleep(interval) } catch { return }
            }
        }
    }
}
