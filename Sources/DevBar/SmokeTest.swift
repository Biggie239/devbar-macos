import Foundation

/// `DevBar --smoke-test`: runs the local and the GitHub refresh at the same time, as the app does,
/// three rounds (later rounds see state from earlier ones), prints a short summary, and exits 0. Available in release builds on purpose: some
/// failures only appear with optimizations (a task group crash in the concurrency runtime did),
/// and `swift test` runs debug builds only. Exits 1 if any section did not load or reports an error
/// (offline, `gh` signed out, rate limit), because then the guarded code may not have run.
/// Used by `scripts/smoke-release.sh`.
@MainActor
enum SmokeTest {
    static var isRequested: Bool { CommandLine.arguments.contains("--smoke-test") }

    static func run(store: DashboardStore) {
        Task { @MainActor in
            for _ in 1...3 {
                async let local: Void = store.refreshLocal()
                async let gitHub: Void = store.refreshGitHub()
                _ = await (local, gitHub)
            }
            // Every section must have loaded without error; otherwise the GitHub task group (the
            // code this test guards) may never have run, and "ok" would mean nothing.
            let sections: [(String, Date?, String?)] = [
                ("simulators", store.simulators.updatedAt, store.simulators.error),
                ("GitHub runs", store.runs.updatedAt, store.runs.error),
                ("runners", store.runners.updatedAt, store.runners.error),
                ("build queue", store.buildQueue.updatedAt, store.buildQueue.error),
                ("dev servers", store.devServers.updatedAt, store.devServers.error)
            ]
            let failed = sections.filter { $0.1 == nil || $0.2 != nil }
            if !failed.isEmpty {
                for (name, _, error) in failed { print("smoke-test failed: \(name): \(error ?? "not loaded")") }
                exit(1)
            }
            print("smoke-test ok: \(store.simulators.items.count) simulators, \(store.runs.items.count) runs, \(store.runners.items.count) runners, \(store.devServers.items.count) servers")
            exit(0)
        }
    }
}
