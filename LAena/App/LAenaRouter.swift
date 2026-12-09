import Foundation
import Observation

/// 탭 이동과 "이 기기로 바로 열기" 요청을 모듈 사이에 전달합니다.
/// 요청은 해당 모듈 화면이 읽고 비웁니다.
@MainActor
@Observable
final class LAenaRouter {
    var tab: LAenaTab {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: Self.tabKey) }
    }

    /// PadDesk로 바로 연결할 기기 이름 (Bonjour 서비스 이름)
    var padDeskRequest: String?
    /// Tiger로 바로 연결할 기기 이름 (Bonjour 서비스 이름)
    var tigerRequest: String?
    /// Gallery에서 바로 열 사진 (Tiger의 'Gallery에서 분석')
    var galleryOpen: GalleryPost?

    private static let tabKey = "laena.lastTab"

    init() {
        tab = LAenaTab(rawValue: UserDefaults.standard.string(forKey: Self.tabKey) ?? "") ?? .home
    }

    func open(_ module: LAenaModule) {
        tab = module.tab
    }

    func openPadDesk(device name: String) {
        padDeskRequest = name
        tab = .padDesk
    }

    func openTiger(device name: String) {
        tigerRequest = name
        tab = .tiger
    }

    func openInGallery(_ post: GalleryPost) {
        galleryOpen = post
        tab = .gallery
    }
}
