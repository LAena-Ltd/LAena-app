import SwiftUI
import AppKit

/// LAena Host: PadDesk(원격 화면)와 Tiger(사진 공유) 호스트를 합친 Mac 메뉴 막대 앱
@main
struct LAenaHostApp: App {
    @NSApplicationDelegateAdaptor(LAenaHostAppDelegate.self) private var appDelegate

    var body: some Scene {
        // 실행하면 상태 창이 바로 뜸 (Dock 아이콘도 표시) → 켜졌는지 한눈에 확인
        Window("LAena Host", id: "main") {
            LAenaHostWindow(server: appDelegate.server)
                .environment(appDelegate.photos)
                .environment(appDelegate.captions)
                .frame(minWidth: 720, minHeight: 560)
        }
        .defaultSize(width: 860, height: 660)

        MenuBarExtra {
            LAenaHostMenu(server: appDelegate.server)
                .environment(appDelegate.photos)
                .environment(appDelegate.captions)
        } label: {
            MenuBarIcon(server: appDelegate.server)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var server: HostServer

    var body: some View {
        // 독수리 마크 (템플릿). iPad가 연결돼 있으면 오른쪽 아래에 점
        Image(server.connectedDevice == nil ? "MenuBarIcon" : "MenuBarIconActive")
            .renderingMode(.template)
    }
}

@MainActor
final class LAenaHostAppDelegate: NSObject, NSApplicationDelegate {
    /// PadDesk: 화면 전송 + 입력
    let server = HostServer()
    /// Tiger: 사진 폴더 공유
    let photos = TigerHostController()
    /// Caption: 이미지 분석 (조이캡션 모델은 요청이 올 때만 켬)
    let captions = CaptionHostController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 이미 실행 중인 LAena Host가 있을 때:
        //  - 응용 프로그램 폴더의 정식 앱이면 이전 것을 종료하고 이어받음 (iPad 목록에 Mac이 2개 뜨는 문제 방지)
        //  - Xcode 빌드 등 다른 위치에서 실행된 앱이면 기존 연결을 끊지 않도록 스스로 종료
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me.processIdentifier }
        let isInstalledCopy = Bundle.main.bundlePath.hasPrefix("/Applications/")
        if !others.isEmpty && !isInstalledCopy {
            NSLog("LAena Host: 다른 인스턴스가 실행 중이라 이 빌드는 종료합니다")
            NSApp.terminate(nil)
            return
        }
        others.forEach { $0.terminate() }

        Task { @MainActor in
            if !others.isEmpty {
                // 이전 앱이 포트를 놓을 때까지 잠시 대기, 안 꺼지면 강제 종료
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            self.server.start()
            self.photos.startIfEnabled()
            self.captions.watchRemote(self.server)
            self.captions.startIfEnabled()
        }

        // 첫 실행 때만 권한 요청 창을 자동으로 띄움 (이후엔 창에서 상태 확인)
        let key = "didRequestPermissions"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            if !Permissions.screenRecording { _ = CGRequestScreenCaptureAccess() }
            if !Permissions.accessibility { Permissions.requestAccessibility() }
        }
    }

    /// 창을 닫아도 앱은 계속 실행 (메뉴 막대 아이콘으로 접근)
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.shutdown()
        photos.stop()
        captions.shutdown()
    }
}
