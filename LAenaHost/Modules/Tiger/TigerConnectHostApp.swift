import SwiftUI

@main
struct TigerConnectHostApp: App {
    @State private var host = HostController()

    var body: some Scene {
        Window("Tiger connect Host", id: "main") {
            HostWindow()
                .environment(host)
                .frame(minWidth: 480, idealWidth: 520, minHeight: 520)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 520, height: 560)

        MenuBarExtra {
            MenuBarContent()
                .environment(host)
        } label: {
            Image(systemName: host.isRunning ? "photo.stack.fill" : "photo.stack")
        }
    }
}

private struct MenuBarContent: View {
    @Environment(HostController.self) private var host
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(host.isRunning ? "공유 중: \(host.rootURL.lastPathComponent)" : "공유 꺼짐")
        Divider()
        Button(host.isEnabled ? "공유 끄기" : "공유 켜기") {
            host.setEnabled(!host.isEnabled)
        }
        Button("창 열기") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Divider()
        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
