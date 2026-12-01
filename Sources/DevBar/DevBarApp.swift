import DevBarCore
import SwiftUI

@main
struct DevBarApp: App {
    @State private var store: DashboardStore

    init() {
        let store = DashboardStore()
        _store = State(initialValue: store)
        if SmokeTest.isRequested {
            SmokeTest.run(store: store)
            return
        }
        #if DEBUG
        if let folder = PreviewRenderer.outputFolder {
            PreviewRenderer.run(store: store, into: folder)
            return
        }
        #endif
        store.start()
    }

    var body: some Scene {
        MenuBarExtra {
            DashboardView(store: store)
        } label: {
            MenuBarLabel(count: store.activityCount)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabel: View {
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "hammer")
            if count > 0 {
                Text(count, format: .number)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("DevBar"))
        .accessibilityValue(count > 0 ? Text("\(count) aktive CI-Vorgänge") : Text("Keine aktiven CI-Vorgänge"))
    }
}
