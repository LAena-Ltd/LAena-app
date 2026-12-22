import SwiftUI

/// 허브 + 각 모듈을 담는 최상위 화면.
/// iPad에서는 위쪽 탭 막대(사이드바로 펼칠 수 있음), iPhone에서는 아래쪽 탭 막대로 보입니다.
struct LAenaRootView: View {
    @Environment(LAenaRouter.self) private var router
    @Environment(AIChatStore.self) private var chats
    @Environment(DiscordAltClient.self) private var discordAlt
    @Environment(GalleryLock.self) private var galleryLock
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LAenaChangelog.seenKey) private var seenVersion = ""
    @State private var showWhatsNew = false

    var body: some View {
        // AI는 별도의 대화 목록을 사용한다. 다른 탭의 상태는 유지하고 외부 사이드바만 감춘다.
        ZStack {
            modules
                .opacity(router.tab == .ai ? 0 : 1)
                .allowsHitTesting(router.tab != .ai)
                .accessibilityHidden(router.tab == .ai)
            if router.tab == .ai { AIChatRoot() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                _ = chats.checkContact()
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
            }
        }
        .onChange(of: discordAlt.requestedChannel) { _, id in
            // 디스코드 알림을 누르면 Discord Alt 탭으로
            if id != nil { router.tab = .discordAlt }
        }
        .onChange(of: router.tab) { old, _ in
            // 갤러리에서 다른 탭으로 옮기면 다시 잠금 (설정에서 끌 수 있음)
            if old == .gallery, galleryLock.lockOnLeave { galleryLock.lock() }
        }
        .onChange(of: scenePhase) { _, phase in
            // 홈으로 나가거나 화면이 꺼지면 갤러리 잠금
            if phase == .background { galleryLock.lock() }
        }
        .onAppear {
            if LAenaChangelog.shouldShow(seen: seenVersion) { showWhatsNew = true }
        }
        .sheet(isPresented: $showWhatsNew, onDismiss: {
            seenVersion = LAenaChangelog.currentVersion
        }) {
            LAenaWhatsNewView(asSheet: true)
        }
    }

    @ViewBuilder private var modules: some View {
        @Bindable var router = router

        TabView(selection: $router.tab) {
            Tab("홈", systemImage: "house", value: LAenaTab.home) {
                LAenaHomeView()
            }

            Tab(LAenaModule.padDesk.name, systemImage: LAenaModule.padDesk.symbol, value: LAenaTab.padDesk) {
                PadDeskHomeView()
            }

            Tab(LAenaModule.tiger.name, systemImage: LAenaModule.tiger.symbol, value: LAenaTab.tiger) {
                TigerRootView()
            }

            Tab(LAenaModule.discordAlt.name, systemImage: LAenaModule.discordAlt.symbol, value: LAenaTab.discordAlt) {
                DiscordAltRootView()
            }
            .badge(discordAlt.totalMentions)

            Tab(LAenaModule.gallery.name, systemImage: LAenaModule.gallery.symbol, value: LAenaTab.gallery) {
                GalleryRootView()
                    .galleryLockCover()
            }

            Tab(LAenaModule.ai.name, systemImage: LAenaModule.ai.symbol, value: LAenaTab.ai) {
                Color.clear
            }

            Tab(LAenaModule.python.name, systemImage: LAenaModule.python.symbol, value: LAenaTab.python) {
                PythonRootView()
            }

            Tab("설정", systemImage: "gearshape", value: LAenaTab.settings) {
                LAenaSettingsView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarHeader {
            LAenaLockup(height: 24)
                .padding(.vertical, 6)
        }
    }
}
