import SwiftUI

/// LAena 안의 화면(탭)
enum LAenaTab: String, Hashable, CaseIterable {
    case home
    case padDesk
    case tiger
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
    let symbol: String
    let colors: [Color]

    var id: LAenaTab { tab }

    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let padDesk = LAenaModule(
        tab: .padDesk,
        name: "PadDesk",
        title: "원격 화면",
        shortTitle: "원격 화면",
        summary: "Mac·PC 화면을 iPad에서 저지연으로 조작합니다. 키보드·트랙패드·소리까지.",
        symbol: "macbook.and.ipad",
        colors: [Color(red: 0.16, green: 0.47, blue: 1.0), Color(red: 0.20, green: 0.78, blue: 0.95)])

    static let tiger = LAenaModule(
        tab: .tiger,
        name: "Tiger",
        title: "사진 가져오기",
        shortTitle: "사진",
        summary: "Mac에 있는 사진 폴더를 둘러보고 원본 그대로 iPad로 가져옵니다.",
        symbol: "photo.stack.fill",
        colors: [Color(red: 1.0, green: 0.55, blue: 0.16), Color(red: 1.0, green: 0.30, blue: 0.45)])

    static let all: [LAenaModule] = [.padDesk, .tiger]
}
