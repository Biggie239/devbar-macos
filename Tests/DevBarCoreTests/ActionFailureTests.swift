import Foundation
import Testing
@testable import DevBarCore

private let sim = Simulator(udid: "U1", name: "iPhone 17", runtime: "iOS 27.0", isPool: false)
private let poolSim = Simulator(udid: "U2", name: "Pool iPhone", runtime: "iOS 27.0", isPool: true)
private let server = DevServer(pid: 700, processName: "node", ports: [5173], project: "site", commandLine: "node vite", startedRaw: "Mon Nov 30 15:00:00 2026")
private let run = WorkflowRun(
    id: 1, repository: "example/app", workflow: "CI", title: "Fix", branch: "main",
    phase: .running, rawStatus: "in_progress", url: nil, startedAt: nil
)

@Suite struct ActionFailureTests {
    @Test func ownSentencesStayVerbatim() {
        let refusal = ActionRefusal("Der Server läuft nicht mehr.")
        let failure = ActionFailure.make(for: refusal, action: .stopServer(server))
        #expect(failure.text == "Der Server läuft nicht mehr.")
        #expect(failure.detail == nil)
    }

    @Test func toolFailureBecomesASentenceAndKeepsRawTextAside() {
        let raw = "Unable to shutdown device in current state: /var/example/CoreSimulator"
        let failure = ActionFailure.make(for: CommandError.failed(command: "simctl", status: 164, message: raw), action: .shutdownSimulator(sim))
        #expect(failure.text == "Der Simulator ließ sich nicht beenden.")
        #expect(!failure.text.contains("/var/"))
        #expect(failure.detail == raw)
    }

    @Test func poolDeviceFailureSaysRelease() {
        let failure = ActionFailure.make(for: CommandError.failed(command: "sim-pool", status: 1, message: "boom"), action: .shutdownSimulator(poolSim))
        #expect(failure.text == "Der Simulator ließ sich nicht freigeben.")
    }

    @Test func killFailureDoesNotShowStrerror() {
        let failure = ActionFailure.make(for: CommandError.failed(command: "kill", status: 1, message: "Operation not permitted"), action: .stopServer(server))
        #expect(failure.text == "Der Server ließ sich nicht stoppen.")
        #expect(failure.detail == "Operation not permitted")
    }

    @Test func cancelFailuresUseGitHubClassification() {
        let signedOut = CommandError.failed(command: "gh", status: 4, message: "To get started with GitHub CLI, please run: gh auth login")
        #expect(ActionFailure.make(for: signedOut, action: .cancelRun(run)).text == ErrorClassifier.text(for: .notSignedIn, source: .gitHub))

        let limited = CommandError.failed(command: "gh", status: 1, message: "gh: API rate limit exceeded (HTTP 403)")
        #expect(ActionFailure.make(for: limited, action: .cancelRun(run)).text == ErrorClassifier.text(for: .rateLimited, source: .gitHub))

        let other = CommandError.failed(command: "gh", status: 1, message: "HTTP 409: Cannot cancel a workflow run that is completed. (https://api.github.com/repos/example/app/actions/runs/1/cancel)")
        let failure = ActionFailure.make(for: other, action: .cancelRun(run))
        #expect(failure.text == "Der Lauf ließ sich nicht abbrechen.")
        #expect(!failure.text.contains("api.github.com"))
    }

    @Test func missingToolAndTimeoutAreNamedWithoutPaths() {
        let missing = ActionFailure.make(for: CommandError.notFound("/opt/homebrew/bin/gh"), action: .cancelRun(run))
        #expect(missing.text == "gh wurde nicht gefunden.")
        let timeout = ActionFailure.make(for: CommandError.timedOut("/usr/bin/xcrun simctl shutdown U1"), action: .shutdownSimulator(sim))
        #expect(timeout.text == "Simulator antwortet nicht")
        #expect(!timeout.text.contains("/usr/bin"))
    }

    @Test func foreignErrorsNeverShowRawText() {
        struct Odd: LocalizedError { var errorDescription: String? { "CFNetwork internal 0xdeadbeef /private/var/x" } }
        let failure = ActionFailure.make(for: Odd(), action: .stopServer(server))
        #expect(failure.text == "Der Server ließ sich nicht stoppen.")
        #expect(failure.detail?.contains("0xdeadbeef") == true)
    }

    @Test func emptyOwnMessageIsNotShownAsEmptySentence() {
        let failure = ActionFailure.make(for: ActionRefusal(""), action: .stopServer(server))
        #expect(!failure.text.isEmpty)
    }

    /// A tool that exits with status 0 and a message is a tool failure, not one of our sentences:
    /// the old `status: 0` convention is gone, so its raw text stays out of the panel.
    @Test func toolMessageWithStatusZeroIsNotAnOwnSentence() {
        let failure = ActionFailure.make(for: CommandError.failed(command: "kill", status: 0, message: "raw tool text"), action: .stopServer(server))
        #expect(failure.text == "Der Server ließ sich nicht stoppen.")
        #expect(failure.detail == "raw tool text")
    }
}
