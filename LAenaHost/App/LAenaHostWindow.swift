import SwiftUI
import AppKit
import Combine

enum HostSection: Hashable {
    case overview
    case module(HostModule)
}

/// LAena Host 창: 왼쪽 목록(개요 · PadDesk · Tiger · Caption) + 오른쪽 상세
struct LAenaHostWindow: View {
    @ObservedObject var server: HostServer
    @Environment(TigerHostController.self) private var photos
    @Environment(CaptionHostController.self) private var captions
    @State private var selection: HostSection? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("개요", systemImage: "square.grid.2x2")
                    .tag(HostSection.overview)

                Section("서비스") {
                    sidebarRow(.padDesk, color: server.summaryColor)
                    sidebarRow(.tiger, color: photos.summaryColor)
                    sidebarRow(.caption, color: captions.summaryColor)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            switch selection ?? .overview {
            case .overview:
                HostOverview(server: server, selection: $selection)
            case .module(.padDesk):
                ScrollView {
                    PadDeskHostPanel(server: server)
                        .padding(28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .module(.tiger):
                TigerHostPane()
            case .module(.caption):
                CaptionHostPane()
            }
        }
        .navigationTitle("LAena Host")
    }

    private func sidebarRow(_ module: HostModule, color: Color) -> some View {
        HStack(spacing: 10) {
            HostModuleBadge(module: module, size: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(module.name)
                Text(module.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .tag(HostSection.module(module))
    }
}

// MARK: - 개요

private struct HostOverview: View {
    @ObservedObject var server: HostServer
    @Binding var selection: HostSection?
    @Environment(TigerHostController.self) private var photos
    @Environment(CaptionHostController.self) private var captions

    @State private var loginItem = LoginItem.isEnabled
    @State private var localAddresses: [String] = []
    @State private var tailscaleAddresses: [String] = []
    @State private var screenGranted = true
    @State private var accessibilityGranted = true
    @State private var legacy: [NSRunningApplication] = []

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        HostLogo(height: 34)
                        Text("Host")
                            .font(.title2.weight(.regular))
                            .foregroundStyle(.secondary)
                    }
                    Text("\(HostInfo.computerName) · iPad의 LAena가 이 Mac을 자동으로 찾습니다")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            }

            if !legacy.isEmpty {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("예전 호스트 앱이 같이 켜져 있습니다")
                                .font(.headline)
                            Text("\(legacy.compactMap(\.localizedName).joined(separator: ", ")) — LAena Host가 같은 일을 하므로 끄는 게 좋습니다. 같이 켜 두면 iPad에 이 Mac이 두 번 보일 수 있습니다.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("예전 앱 종료") {
                            legacy.forEach { $0.terminate() }
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 800_000_000)
                                refresh()
                            }
                        }
                    }
                }
            }

            Section("서비스") {
                serviceRow(.padDesk, status: server.summaryText, color: server.summaryColor) {
                    Text(server.password)
                        .font(.system(.title3, design: .monospaced).weight(.bold))
                        .textSelection(.enabled)
                        .help("iPad에서 처음 연결할 때 입력하는 비밀번호")
                }
                serviceRow(.tiger, status: photos.summaryText, color: photos.summaryColor) {
                    Toggle("공유", isOn: Binding(
                        get: { photos.isEnabled },
                        set: { photos.setEnabled($0) }))
                        .tint(HostModule.tiger.color)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                serviceRow(.caption, status: captions.summaryText, color: captions.summaryColor) {
                    Toggle("이미지 분석", isOn: Binding(
                        get: { captions.isEnabled },
                        set: { captions.setEnabled($0) }))
                        .tint(HostModule.caption.color)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }

            Section("이 Mac의 주소") {
                LabeledContent("집 네트워크") {
                    Text(localAddresses.isEmpty ? "연결 안 됨" : localAddresses.joined(separator: ", "))
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                LabeledContent("밖에서 (Tailscale)") {
                    Text(tailscaleAddresses.isEmpty ? "꺼짐" : tailscaleAddresses.joined(separator: ", "))
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
            }

            Section {
                permissionRow("화면 기록", granted: screenGranted) { Permissions.requestScreenRecording() }
                permissionRow("손쉬운 사용 (키보드·마우스 제어)", granted: accessibilityGranted) { Permissions.requestAccessibility() }
            } header: {
                Text("권한")
            } footer: {
                if !screenGranted || !accessibilityGranted {
                    Text("원격 화면에 필요합니다. 권한을 켠 뒤에는 LAena Host를 종료하고 다시 실행하세요.")
                }
            }

            Section {
                Toggle("로그인 시 자동 실행", isOn: Binding(
                    get: { loginItem },
                    set: { newValue in
                        LoginItem.set(newValue)
                        loginItem = LoginItem.isEnabled
                    }))
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private func serviceRow<Trailing: View>(_ module: HostModule, status: String, color: Color,
                                            @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            HostModuleBadge(module: module, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(module.title) · \(module.name)")
                    .font(.headline)
                HostStatusLine(color: color, text: status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
            Button("설정") { selection = .module(module) }
        }
        .padding(.vertical, 4)
    }

    private func permissionRow(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title)
            Spacer()
            if !granted {
                Button("허용하기", action: action)
            }
        }
    }

    private func refresh() {
        let groups = HostInfo.addressGroups()
        localAddresses = groups.local
        tailscaleAddresses = groups.tailscale
        screenGranted = Permissions.screenRecording
        accessibilityGranted = Permissions.accessibility
        loginItem = LoginItem.isEnabled
        legacy = LegacyHosts.running
    }
}
