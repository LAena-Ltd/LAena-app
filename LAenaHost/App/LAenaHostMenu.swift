import SwiftUI
import AppKit

/// 메뉴 막대 아이콘을 누르면 나오는 작은 패널: 두 서비스 상태 + 비밀번호 + 사진 공유 켜고 끄기
struct LAenaHostMenu: View {
    @ObservedObject var server: HostServer
    @Environment(TigerHostController.self) private var photos
    @Environment(CaptionHostController.self) private var captions
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                HostLogo(height: 18)
                Text("Host")
                    .font(.headline.weight(.regular))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(HostInfo.computerName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Divider()

            // 원격 화면
            VStack(alignment: .leading, spacing: 8) {
                moduleHeader(.padDesk, status: server.summaryText, color: server.summaryColor)
                HStack(alignment: .firstTextBaseline) {
                    Text(server.password)
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("비밀번호").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(copied ? "복사됨" : "복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(server.password, forType: .string)
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    }
                    .controlSize(.small)
                    if server.connectedDevice != nil {
                        Button("끊기") { server.disconnectClient() }
                            .controlSize(.small)
                    }
                }
            }

            Divider()

            // 사진 공유
            HStack(alignment: .center) {
                moduleHeader(.tiger, status: photos.summaryText, color: photos.summaryColor)
                Spacer()
                Toggle("사진 공유", isOn: Binding(
                    get: { photos.isEnabled },
                    set: { photos.setEnabled($0) }))
                    .tint(HostModule.tiger.color)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            Divider()

            // 이미지 분석
            HStack(alignment: .center) {
                moduleHeader(.caption, status: captions.summaryText, color: captions.summaryColor)
                Spacer()
                if captions.phase != .unloaded {
                    Button("모델 끄기") { captions.unloadNow() }
                        .controlSize(.small)
                }
                Toggle("이미지 분석", isOn: Binding(
                    get: { captions.isEnabled },
                    set: { captions.setEnabled($0) }))
                    .tint(HostModule.caption.color)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            Divider()

            HStack {
                Button("LAena Host 열기") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("종료") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func moduleHeader(_ module: HostModule, status: String, color: Color) -> some View {
        HStack(spacing: 10) {
            HostModuleBadge(module: module, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(module.title).font(.subheadline.weight(.semibold))
                HostStatusLine(color: color, text: status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
