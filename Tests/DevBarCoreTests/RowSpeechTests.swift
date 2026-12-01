import Testing
@testable import DevBarCore

@Suite struct RowSpeechTests {
    @Test func plainRowNamesAreaNameStatusAndState() {
        #expect(RowSpeech.label(area: "Simulatoren", name: "iPhone 17", status: "ruhig", state: "iOS 27.0") == "Simulatoren: iPhone 17, ruhig, iOS 27.0")
    }

    @Test func statusAlreadyInTheStateIsSaidOnce() {
        #expect(RowSpeech.label(area: "CI", name: "app · CI", status: "läuft", state: "läuft · seit 4 min") == "CI: app · CI, läuft · seit 4 min")
        #expect(RowSpeech.label(area: "Builds", name: "xcodebuild", status: "wartet", state: "wartet · Platz 1") == "Builds: xcodebuild, wartet · Platz 1")
        #expect(RowSpeech.label(area: "CI", name: "build-mac-2", status: "bereit", state: "bereit") == "CI: build-mac-2, bereit")
    }

    @Test func aStatusThatMerelyStartsTheSameLettersIsNotDropped() {
        #expect(RowSpeech.label(area: "CI", name: "x", status: "wart", state: "wartet") == "CI: x, wart, wartet")
    }

    @Test func emptyStateLeavesNoDanglingComma() {
        let text = RowSpeech.label(area: "Server", name: "node", status: "läuft", state: "  ")
        #expect(text == "Server: node, läuft")
    }

    @Test func stateEqualToTheNameIsNotRepeated() {
        #expect(RowSpeech.label(area: "Server", name: "node", status: "läuft", state: "node") == "Server: node, läuft")
    }

    @Test func detailPairIsOnePhrase() {
        #expect(RowSpeech.pair(label: "System", value: "iOS 27.0") == "System: iOS 27.0")
    }
}
