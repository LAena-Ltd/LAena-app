import SwiftUI

/// 허브 + 각 모듈을 담는 최상위 화면.
/// iPad에서는 위쪽 탭 막대(사이드바로 펼칠 수 있음), iPhone에서는 아래쪽 탭 막대로 보입니다.
struct LAenaRootView: View {
    @Environment(LAenaRouter.self) private var router
    @Environment(DiscordAltClient.self) private var discordAlt
    @AppStorage(LAenaChangelog.seenKey) private var seenVersion = ""
    @State private var showWhatsNew = false

    var body: some View {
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
        .onChange(of: discordAlt.requestedChannel) { _, id in
            // 디스코드 알림을 누르면 Discord Alt 탭으로
            if id != nil { router.tab = .discordAlt }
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
}
