import Foundation
import Testing
@testable import DevBarCore

private let psSample = """
    1     1 Sun Nov 29 09:20:11 2026     /sbin/launchd
  836     1 Sun Nov 29 09:21:00 2026     /Users/me/actions-runner-notes/bin/Runner.Listener run --startuptype service
  901     1 Mon Nov 30 15:00:00 2026     /Users/me/actions-runner-notes/bin.2.338.2/Runner.Worker spawnclient 120 123
  841     1 Sun Nov 29 09:21:00 2026     /Users/me/actions-runner-atlas/bin/Runner.Listener run --startuptype service
 5759     1 Mon Nov 30 15:31:42 2026     /usr/bin/xcodebuild -project /x/Notes.xcodeproj -scheme Notes -destination id=1 test
 5800     1 Mon Nov  2 09:01:02 2026     /usr/bin/xcodebuild -workspace /y/Atlas.xcworkspace build
 6000     1 Mon Nov 30 15:40:00 2026     node /Users/me/Developer/site/node_modules/.bin/vite
 6001     1 Mon Nov 30 15:40:00 2026     node /Users/me/.claude/mcp/server.js
"""

@Suite struct ProcessSnapshotTests {
    @Test func parsesPidStartAndCommand() throws {
        let snapshot = ProcessSnapshot.parse(psSample)
        let build = try #require(snapshot.processes[5759])
        #expect(build.startedRaw == "Mon Nov 30 15:31:42 2026")
        #expect(build.command.hasPrefix("/usr/bin/xcodebuild -project"))
        #expect(snapshot.processes[5800]?.startedRaw == "Mon Nov 2 09:01:02 2026")
        #expect(build.startedAt != nil)
    }

    @Test func aliveRequiresMatchingStartTime() {
        let snapshot = ProcessSnapshot.parse(psSample)
        #expect(snapshot.isAlive(5759, startedRaw: "Mon Nov 30 15:31:42 2026"))
        #expect(snapshot.isAlive(5800, startedRaw: "Mon Nov  2 09:01:02 2026"))
        #expect(!snapshot.isAlive(5759, startedRaw: "Tue Nov 31 10:00:00 2026"), "reused pid")
        #expect(!snapshot.isAlive(4242))
    }
}

@Suite struct SimulatorTests {
    @Test func parsesBootedDevicesAndRuntime() throws {
        let json = """
        {"devices":{
          "com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
            {"udid":"B","name":"Pool iPhone A","state":"Booted"},
            {"udid":"C","name":"Off","state":"Shutdown"}],
          "com.apple.CoreSimulator.SimRuntime.tvOS-27-2":[
            {"udid":"A","name":"Apple TV","state":"Booted"}]}}
        """
        let sims = try SimulatorProvider.parseBooted(Data(json.utf8))
        #expect(sims.map(\.name) == ["Apple TV", "Pool iPhone A"])
        #expect(sims[0].runtime == "tvOS 27.2")
        #expect(sims[1].isPool)
        #expect(!sims[0].isPool)
    }

    @Test func claimValidOnlyWhileUnexpiredAndOwnerAlive() {
        let snapshot = ProcessSnapshot.parse(psSample)
        let now = Date(timeIntervalSince1970: 1_000)
        func claim(pid: Int32, start: String, expires: Double) -> Data {
            Data(#"{"pid":\#(pid),"start":"\#(start)","expires":\#(expires),"since":"x","note":"acquire iphone"}"#.utf8)
        }
        #expect(SimulatorProvider.parseClaim(claim(pid: 5759, start: "Mon Nov 30 15:31:42 2026", expires: 2_000), now: now, processes: snapshot)?.note == "acquire iphone")
        #expect(SimulatorProvider.parseClaim(claim(pid: 5759, start: "Mon Nov 30 15:31:42 2026", expires: 500), now: now, processes: snapshot) == nil, "expired")
        #expect(SimulatorProvider.parseClaim(claim(pid: 4242, start: "x", expires: 2_000), now: now, processes: snapshot) == nil, "owner gone")
        #expect(SimulatorProvider.parseClaim(claim(pid: 0, start: "", expires: 2_000), now: now, processes: snapshot) != nil, "kept by user")
    }
}

@Suite struct SimulatorUsageTests {
    @Test func detectsProcessTargetingDeviceButIgnoresSimulatorInternals() {
        let ps = """
          10     1 Mon Nov 30 15:00:00 2026     /usr/bin/xcodebuild test-without-building -scheme Core -destination platform=iOS Simulator,id=ABCD-1234
          11     1 Mon Nov 30 15:00:00 2026     launchd_sim /Users/me/Library/Developer/CoreSimulator/Devices/EFGH-5678/data/var/run/launchd_bootstrap.plist
        """
        let snapshot = ProcessSnapshot.parse(ps)
        #expect(SimulatorProvider.user(of: "ABCD-1234", processes: snapshot) == "xcodebuild · Core · test-without-building")
        #expect(SimulatorProvider.user(of: "EFGH-5678", processes: snapshot) == nil)
    }
}

@Suite struct RunnerTests {
    @Test func parsesConfigWithByteOrderMark() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(#"{"agentName":"notes-mac","gitHubUrl":"https://github.com/me/Notes"}"#.utf8))
        let config = try #require(RunnerProvider.parseConfig(data))
        #expect(config.name == "notes-mac")
        #expect(config.url.flatMap(GitHubProvider.repositoryName(from:)) == "me/Notes")
    }

