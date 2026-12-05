import SwiftUI

struct TigerHostPane: View {
    @Environment(TigerHostController.self) private var host

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 8)

            Form {
                Section {
                    if host.roots.isEmpty {
                        Text("공유하는 폴더가 없습니다. 아래 '폴더 추가…'로 iPad에서 볼 폴더를 고르세요.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(host.roots, id: \.self) { url in
                        folderRow(url)
                    }
                    .onMove { host.moveFolders(from: $0, to: $1) }
                    Button {
                        host.addFolders()
                    } label: {
                        Label("폴더 추가…", systemImage: "plus")
                    }
                } header: {
                    Text("공유 폴더")
                } footer: {
                    Text("폴더마다 안에 든 하위 폴더까지 모두 공유됩니다. iPad의 Tiger에서는 공유 폴더별로 묶여 보이고, 하나씩 접고 펼 수 있어요. 끌어서 순서를 바꿀 수 있습니다.")
                        .foregroundStyle(.secondary)
                }

                Section("연결") {
                    LabeledContent("iPad에 보이는 이름", value: host.serviceName)
                    LabeledContent("주소") {
                        Text(addressText)
                            .textSelection(.enabled)
                            .monospacedDigit()
                    }
                    LabeledContent("연결 횟수") {
                        Text("\(host.connectionCount)")
                            .monospacedDigit()
                    }
                    if let client = host.lastClient, let date = host.lastActivity {
                        LabeledContent("마지막 연결") {
                            Text("\(client) · \(date.formatted(.relative(presentation: .named)))")
                        }
                    }
                }

                Section {
                    Label {
                        Text("같은 Wi‑Fi에 있는 iPad에서 LAena의 Tiger를 열면 이 Mac이 자동으로 나타납니다. 같은 네트워크 밖에서는 접속할 수 없습니다.")
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "wifi")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { host.refreshAddresses() }
    }

    private func folderRow(_ url: URL) -> some View {
        let available = host.isAvailable(url)
        return HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 32, height: 32)
                .opacity(available ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.headline)
                Text(url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !available {
                    Text("찾을 수 없음 · 외장 디스크가 빠졌거나 폴더가 옮겨졌습니다")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Button {
                host.reveal(url)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .disabled(!available)
            .help("Finder에서 보기")
            Button {
                host.removeFolder(url)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("공유에서 빼기 (폴더는 지우지 않음)")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            HostModuleBadge(module: .tiger, size: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text("사진 공유 · Tiger")
                    .font(.title2.weight(.semibold))
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Toggle("공유", isOn: Binding(
                get: { host.isEnabled },
                set: { host.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .tint(HostModule.tiger.color)
            .labelsHidden()
            .controlSize(.large)
        }
    }

    private var addressText: String {
        guard case let .running(port) = host.status else { return "—" }
        let ips = host.addresses.isEmpty ? ["알 수 없음"] : host.addresses
        return ips.map { "\($0):\(port)" }.joined(separator: "\n")
    }

    private var statusText: String {
        switch host.status {
        case .stopped: "공유 꺼짐"
        case .starting: "시작하는 중…"
        case .running: "공유 중 · 같은 네트워크에서만"
        case .failed(let message): "오류: \(message)"
        }
    }

    private var statusColor: Color {
        switch host.status {
        case .running: .green
        case .starting: .yellow
        case .stopped: .secondary
        case .failed: .red
        }
    }
}
