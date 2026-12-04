import SwiftUI
import AppKit

/// LAena Host 안의 서비스. 색과 심볼은 iPad의 LAena와 같습니다.
enum HostModule: String, CaseIterable, Identifiable {
    case padDesk
    case tiger

    var id: String { rawValue }

    var name: String {
        switch self {
        case .padDesk: "PadDesk"
        case .tiger: "Tiger"
        }
    }

    var title: String {
        switch self {
        case .padDesk: "원격 화면"
        case .tiger: "사진 공유"
        }
    }

    var symbol: String {
        switch self {
        case .padDesk: "macbook.and.ipad"
        case .tiger: "photo.stack.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .padDesk: [Color(red: 0.16, green: 0.47, blue: 1.0), Color(red: 0.20, green: 0.78, blue: 0.95)]
        case .tiger: [Color(red: 1.0, green: 0.55, blue: 0.16), Color(red: 1.0, green: 0.30, blue: 0.45)]
        }
    }
}

/// 서비스 아이콘 (둥근 사각형 + 심볼)
struct HostModuleBadge: View {
    let module: HostModule
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(LinearGradient(colors: module.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: module.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 상태 점 + 글자
struct HostStatusLine: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .lineLimit(2)
        }
    }
}

// MARK: - 두 서비스 상태를 한 줄로

extension HostServer {
    var summaryText: String {
        if let device = connectedDevice { return "\(device) 연결됨" }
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
        case .running: "'\(rootURL.lastPathComponent)' 공유 중"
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
