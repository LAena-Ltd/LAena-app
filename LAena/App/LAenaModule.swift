import SwiftUI

/// LAena 안의 화면(탭)
enum LAenaTab: String, Hashable, CaseIterable {
    case home
    case padDesk
    case tiger
    case discordAlt
    case gallery
    case ai
    case python
    case settings
}

/// LAena에 들어 있는 앱(모듈) 목록.
///
/// 새 앱을 합칠 때:
/// 1. `LAena/Modules/<이름>/`에 코드를 넣고 (같은 이름의 타입이 있으면 접두어를 붙임)
/// 2. 여기에 항목을 추가하고 `LAenaTab`에 case를 추가
/// 3. `LAenaRootView`에 탭을 추가
/// 4. Bonjour를 쓰면 `Config/LAena-Info.plist`의 `NSBonjourServices`에 서비스 타입 추가
struct LAenaModule: Identifiable, Hashable {
    let tab: LAenaTab
    /// 브랜드 이름 (탭 이름)
    let name: String
    /// 하는 일 한 마디
    let title: String
    /// 버튼에 들어가는 짧은 이름
    let shortTitle: String
    let summary: String
    /// SF Symbol (탭·버튼)
    let symbol: String
    /// 원래 앱 아이콘 (Assets). 없으면 고유 색 바탕에 SF Symbol
    let iconAsset: String?
    /// 앱 고유 색 (원래 아이콘에서 뽑은 색). 버튼 등 그 앱으로 가는 곳에 씀
    let color: Color
    /// 주변 기기(Mac·PC)가 있어야 쓰는 앱인지
    var needsDevice = true

    var id: LAenaTab { tab }

    static let padDesk = LAenaModule(
        tab: .padDesk,
        name: "PadDesk",
        title: "원격 화면",
        shortTitle: "원격 화면",
        summary: "Mac·PC 화면을 iPad에서 저지연으로 조작합니다. 키보드·트랙패드·소리까지.",
        symbol: "macbook.and.ipad",
        iconAsset: "PadDeskIcon",
        color: Color(red: 0.083, green: 0.588, blue: 0.855))   // #1595D9

    static let tiger = LAenaModule(
        tab: .tiger,
        name: "Tiger",
        title: "사진 가져오기",
        shortTitle: "사진",
        summary: "Mac에 있는 사진 폴더를 둘러보고 원본 그대로 iPad로 가져옵니다.",
        symbol: "photo.stack",
        iconAsset: "TigerIcon",
        color: Color(red: 0.998, green: 0.568, blue: 0.131))   // #FE9021

    static let discordAlt = LAenaModule(
        tab: .discordAlt,
        name: "Discord Alt",
        title: "디스코드 부계정",
        shortTitle: "부계",
        summary: "공식 앱과 따로, 디스코드 부계정으로 서버·DM·친구를 봅니다.",
        symbol: "bubble.left.and.bubble.right",
        iconAsset: "DiscordAltIcon",
        color: Color(red: 0.345, green: 0.396, blue: 0.949),   // #5865F2
        needsDevice: false)

    static let gallery = LAenaModule(
        tab: .gallery,
        name: "Gallery",
        title: "일러스트 갤러리",
        shortTitle: "갤러리",
        summary: "yande.re·Konachan·Danbooru 그림을 내 취향대로 추천받고, Mac에 그림 설명을 부탁합니다.",
        symbol: "photo.on.rectangle.angled",
        iconAsset: nil,
        color: Color(red: 0.482, green: 0.361, blue: 0.941),   // #7B5CF0 (Host의 이미지 분석과 같은 색)
        needsDevice: false)

    static let python = LAenaModule(
        tab: .python,
        name: "Python",
        title: "파이썬 실행기",
        shortTitle: "Python",
        summary: "iPad에서 Python 스크립트를 쓰고 바로 실행합니다. pip로 순수 Python 패키지를 받아 디스코드 봇도 띄워 볼 수 있어요.",
        symbol: "chevron.left.forwardslash.chevron.right",
        iconAsset: nil,
        color: Color(red: 0.216, green: 0.463, blue: 0.671),   // #3776AB (Python 파랑)
        needsDevice: false)

    static let ai = LAenaModule(
        tab: .ai,
        name: "AI",
        title: "AI 채팅",
        shortTitle: "AI 채팅",
        summary: "직접 만든 AI 친구들에게 사진을 보내고 일대일로 이야기하거나 단체방에서 수다를 떱니다.",
        symbol: "bubble.left.and.text.bubble.right.fill",
        iconAsset: nil,
        color: Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.12, green: 0.74, blue: 0.65, alpha: 1)
                : UIColor(red: 0.01, green: 0.46, blue: 0.41, alpha: 1)
        }),
        needsDevice: false)

    static let all: [LAenaModule] = [.padDesk, .tiger, .discordAlt, .gallery, .ai, .python]
}
