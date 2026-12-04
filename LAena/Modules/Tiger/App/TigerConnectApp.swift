import SwiftUI

@main
struct TigerConnectApp: App {
    @State private var browser = HostBrowser()
    @State private var savedStore = SavedStore()
    @State private var saver = SaveCoordinator()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(browser)
                .environment(savedStore)
                .environment(saver)
        }
    }
}
