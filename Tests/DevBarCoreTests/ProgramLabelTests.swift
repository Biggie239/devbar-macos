import Foundation
import Testing
@testable import DevBarCore

/// Real (empty) files so the existence check for absolute script paths passes through the public
/// entry points too (`SimulatorProvider.user`, `BuildQueueProvider.build`).
private enum Scripts {
    static let directory: String = {
        let path = NSTemporaryDirectory() + "devbar-program-label-\(ProcessInfo.processInfo.processIdentifier)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        for name in ["xcodebuild", "run-tests.sh", "run-example.sh"] {
            FileManager.default.createFile(atPath: "\(path)/\(name)", contents: Data())
        }
        return path
    }()
}

@Suite struct ProgramLabelTests {
    private static var ps: String {
        let dir = Scripts.directory
        return """
            1     0 Sun Nov 29 09:20:11 2026     /sbin/launchd
          100     1 Mon Nov 30 15:00:00 2026     -zsh
          101   100 Mon Nov 30 15:00:01 2026     claude --resume
          200     1 Mon Nov 30 15:00:00 2026     /bin/zsh -l
          201   200 Mon Nov 30 15:00:01 2026     /usr/bin/env FOO=1
          202   201 Mon Nov 30 15:00:02 2026     /usr/local/bin/codex exec
          300     1 Mon Nov 30 15:00:00 2026     /bin/zsh
          400     1 Mon Nov 30 15:00:00 2026     /bin/bash \(dir)/xcodebuild -scheme AppCore build
          401   400 Mon Nov 30 15:00:01 2026     sleep 2
          500     1 Mon Nov 30 15:00:00 2026     /bin/bash \(dir)/run-tests.sh ABCD-1
          501   500 Mon Nov 30 15:00:01 2026     /usr/bin/xcodebuild test -scheme AppCore -destination id=ABCD-1
          600     1 Mon Nov 30 15:00:00 2026     /usr/bin/env EXAMPLE_FLAG=1 nohup caffeinate -t 60 -i /usr/bin/xcodebuild -scheme AppCore test -destination id=ABCD-2
          700     1 Mon Nov 30 15:00:00 2026     /bin/zsh -c codex exec --model x ABCD-3
          800     1 Mon Nov 30 15:00:00 2026     node /usr/local/bin/codex --flag ABCD-4
          900     1 Mon Nov 30 15:00:00 2026     /bin/sh \(dir)/run-example.sh ABCD-5
        """
    }

    private var snapshot: ProcessSnapshot { ProcessSnapshot.parse(Self.ps) }

    private func summary(_ pid: Int32) -> String {
        ProgramLabel.summary(of: snapshot.processes[pid]!, in: snapshot)
    }

    @Test func psKeepsTheParentPid() {
        #expect(snapshot.processes[101]?.ppid == 100)
        #expect(snapshot.processes[202]?.ppid == 201)
        #expect(snapshot.processes[101]?.command == "claude --resume")
    }

    @Test func loginShellResolvesToItsKnownAgentChild() {
        #expect(summary(100) == "Claude Code")
    }

    @Test func descendantSearchLooksThroughLaunchers() {
        #expect(summary(200) == "Codex", "zsh → env → codex")
    }

    @Test func shellWithNothingBetterShowsItsOwnName() {
        #expect(summary(300) == "zsh")
        let login = ProcessSnapshot.parse("  50     1 Mon Nov 30 15:00:00 2026     -zsh")
        #expect(ProgramLabel.summary(of: login.processes[50]!, in: login) == "zsh", "no login dash")
    }

    @Test func commandLineBeatsHelperProcessesOfAScript() {
        #expect(summary(400) == "xcodebuild · AppCore · build", "not the sleep the gate waits with")
    }

    @Test func launcherChainsSkipOptionsAssignmentsAndNumbers() {
        #expect(summary(600) == "xcodebuild · AppCore · test")
        #expect(summary(700) == "Codex")
    }

    @Test func knownAgentsAreNamedAlsoBehindARuntime() {
        #expect(summary(800) == "Codex")
        #expect(ProgramLabel.describe(command: "/Users/me/.local/bin/claude --flag") == "Claude Code")
        #expect(ProgramLabel.describe(command: "/opt/tools/gemini") == "Gemini CLI")
        #expect(ProgramLabel.describe(command: "/usr/bin/example-tool run") == "example-tool")
    }

    @Test func aScriptNamesItselfWhenItIsTheOnlyHint() {
        #expect(summary(900) == "run-example.sh")
    }

    @Test func deviceUserPrefersTheRealProgramOverAnOlderShell() {
        #expect(SimulatorProvider.user(of: "ABCD-1", processes: snapshot) == "xcodebuild · AppCore · test")
        #expect(SimulatorProvider.user(of: "ABCD-2", processes: snapshot) == "xcodebuild · AppCore · test")
        #expect(SimulatorProvider.user(of: "ABCD-3", processes: snapshot) == "Codex", "zsh -c codex …")
        #expect(SimulatorProvider.user(of: "ABCD-5", processes: snapshot) == "run-example.sh", "never plain sh")
    }

    @Test func buildQueueNamesTheRequestingProgramNotTheShell() {
        let tickets = [
            (name: "1", content: "400 Mon Nov 30 15:00:00 2026\n"),
            (name: "2", content: "100 Mon Nov 30 15:00:00 2026\n")
        ]
        let queue = BuildQueueProvider.build(tickets: tickets, processes: snapshot, slots: 2)
        #expect(queue.map(\.summary) == ["xcodebuild · AppCore · build", "Claude Code"])
    }
}

