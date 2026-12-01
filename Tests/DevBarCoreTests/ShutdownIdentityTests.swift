import Foundation
import Testing
@testable import DevBarCore

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

/// Class "a confirmed shutdown only runs against the usage that was confirmed": the label is for
/// display, the identity (pid plus start time of every user process) is what is compared. Paths:
/// plan comparison, confirmation expiry, the fresh read right before the action, and the label
/// colliding for a different pid, a reused pid, and an additional user.
@Suite struct ShutdownIdentityTests {
    private static let udid = "ABCD-1234"
    private static let start = "Mon Nov 30 15:00:00 2026"
    private static let later = "Mon Nov 30 16:30:00 2026"

    /// `parents` maps a pid to its parent pid; everything else hangs off pid 1.
    private func snapshot(_ lines: [(pid: Int, started: String, command: String)], parents: [Int: Int] = [:]) -> ProcessSnapshot {
        ProcessSnapshot.parse(lines.map { "  \($0.pid)  \(parents[$0.pid] ?? 1) \($0.started)     \($0.command)" }.joined(separator: "\n"))
    }

    private func read(_ lines: [(pid: Int, started: String, command: String)], parents: [Int: Int] = [:]) async throws -> Simulator? {
        let processes = snapshot(lines, parents: parents)
        let free = Simulator(udid: Self.udid, name: "iPhone 17", runtime: "iOS 27.0", isPool: false)
        return try await SimulatorProvider.currentState(
            of: Self.udid, listBooted: { [free] }, readClaim: { _ in nil }, snapshot: { processes }
        )
    }

    private let direct = (pid: 10, started: "Mon Nov 30 15:00:00 2026", command: "/usr/local/bin/codex exec \(ShutdownIdentityTests.udid)")
    private let behindNode = (pid: 20, started: "Mon Nov 30 15:00:00 2026", command: "node /usr/local/bin/codex exec \(ShutdownIdentityTests.udid)")

    @Test func labelIsSeparateFromIdentity() async throws {
        let a = try #require(try await read([direct]))
        let b = try #require(try await read([behindNode]))
        #expect(a.usedBy == "Codex")
        #expect(b.usedBy == "Codex", "both display the same label ...")
        #expect(a.usageIdentity == [ProcessIdentity(pid: 10, startedRaw: Self.start, command: direct.command)])
        #expect(a.usageIdentity != b.usageIdentity, "... and are still different users")
    }

    @Test func differentPidWithTheSameLabelRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read([direct]))
        let now = try #require(try await read([behindNode]))
        #expect(confirmed.usedBy == now.usedBy)
        let plan = SimulatorProvider.plan(selected: confirmed, current: now, poolToolAvailable: true)
        #expect(plan != .shutdownDevice)
        guard case .refuse = plan else { Issue.record("expected refusal, got \(plan)"); return }
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)), "the open confirmation expires")
    }

    @Test func reusedPidWithTheSameLabelRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read([direct]))
        var reused = direct
        reused.started = Self.later
        let now = try #require(try await read([reused]))
        #expect(confirmed.usedBy == now.usedBy)
        #expect(confirmed.usageIdentity.map(\.pid) == now.usageIdentity.map(\.pid), "same pid")
        guard case .refuse = SimulatorProvider.plan(selected: confirmed, current: now, poolToolAvailable: true) else {
            Issue.record("a reused pid must refuse")
            return
        }
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)))
    }

    @Test func anAdditionalUserWithTheSameLabelRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read([direct]))
        var second = direct
        second.pid = 11
        let now = try #require(try await read([direct, second]))
        #expect(confirmed.usedBy == now.usedBy)
        guard case .refuse = SimulatorProvider.plan(selected: confirmed, current: now, poolToolAvailable: true) else {
            Issue.record("a second user must refuse")
            return
        }
    }

    @Test func theSameUsersStillAllowTheConfirmedShutdown() async throws {
        let confirmed = try #require(try await read([direct]))
        let now = try #require(try await read([direct]))
        #expect(SimulatorProvider.plan(selected: confirmed, current: now, poolToolAvailable: true) == .shutdownDevice)
        #expect(PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)))
    }

    /// The fresh read right before the action (`shutdown` → `currentState`) catches it too, and no
    /// command is sent.
    @Test func theActionRereadsAndSendsNothingWhenTheUserChanged() async throws {
        let confirmed = try #require(try await read([direct]))
        let calls = Calls()
        let processes = snapshot([behindNode])
        await #expect(throws: ActionRefusal.self) {
            try await SimulatorProvider.shutdown(
                confirmed,
                current: {
                    try await SimulatorProvider.currentState(
                        of: Self.udid,
                        listBooted: { [Simulator(udid: Self.udid, name: "iPhone 17", runtime: "iOS 27.0", isPool: false)] },
                        readClaim: { _ in nil },
                        snapshot: { processes }
                    )
                },
                poolToolAvailable: true,
                run: { executable, arguments, _ in calls.add(([executable] + arguments).joined(separator: " ")) }
            )
        }
        #expect(calls.all.isEmpty)
    }

    @Test func theActionRunsExactlyOnceForTheConfirmedUsers() async throws {
        let confirmed = try #require(try await read([direct]))
        let calls = Calls()
        let processes = snapshot([direct])
        try await SimulatorProvider.shutdown(
            confirmed,
            current: {
                try await SimulatorProvider.currentState(
                    of: Self.udid,
                    listBooted: { [Simulator(udid: Self.udid, name: "iPhone 17", runtime: "iOS 27.0", isPool: false)] },
                    readClaim: { _ in nil },
                    snapshot: { processes }
                )
            },
            poolToolAvailable: true,
            run: { executable, arguments, _ in calls.add(([executable] + arguments).joined(separator: " ")) }
        )
        #expect(calls.all == ["/usr/bin/xcrun simctl shutdown \(Self.udid)"])
    }

    @Test func identityComesFromTheSameProcessListAsTheLabel() {
        let processes = snapshot([direct, (pid: 30, started: Self.start, command: "launchd_sim /x/CoreSimulator/Devices/\(Self.udid)/launchd.plist")])
        #expect(SimulatorProvider.usageIdentity(of: Self.udid, processes: processes) == [ProcessIdentity(pid: 10, startedRaw: Self.start, command: direct.command)], "simulator internals are no users")
    }

    // MARK: - The child the label is taken from

    /// The shell names the device in ambiguous text (`cd … &&`), so the label comes from its child.
    private func shellWithChild(childPid: Int, childStarted: String = "Mon Nov 30 15:00:05 2026", shellStarted: String = "Mon Nov 30 15:00:00 2026") -> [(pid: Int, started: String, command: String)] {
        [
            (pid: 10, started: shellStarted, command: "/bin/zsh -c cd /tmp && run \(Self.udid)"),
            (pid: childPid, started: childStarted, command: "/usr/local/bin/codex exec --model x")
        ]
    }

    private func shutdownCalls(confirmed: Simulator, now: [(pid: Int, started: String, command: String)], parents: [Int: Int]) async -> (threw: Bool, calls: [String]) {
        let calls = Calls()
        let processes = snapshot(now, parents: parents)
        do {
            try await SimulatorProvider.shutdown(
                confirmed,
                current: {
                    try await SimulatorProvider.currentState(
                        of: Self.udid,
                        listBooted: { [Simulator(udid: Self.udid, name: "iPhone 17", runtime: "iOS 27.0", isPool: false)] },
                        readClaim: { _ in nil },
                        snapshot: { processes }
                    )
                },
                poolToolAvailable: true,
                run: { executable, arguments, _ in calls.add(([executable] + arguments).joined(separator: " ")) }
            )
            return (false, calls.all)
        } catch {
            return (true, calls.all)
        }
    }

    @Test func aNewChildBehindTheSameShellWithTheSameLabelRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(shellWithChild(childPid: 20), parents: [20: 10]))
        let now = try #require(try await read(shellWithChild(childPid: 21), parents: [21: 10]))
        #expect(confirmed.usedBy == "Codex")
        #expect(confirmed.usedBy == now.usedBy, "same shell, same label")
        #expect(confirmed.usageIdentity != now.usageIdentity, "the child is part of the identity")
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)), "the confirmation expires")
        let outcome = await shutdownCalls(confirmed: confirmed, now: shellWithChild(childPid: 21), parents: [21: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty, "the shutdown command is called zero times")
    }

    @Test func aReusedChildPidWithAnotherStartTimeRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(shellWithChild(childPid: 20), parents: [20: 10]))
        let reusedLines = shellWithChild(childPid: 20, childStarted: "Mon Nov 30 15:40:00 2026")
        let now = try #require(try await read(reusedLines, parents: [20: 10]))
        #expect(confirmed.usedBy == now.usedBy)
        #expect(confirmed.usageIdentity.map(\.pid) == now.usageIdentity.map(\.pid), "same pids")
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)))
        let outcome = await shutdownCalls(confirmed: confirmed, now: reusedLines, parents: [20: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
    }

    @Test func theSameShellAndChildStillAllowTheShutdown() async throws {
        let confirmed = try #require(try await read(shellWithChild(childPid: 20), parents: [20: 10]))
        let outcome = await shutdownCalls(confirmed: confirmed, now: shellWithChild(childPid: 20), parents: [20: 10])
        #expect(!outcome.threw)
        #expect(outcome.calls == ["/usr/bin/xcrun simctl shutdown \(Self.udid)"])
    }

    @Test func everyProcessOnTheChainToTheLabelIsPartOfTheIdentity() async throws {
        // shell → env → codex: a replaced middle process changes the identity as well.
        func chain(middle: Int) -> [(pid: Int, started: String, command: String)] {
            [
                (pid: 10, started: "Mon Nov 30 15:00:00 2026", command: "/bin/zsh -c cd /tmp && run \(Self.udid)"),
                (pid: middle, started: "Mon Nov 30 15:00:02 2026", command: "/usr/bin/env A=1"),
                (pid: 30, started: "Mon Nov 30 15:00:05 2026", command: "/usr/local/bin/codex exec")
            ]
        }
        let a = try #require(try await read(chain(middle: 20), parents: [20: 10, 30: 20]))
        let b = try #require(try await read(chain(middle: 21), parents: [21: 10, 30: 21]))
        #expect(a.usageIdentity.map(\.pid) == [10, 20, 30])
        #expect(a.usedBy == b.usedBy, "same label")
        #expect(a != b)
    }

    // MARK: - The identity is the whole subtree, whatever the label says

    /// `sh -c codex <UDID>`: the text parses fine, the label is "Codex" from the command line, and a
    /// real child runs below the shell. The child is still part of the identity.
    private func simpleShell(child: Int, childStarted: String = "Mon Nov 30 15:00:05 2026", extra: [(pid: Int, started: String, command: String)] = []) -> [(pid: Int, started: String, command: String)] {
        [
            (pid: 10, started: "Mon Nov 30 15:00:00 2026", command: "/bin/sh -c codex exec \(Self.udid)"),
            (pid: child, started: childStarted, command: "/usr/local/bin/codex exec")
        ] + extra
    }

    @Test func aNewChildBehindAShellWhoseTextParsesRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(simpleShell(child: 20), parents: [20: 10]))
        let now = try #require(try await read(simpleShell(child: 21), parents: [21: 10]))
        #expect(confirmed.usedBy == "Codex")
        #expect(confirmed.usedBy == now.usedBy)
        #expect(confirmed.usageIdentity.map(\.pid) == [10, 20])
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)), "the confirmation expires")
        let outcome = await shutdownCalls(confirmed: confirmed, now: simpleShell(child: 21), parents: [21: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty, "zero shutdown calls")
    }

    @Test func aReusedChildPidWithANewStartTimeRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(simpleShell(child: 20), parents: [20: 10]))
        let reused = simpleShell(child: 20, childStarted: "Mon Nov 30 15:40:00 2026")
        let outcome = await shutdownCalls(confirmed: confirmed, now: reused, parents: [20: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
    }

    @Test func anExtraGrandchildAppearingRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(simpleShell(child: 20), parents: [20: 10]))
        let grandchild = [(pid: 30, started: "Mon Nov 30 15:10:00 2026", command: "/usr/bin/some-helper")]
        let now = try #require(try await read(simpleShell(child: 20, extra: grandchild), parents: [20: 10, 30: 20]))
        #expect(now.usageIdentity.map(\.pid) == [10, 20, 30])
        #expect(confirmed.usedBy == now.usedBy, "the label does not change; the subtree does")
        let outcome = await shutdownCalls(confirmed: confirmed, now: simpleShell(child: 20, extra: grandchild), parents: [20: 10, 30: 20])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
    }

    @Test func anUnchangedSubtreeStillAllowsTheShutdown() async throws {
        let grandchild = [(pid: 30, started: "Mon Nov 30 15:10:00 2026", command: "/usr/bin/some-helper")]
        let lines = simpleShell(child: 20, extra: grandchild)
        let confirmed = try #require(try await read(lines, parents: [20: 10, 30: 20]))
        let outcome = await shutdownCalls(confirmed: confirmed, now: lines, parents: [20: 10, 30: 20])
        #expect(!outcome.threw)
        #expect(outcome.calls == ["/usr/bin/xcrun simctl shutdown \(Self.udid)"])
    }

    @Test func aParentLinkFromAProcessThatStartedLaterIsNotFollowed() {
        // pid 10 was reused after 20's real parent ended: it started after its "child".
        let ps = ProcessSnapshot.parse("""
          10     1 Mon Nov 30 15:00:09 2026     /bin/sh -c codex exec \(Self.udid)
          20    10 Mon Nov 30 15:00:01 2026     /usr/local/bin/codex exec
        """)
        #expect(SimulatorProvider.usageIdentity(of: Self.udid, processes: ps).map(\.pid) == [10])
        let unreadable = ProcessSnapshot.parse("""
          10     1 Foo Bar 99 99:99:99 9999     /bin/sh -c codex exec \(Self.udid)
          20    10 Mon Nov 30 15:00:01 2026     /usr/local/bin/codex exec
        """)
        #expect(SimulatorProvider.usageIdentity(of: Self.udid, processes: unreadable).map(\.pid) == [10, 20], "unreadable start time: followed (fail closed)")
    }

    // MARK: - exec keeps pid and start time; unreadable start times prove nothing

    /// The same pid with the same start time that now runs another program (an `exec`).
    @Test func aProgramChangeUnderTheSamePidAndStartTimeRefusesTheShutdown() async throws {
        let confirmed = try #require(try await read(simpleShell(child: 20), parents: [20: 10]))
        var execed = simpleShell(child: 20)
        execed[1].command = "/usr/local/bin/other-tool --flag"
        let now = try #require(try await read(execed, parents: [20: 10]))
        #expect(confirmed.usageIdentity.map(\.pid) == now.usageIdentity.map(\.pid))
        #expect(confirmed.usageIdentity.map(\.startedRaw) == now.usageIdentity.map(\.startedRaw), "pid and start time are unchanged")
        #expect(confirmed.usageIdentity != now.usageIdentity, "the command line is part of the identity")
        #expect(!PendingAction.shutdownSimulator(confirmed).hasSameTarget(as: .shutdownSimulator(now)))
        let outcome = await shutdownCalls(confirmed: confirmed, now: execed, parents: [20: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
    }

    /// An exec into a command that differs only in whitespace is still another program.
    @Test func aProgramChangeThatDiffersOnlyInWhitespaceRefusesTheShutdown() async throws {
        let original = simpleShell(child: 20)
        let confirmed = try #require(try await read(original, parents: [20: 10]))
        var execed = original
        execed[1].command = original[1].command.replacingOccurrences(of: " ", with: "  ")
        #expect(execed[1].command != original[1].command)
        let now = try #require(try await read(execed, parents: [20: 10]))
        #expect(confirmed.usageIdentity != now.usageIdentity, "the command line is compared verbatim")
        let outcome = await shutdownCalls(confirmed: confirmed, now: execed, parents: [20: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
    }

    @Test func aRootWithAnUnreadableStartTimeRefusesTheShutdown() async throws {
        let lines = simpleShell(child: 20).enumerated().map { $0.offset == 0 ? (pid: $0.element.pid, started: "Foo Bar 99 99:99:99 9999", command: $0.element.command) : $0.element }
        let confirmed = try #require(try await read(lines, parents: [20: 10]))
        #expect(!confirmed.usageProvable)
        let outcome = await shutdownCalls(confirmed: confirmed, now: lines, parents: [20: 10])
        #expect(outcome.threw, "even an unchanged, unprovable usage is refused")
        #expect(outcome.calls.isEmpty)
    }

    @Test func aChildWithAnUnreadableStartTimeRefusesTheShutdown() async throws {
        let lines = simpleShell(child: 20, childStarted: "Foo Bar 99 99:99:99 9999")
        let confirmed = try #require(try await read(lines, parents: [20: 10]))
        #expect(!confirmed.usageProvable)
        let outcome = await shutdownCalls(confirmed: confirmed, now: lines, parents: [20: 10])
        #expect(outcome.threw)
        #expect(outcome.calls.isEmpty)
        #expect(SimulatorProvider.plan(selected: confirmed, current: confirmed, poolToolAvailable: true) != .shutdownDevice)
    }

    @Test func anUnchangedSubtreeIncludingCommandsStillAllowsTheShutdown() async throws {
        let lines = simpleShell(child: 20)
        let confirmed = try #require(try await read(lines, parents: [20: 10]))
        #expect(confirmed.usageProvable)
        let outcome = await shutdownCalls(confirmed: confirmed, now: lines, parents: [20: 10])
        #expect(!outcome.threw)
        #expect(outcome.calls == ["/usr/bin/xcrun simctl shutdown \(Self.udid)"])
    }
}
