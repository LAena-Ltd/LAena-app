import SwiftUI

/// 디스코드 부계 모듈 고유 색 (#5865F2)
enum DAStyle {
    static let accent = Color(red: 0.345, green: 0.396, blue: 0.949)

    static func statusColor(_ status: String) -> Color {
        switch status {
        case "online": .green
        case "idle": .yellow
        case "dnd": .red
        default: Color(.systemGray)
        }
    }

    static func statusText(_ status: String) -> String {
        switch status {
        case "online": "온라인"
        case "idle": "자리 비움"
        case "dnd": "방해 금지"
        case "invisible": "오프라인 표시"
        default: "오프라인"
        }
    }
}

/// 프로필 사진 (+ 상태 점)
struct DAAvatar: View {
    let user: DAUser?
    var size: CGFloat = 40
    var status: String? = nil

    var body: some View {
        DARemoteImage(url: user?.avatarURL(size: Int(size * 3))) {
            Circle().fill(DAStyle.accent.opacity(0.35))
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(alignment: .bottomTrailing) {
            if let status {
                Circle()
                    .fill(DAStyle.statusColor(status))
                    .frame(width: size * 0.32, height: size * 0.32)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: size * 0.07))
            }
        }
        .accessibilityHidden(true)
    }
}

/// 서버 아이콘 (없으면 머리글자)
struct DAGuildIcon: View {
    let guild: DAGuild
    var size: CGFloat = 40

    var body: some View {
        DARemoteImage(url: guild.iconURL(size: Int(size * 3))) {
            ZStack {
                DAStyle.accent.opacity(0.25)
                Text(guild.initials)
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// 연결 상태 배너
struct DAStatusBar: View {
    @Environment(DiscordAltClient.self) private var client

    var body: some View {
        switch client.status {
        case .connected, .loggedOut:
            EmptyView()
        case .connecting:
            label("연결 중…", color: .secondary, spinning: true)
        case .waiting(let sec):
            label("연결이 끊겼습니다. \(sec)초 뒤 다시 시도", color: .orange, spinning: false)
        case .failed(let message):
            HStack {
                label(message, color: .red, spinning: false)
                Button("다시 연결") { client.connect() }
                    .font(.caption.weight(.semibold))
            }
        }
    }

    private func label(_ text: String, color: Color, spinning: Bool) -> some View {
        HStack(spacing: 8) {
            if spinning { ProgressView().controlSize(.mini) }
            Text(text).font(.caption).foregroundStyle(color)
        }
        .padding(.vertical, 4)
    }
}

/// 안 읽음 표시: 멘션이 있으면 빨간 숫자, 없으면 점
struct DAUnreadBadge: View {
    let unread: Bool
    let mentions: Int

    var body: some View {
        if mentions > 0 {
            Text(mentions > 99 ? "99+" : "\(mentions)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.red, in: Capsule())
                .accessibilityLabel("멘션 \(mentions)개")
        } else if unread {
            Circle()
                .fill(Color.primary)
                .frame(width: 8, height: 8)
                .accessibilityLabel("안 읽음")
        }
    }
}
