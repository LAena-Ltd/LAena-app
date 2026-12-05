import SwiftUI
import AppKit

/// LAena Host 안의 서비스. 색과 심볼은 iPad의 LAena와 같습니다.
enum HostModule: String, CaseIterable, Identifiable {
    case padDesk
    case tiger
    case caption

    var id: String { rawValue }

    var name: String {
        switch self {
        case .padDesk: "PadDesk"
        case .tiger: "Tiger"
        case .caption: "Caption"
        }
    }

    var title: String {
        switch self {
        case .padDesk: "원격 화면"
        case .tiger: "사진 공유"
        case .caption: "이미지 분석"
        }
    }

    var symbol: String {
        switch self {
        case .padDesk: "macbook.and.ipad"
        case .tiger: "photo.stack"
        case .caption: "text.viewfinder"
        }
    }

    /// 원래 앱 아이콘 (Assets) — iPad의 LAena와 같은 아이콘. 없으면 심볼로 그림
    var iconAsset: String? {
        switch self {
        case .padDesk: "PadDeskIcon"
        case .tiger: "TigerIcon"
        case .caption: nil
        }
    }

    /// 앱 고유 색 (원래 아이콘에서 뽑은 색)
    var color: Color {
        switch self {
        case .padDesk: Color(red: 0.083, green: 0.588, blue: 0.855)   // #1595D9
        case .tiger: Color(red: 0.998, green: 0.568, blue: 0.131)     // #FE9021
        case .caption: Color(red: 0.482, green: 0.361, blue: 0.941)   // #7B5CF0
        }
    }
}

/// 서비스 아이콘: 각 앱의 원래 아이콘 (고유 색 유지)
struct HostModuleBadge: View {
    let module: HostModule
    var size: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Group {
            if let asset = module.iconAsset {
                Image(asset)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                // 원래 아이콘이 없는 서비스: 고유 색 바탕 + 흰 심볼
                ZStack {
                    module.color
                    Image(systemName: module.symbol)
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

// MARK: - 로고 (템플릿 이미지라 라이트/다크에 맞춰 색이 바뀜)

struct HostLogo: View {
    /// 독수리 마크 높이
    var height: CGFloat = 20
    var showsWordmark = true

    var body: some View {
        HStack(spacing: height * 0.4) {
            Image("LAenaMark")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: height)
            if showsWordmark {
                Image("LAenaWordmark")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: height * 0.62)
            }
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("LAena")
    }
}

/// 상태 점 + 글자
struct HostStatusLine: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .lineLimit(2)
        }
    }
}

// MARK: - 두 서비스 상태를 한 줄로

extension HostServer {
    var summaryText: String {
        if let device = connectedDevice { return connectedViaWire ? "\(device) 연결됨 · USB" : "\(device) 연결됨" }
        switch listenerState {
        case .listening: return "iPad 연결 대기 중"
        case .failed(let message): return "오류: \(message)"
        case .starting, .stopped: return "시작하는 중…"
        }
    }

    var summaryColor: Color {
        if connectedDevice != nil { return .blue }
        switch listenerState {
        case .listening: return .green
        case .failed: return .red
        case .starting, .stopped: return .gray
        }
    }
}

extension TigerHostController {
    var summaryText: String {
        switch status {
        case .stopped: "공유 꺼짐"
        case .starting: "시작하는 중…"
        case .running:
            switch availableRoots.count {
            case 0: "공유할 폴더 없음"
            case 1: "'\(availableRoots[0].lastPathComponent)' 공유 중"
            default: "폴더 \(availableRoots.count)개 공유 중"
            }
        case .failed(let message): "오류: \(message)"
        }
    }

    var summaryColor: Color {
        switch status {
        case .running: .green
        case .starting: .yellow
        case .stopped: .gray
        case .failed: .red
        }
    }
}

// MARK: - 예전 호스트 앱

/// 따로 쓰던 PadDesk Host / Tiger connect Host가 같이 켜져 있으면 iPad에 같은 Mac이 두 번 보이므로 알려줌
enum LegacyHosts {
    static let bundleIDs = ["io.paddesk.k7q2.host", "com.mclusky0626.tigerconnect.host"]

    static var running: [NSRunningApplication] {
        bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    }
}
