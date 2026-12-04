import SwiftUI

/// 버전별로 달라진 점.
/// 새 버전을 낼 때 `releases` 맨 앞에 항목을 추가하세요. 업데이트 뒤 처음 켜면 자동으로 한 번 보여 줍니다.
struct LAenaRelease: Identifiable {
    struct Change: Identifiable {
        enum Kind { case new, improved, fixed }
        let id = UUID()
        let kind: Kind
        /// 어느 앱의 변경인지 (nil이면 LAena 전체)
        let module: LAenaModule?
        let text: String
    }

    let version: String
    let date: String
    let changes: [Change]

    var id: String { version }
}

enum LAenaChangelog {
    static let releases: [LAenaRelease] = [
        LAenaRelease(version: "1.2", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: nil, text: "업데이트하면 무엇이 달라졌는지 이 화면에서 볼 수 있습니다. 설정 › 새로운 기능에서도 다시 볼 수 있어요."),
            .init(kind: .new, module: .discordAlt, text: "사진·동영상·파일을 보낼 수 있습니다. 입력창 왼쪽 ＋ 버튼을 누르세요. (파일당 10MB, 한 번에 10개)"),
            .init(kind: .new, module: .discordAlt, text: "열어 본 채팅이 위쪽에 탭으로 남습니다. 탭을 눌러 오가고, ✕로 닫습니다. (⌘W로 지금 탭 닫기)"),
            .init(kind: .new, module: .discordAlt, text: "오른쪽 위 확대 버튼으로 서버·채널 목록과 탭 막대를 숨기고 채팅만 크게 볼 수 있습니다. (⇧⌘F)"),
            .init(kind: .fixed, module: .discordAlt, text: "친구와 다른 사람의 프로필 사진·서버 아이콘·배너가 안 보이던 문제를 고쳤습니다."),
        ]),
        LAenaRelease(version: "1.1", date: "2026년 12월 5일", changes: [
            .init(kind: .new, module: .discordAlt, text: "디스코드 부계정 앱을 추가했습니다. 공식 앱에는 본계정, 여기에는 부계정으로 동시에 로그인해 둡니다."),
            .init(kind: .new, module: .discordAlt, text: "서버(아이콘·배너)·채널, DM, 친구(온라인·전체·대기 중·차단), 프로필, 실시간 채팅을 지원합니다."),
        ]),
        LAenaRelease(version: "1.0", date: "2026년 12월 4일", changes: [
            .init(kind: .new, module: nil, text: "PadDesk와 Tiger를 LAena 하나로 합쳤습니다. 설치 자리를 하나만 씁니다."),
            .init(kind: .new, module: nil, text: "새 독수리 로고와 미니멀 + Liquid Glass 디자인."),
            .init(kind: .new, module: nil, text: "Mac에서는 LAena Host 하나로 원격 화면과 사진 공유를 모두 씁니다."),
        ]),
    ]

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// 마지막으로 "새로운 기능"을 본 버전
    static let seenKey = "laena.changelogSeenVersion"

    /// 이번 버전의 변경 기록이 있고 아직 안 봤으면 보여 줌
    static func shouldShow(seen: String) -> Bool {
        seen != currentVersion && releases.contains { $0.version == currentVersion }
    }
}

/// 새로운 기능 화면
struct LAenaWhatsNewView: View {
    /// 업데이트 직후 자동으로 띄운 경우 (닫기 버튼과 큰 제목)
    var asSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let list = List {
            ForEach(LAenaChangelog.releases) { release in
                Section {
                    ForEach(release.changes) { change in
                        row(change)
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("버전 \(release.version)")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if release.version == LAenaChangelog.currentVersion {
                            Text("지금 버전")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        Spacer()
                        Text(release.date).font(.caption)
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("새로운 기능")

        if asSheet {
            NavigationStack {
                list
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("확인") { dismiss() }
                        }
                    }
            }
        } else {
            list
        }
    }

    private func row(_ change: LAenaRelease.Change) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let module = change.module {
                    ModuleIcon(module: module, size: 28)
                } else {
                    LAenaMark(height: 18)
                        .frame(width: 28, height: 28)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    badge(change.kind)
                    Text(change.module?.name ?? "LAena")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(change.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func badge(_ kind: LAenaRelease.Change.Kind) -> some View {
        let (text, color): (String, Color) = switch kind {
        case .new: ("새 기능", .blue)
        case .improved: ("개선", .purple)
        case .fixed: ("고침", .green)
        }
        return Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
