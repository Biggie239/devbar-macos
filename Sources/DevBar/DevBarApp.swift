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
                .sizesMenuBarWindow()
        } label: {
            MenuBarLabel(status: store.menuBarStatus)
        }
        .menuBarExtraStyle(.window)
    }
}
