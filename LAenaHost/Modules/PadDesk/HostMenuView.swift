import SwiftUI
import Combine
import AppKit

struct HostMenuView: View {
    @ObservedObject var server: HostServer

    @State private var editingPassword = false
    @State private var passwordDraft = ""
    @State private var addresses: [String] = []
    @State private var localAddresses: [String] = []
    @State private var tailscaleAddresses: [String] = []
    @State private var loginItem = false
    @State private var screenGranted = false
    @State private var accessibilityGranted = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            connectionSection
            Divider()
            passwordSection
            Divider()
            permissionSection
            Divider()
            networkSection
            Divider()
            optionsSection
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 330)
        .onAppear(perform: refresh)
        // 권한·네트워크 상태를 주기적으로 다시 확인 (권한을 켜면 바로 반영)
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private func refresh() {
        addresses = HostInfo.ipv4Addresses()
        let groups = HostInfo.addressGroups()
        localAddresses = groups.local
        tailscaleAddresses = groups.tailscale
        loginItem = LoginItem.isEnabled
        screenGranted = Permissions.screenRecording
        accessibilityGranted = Permissions.accessibility
    }

    // MARK: - 섹션

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "ipad.landscape")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("PadDesk Host").font(.headline)
                Text(HostInfo.computerName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var connectionSection: some View {
        if let device = server.connectedDevice {
            VStack(alignment: .leading, spacing: 4) {
                Label("\(device) 연결됨", systemImage: "circle.fill")
                    .labelStyle(StatusLabelStyle(color: .green))
                    .font(.subheadline.weight(.semibold))
                if let s = server.status {
                    Text("\(s.mode.title)")
                        .font(.caption)
                    Text("\(s.streamWidth)×\(s.streamHeight) · \(s.fps) fps · \(String(format: "%.1f", s.mbps)) Mbps · \(s.codec == .h264 ? "H.264" : "HEVC")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                switch server.listenerState {
                case .listening(let port):
                    Label("실행 중 · iPad 연결 대기", systemImage: "circle.fill")
                        .labelStyle(StatusLabelStyle(color: .green))
                        .font(.subheadline.weight(.semibold))
                    Text("iPad의 PadDesk 앱에 이 Mac이 자동으로 표시됩니다.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !addresses.isEmpty {
                        Text("직접 입력: \(addresses.joined(separator: ", ")) · 포트 \(String(port))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                case .failed(let message):
                    Label("서버 오류", systemImage: "circle.fill")
                        .labelStyle(StatusLabelStyle(color: .red))
                        .font(.subheadline.weight(.semibold))
                    Text(message).font(.caption).foregroundStyle(.secondary)
                default:
                    Label("시작하는 중…", systemImage: "circle.fill")
                        .labelStyle(StatusLabelStyle(color: .gray))
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("접속 비밀번호").font(.caption).foregroundStyle(.secondary)
            if editingPassword {
                HStack {
                    TextField("새 비밀번호", text: $passwordDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(savePassword)
                    Button("저장", action: savePassword)
                        .disabled(passwordDraft.trimmingCharacters(in: .whitespaces).count < 4)
                    Button("취소") { editingPassword = false }
                }
                Text("4자 이상. 길수록 안전합니다.").font(.caption2).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(server.password)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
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
                    Menu("변경") {
                        Button("새로 만들기") { server.password = HostServer.randomPassword() }
                        Button("직접 입력…") {
                            passwordDraft = server.password
                            editingPassword = true
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("필요한 권한").font(.caption).foregroundStyle(.secondary)
            permissionRow(title: "화면 기록", granted: screenGranted) {
                Permissions.requestScreenRecording()
            }
            permissionRow(title: "손쉬운 사용 (키보드·마우스 제어)", granted: accessibilityGranted) {
                Permissions.requestAccessibility()
            }
            if !screenGranted || !accessibilityGranted {
                Text("권한을 켠 뒤에는 앱을 종료하고 다시 실행하세요.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func permissionRow(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title).font(.callout)
            Spacer()
            if !granted {
                Button("허용하기", action: action).controlSize(.small)
            }
        }
    }

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("접속 경로").font(.caption).foregroundStyle(.secondary)
            statusRow(ok: !localAddresses.isEmpty,
                      title: "집 네트워크",
                      detail: localAddresses.isEmpty ? "연결 안 됨" : localAddresses.joined(separator: ", "))
            statusRow(ok: !tailscaleAddresses.isEmpty,
                      title: "밖에서 (Tailscale)",
                      detail: tailscaleAddresses.isEmpty
                        ? "꺼짐 — 밖에서 접속하려면 Tailscale을 켜세요"
                        : tailscaleAddresses.joined(separator: ", "))
            statusRow(ok: true, title: "소리 전송",
                      detail: "지원 (iPad 설정에서 켜고 끔)")
        }
    }

    private func statusRow(ok: Bool, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(ok ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("로그인 시 자동 실행", isOn: Binding(
                get: { loginItem },
                set: { newValue in
                    LoginItem.set(newValue)
                    loginItem = LoginItem.isEnabled
                }))
            Toggle("클립보드 공유 (Mac → iPad)", isOn: $server.syncClipboard)
            Toggle("잠자기 방지 (원격 접속 대기)", isOn: $server.keepAwake)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var footer: some View {
        HStack {
            if server.connectedDevice != nil {
                Button("연결 끊기") { server.disconnectClient() }
            }
            Spacer()
            Button("종료") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }

    private func savePassword() {
        let value = passwordDraft.trimmingCharacters(in: .whitespaces)
        guard value.count >= 4 else { return }
        server.password = value
        editingPassword = false
    }
}

private struct StatusLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .font(.system(size: 8))
                .foregroundStyle(color)
            configuration.title
        }
    }
}