    @Test func statesFollowListenerAndWorker() {
        let snapshot = ProcessSnapshot.parse(psSample)
        #expect(RunnerProvider.state(for: "/Users/me/actions-runner-notes", processes: snapshot) == .busy)
        #expect(RunnerProvider.state(for: "/Users/me/actions-runner-atlas", processes: snapshot) == .idle)
        #expect(RunnerProvider.state(for: "/Users/me/actions-runner", processes: snapshot) == .offline, "prefix of another runner folder")
    }
}

@Suite struct BuildQueueTests {
    @Test func firstSlotsBuildAndRestWaitInOrder() {
        let snapshot = ProcessSnapshot.parse(psSample)
        let tickets = [
            (name: "000000000012", content: "6000 Mon Nov 30 15:40:00 2026\n"),
            (name: "000000000010", content: "5759 Mon Nov 30 15:31:42 2026\n"),
            (name: "000000000009", content: "4242 Mon Nov 30 10:00:00 2026\n"), // dead
            (name: "000000000011", content: "5800 Mon Nov  2 09:01:02 2026\n")
        ]
        let queue = BuildQueueProvider.build(tickets: tickets, processes: snapshot, slots: 1)
        #expect(queue.map(\.pid) == [5759, 5800, 6000])
        #expect(queue.map(\.phase) == [.building, .waiting(position: 1), .waiting(position: 2)])
        #expect(queue[0].summary == "xcodebuild · Notes · test")
        #expect(queue[1].summary == "xcodebuild · Atlas · build")
    }
}

@Suite struct GitHubTests {
    @Test func keepsOnlyUnfinishedRuns() throws {
        let json = """
        {"workflow_runs":[
          {"id":1,"name":"CI","display_title":"Fix","head_branch":"main","status":"in_progress","html_url":"https://github.com/a/b/actions/runs/1","run_started_at":"2026-11-30T14:00:00Z"},
          {"id":2,"name":"CI","display_title":"Next","head_branch":"feat","status":"queued","html_url":null,"created_at":"2026-11-30T14:05:00Z"},
          {"id":3,"name":"CI","display_title":"Old","head_branch":"main","status":"completed"}]}
        """
        let runs = try GitHubProvider.parseRuns(Data(json.utf8), repository: "a/b")
        #expect(runs.map(\.id) == [1, 2])
        #expect(runs.map(\.phase) == [.running, .waiting])
        #expect(runs[0].startedAt != nil)
    }

    @Test func filtersRepositoriesByRecentPush() throws {
        let json = """
        [{"full_name":"a/new","pushed_at":"2026-11-29T10:00:00Z","archived":false},
         {"full_name":"a/archived","pushed_at":"2026-11-29T10:00:00Z","archived":true},
         {"full_name":"a/old","pushed_at":"2026-01-01T10:00:00Z","archived":false}]
        """
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-30T10:00:00Z"))
        #expect(try GitHubProvider.parseRepositories(Data(json.utf8), now: now) == ["a/new"])
    }
}

@Suite struct DevServerTests {
    @Test func parsesListenersAndFiltersDeveloperProcesses() {
        let lsof = "p6000\ncnode\nf20\nn127.0.0.1:5173\nf21\nn[::1]:5173\nf22\nn*:24678\np6001\ncnode\nf3\nn127.0.0.1:9000\np645\ncControlCe\nf6\nn*:7000\n"
        let snapshot = ProcessSnapshot.parse(psSample)
        let listeners = DevServerProvider.parseListeners(lsof)
        #expect(listeners.count == 4, "same port on IPv4 and IPv6 counts once")
        let developer = listeners.filter { DevServerProvider.isDeveloperProcess($0, processes: snapshot) }
        #expect(Set(developer.map(\.pid)) == [6000], "Claude-internal node and system services are hidden")
        let servers = DevServerProvider.group(developer, processes: snapshot, directories: [6000: "/Users/me/Developer/site"])
        #expect(servers.count == 1)
        #expect(servers[0].ports == [5173, 24678])
        #expect(servers[0].project == "site")
        #expect(servers[0].startedRaw == "Mon Nov 30 15:40:00 2026")
    }
}

@Suite struct DevServerStopTests {
    private func spawnSleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    @Test func stopsTheSameProcess() async throws {
        let sleeper = try spawnSleeper()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let snapshot = try await ProcessSnapshot.capture()
        let started = try #require(snapshot.processes[sleeper.processIdentifier]?.startedRaw)
        let server = DevServer(pid: sleeper.processIdentifier, processName: "sleep", ports: [1], project: nil, commandLine: "sleep 30", startedRaw: started)
        try await DevServerProvider.stop(server)
        sleeper.waitUntilExit()
        #expect(sleeper.terminationReason == .uncaughtSignal)
    }

    @Test func refusesWhenPidBelongsToAnotherProcess() async throws {
        let sleeper = try spawnSleeper()
        defer { sleeper.terminate() }
        let server = DevServer(pid: sleeper.processIdentifier, processName: "sleep", ports: [1], project: nil, commandLine: "sleep 30", startedRaw: "Mon Jan 1 00:00:00 2001")
        await #expect(throws: ActionRefusal.self) { try await DevServerProvider.stop(server) }
        #expect(sleeper.isRunning)
    }

    @Test func compactsExecutablePath() {
        #expect(DevServerProvider.compactCommand("/opt/bin/python3 -m http.server 8000") == "python3 -m http.server 8000")
        #expect(DevServerProvider.compactCommand("node server.js") == "node server.js")
    }
}
