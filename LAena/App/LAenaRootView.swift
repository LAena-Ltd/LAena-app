import SwiftUI

/// 허브 + 각 모듈을 담는 최상위 화면.
/// iPad에서는 위쪽 탭 막대(사이드바로 펼칠 수 있음), iPhone에서는 아래쪽 탭 막대로 보입니다.
struct LAenaRootView: View {
    @Environment(LAenaRouter.self) private var router

    var body: some View {
        @Bindable var router = router

        TabView(selection: $router.tab) {
            Tab("홈", systemImage: "square.grid.2x2.fill", value: LAenaTab.home) {
                LAenaHomeView()
            }

            Tab(LAenaModule.padDesk.name, systemImage: "macbook.and.ipad", value: LAenaTab.padDesk) {
                PadDeskHomeView()
            }

            Tab(LAenaModule.tiger.name, systemImage: "photo.stack", value: LAenaTab.tiger) {
                TigerRootView()
            }

            Tab("설정", systemImage: "gearshape", value: LAenaTab.settings) {
                LAenaSettingsView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarHeader {
            LAenaWordmark(size: 26)
                .padding(.vertical, 4)
        }
    }
}