/// Each evidenced launcher form, and the ambiguous ones.
@Suite struct ProgramLabelFormTests {
    private func label(_ command: String, children: [String] = [], exists: @escaping (String) -> Bool = { _ in true }) -> String {
        var lines = ["  10     1 Mon Nov 30 15:00:00 2026     \(command)"]
        for (offset, child) in children.enumerated() {
            lines.append("  \(11 + offset)    10 Mon Nov 30 15:00:01 2026     \(child)")
        }
        let snapshot = ProcessSnapshot.parse(lines.joined(separator: "\n"))
        return ProgramLabel.summary(of: snapshot.processes[10]!, in: snapshot, exists: exists)
    }

    private let build = "/usr/bin/xcodebuild -scheme AppCore build"
    private let built = "xcodebuild · AppCore · build"

    @Test func envWithOptionsAndAssignments() {
        #expect(label("/usr/bin/env -i A=1 -u OLD B=2 \(build)") == built, "-u takes the next word as its value")
        #expect(label("/usr/bin/env -- A=1 \(build)") == built)
    }

    @Test func nohupAndCaffeinateFlags() {
        #expect(label("nohup \(build)") == built)
        #expect(label("caffeinate -dimsu -t 3600 -w 123 \(build)") == built, "-t and -w take values")
        #expect(label("caffeinate -i") == "caffeinate", "no utility: the launcher itself")
    }

    @Test func sudoUserOptionValueIsNotTheProgram() {
        #expect(label("sudo -u builduser \(build)") == built)
        #expect(label("sudo -n -E -g staff -u builduser A=1 \(build)") == built)
        #expect(label("sudo -u builduser") == "sudo")
    }

    @Test func timeoutAndNiceSkipTheirWords() {
        #expect(label("timeout -s KILL 30 \(build)") == built)
        #expect(label("nice -n 10 \(build)") == built)
    }

    @Test func shellDashCWithASimpleLeadingCommand() {
        #expect(label("/bin/sh -c \(build)") == built)
        #expect(label("/bin/zsh -lc claude --resume") == "Claude Code")
        #expect(label("/bin/zsh -c env A=1 codex exec") == "Codex", "launcher inside the command text")
    }

    @Test func ambiguousShellTextUsesAPlausibleChild() {
        #expect(label("/bin/zsh -c cd /tmp/x && make", children: ["claude"]) == "Claude Code")
        #expect(label("/bin/zsh -c claude --flag \"quoted value\"", children: ["codex exec"]) == "Codex")
        #expect(label("/bin/zsh -c export A=1; claude", children: ["claude"]) == "Claude Code")
    }

    @Test func ambiguousShellTextWithoutChildShowsTheLauncher() {
        #expect(label("/bin/zsh -c cd /tmp/x && claude") == "zsh", "never the word cd")
        #expect(label("/bin/bash -c claude | tee out.log") == "bash")
        #expect(label("/bin/zsh -c claude --flag \"quoted value\"") == "zsh")
    }

    @Test func pathWithSpacesIsAmbiguousNotAWord() {
        let command = "/bin/bash /Users/me/My Scripts/run.sh"
        #expect(label(command, exists: { _ in false }) == "bash", "/Users/me/My does not exist")
        #expect(label(command, children: ["claude"], exists: { _ in false }) == "Claude Code")
        #expect(label("/bin/bash /Users/me/tools/run.sh", exists: { $0 == "/Users/me/tools/run.sh" }) == "run.sh")
    }

    @Test func parentLinkFromAProcessThatStartedLaterIsNotUsed() {
        // pid 10 was reused after 11's real parent ended: it started after its "child".
        let ps = """
          10     1 Mon Nov 30 15:00:09 2026     -zsh
          11    10 Mon Nov 30 15:00:01 2026     claude --resume
        """
        let snapshot = ProcessSnapshot.parse(ps)
        #expect(ProgramLabel.summary(of: snapshot.processes[10]!, in: snapshot) == "zsh")
        let sane = ProcessSnapshot.parse(ps.replacingOccurrences(of: "15:00:09", with: "15:00:00"))
        #expect(ProgramLabel.summary(of: sane.processes[10]!, in: sane) == "Claude Code")
    }

    @Test func unparseableStartTimesAreNotTrusted() {
        let ps = """
          10     1 Foo Bar 99 99:99:99 9999     -zsh
          11    10 Mon Nov 30 15:00:01 2026     claude --resume
        """
        let snapshot = ProcessSnapshot.parse(ps)
        #expect(ProgramLabel.summary(of: snapshot.processes[10]!, in: snapshot) == "zsh")
    }

    // MARK: - End of options must not skip required words

    @Test func endOfOptionsKeepsRequiredPositionalWords() {
        #expect(label("timeout -- 5 \(build)") == built, "the duration after -- is not the program")
        #expect(label("timeout 5 \(build)") == built)
        #expect(label("timeout -s KILL 5 \(build)") == built)
        #expect(label("timeout -s KILL -- 5 \(build)") == built)
        #expect(label("timeout -k 2 -s KILL 5 \(build)") == built)
    }

    @Test func endOfOptionsWithoutRequiredWords() {
        #expect(label("nice -n 5 \(build)") == built)
        #expect(label("nice -- \(build)") == built)
        #expect(label("nice -n 5 -- \(build)") == built)
        #expect(label("env -- \(build)") == built)
        #expect(label("env -i -- A=1 \(build)") == built)
        #expect(label("nohup -- \(build)") == built)
        #expect(label("sudo -u builduser -- \(build)") == built)
    }

    @Test func optionLikeWordAfterEndOfOptionsIsNotSkipped() {
        // After `--` a word starting with a dash is an argument, not an option.
        #expect(label("timeout -- 5 -weird-tool") == "timeout", "not a program word, so the launcher is named")
        #expect(label("timeout 5 --") == "timeout", "nothing follows: the launcher itself")
    }
}
