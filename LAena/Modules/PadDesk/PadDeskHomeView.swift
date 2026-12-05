import SwiftUI
import Network

struct PadDeskHomeView: View {
    @EnvironmentObject private var browser: PadDeskHostBrowser
    @Environment(LAenaRouter.self) private var router
    @ObservedObject private var settings = ClientSettings.shared
    @ObservedObject private var wired = PadDeskWiredLink.shared

    @State private var passwordTarget: ConnectTarget?
    @State private var passwordInput = ""
    @State private var showPasswordPrompt = false
    @State private var showAddAddress = false
    @State private var addressInput = ""
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // USB 케이블로만 보이는 Mac (Wi‑Fi에서 안 보일 때)
                    if let name = wired.hostName, !browser.hosts.contains(where: { $0.name == name }) {
                        hostRow(.wired(name), icon: "cable.connector", subtitle: "USB 케이블로 연결됨")
                    }
                    if browser.hosts.isEmpty && wired.hostName == nil {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mac을 찾는 중…")
                                Text("Mac에서 LAena Host를 실행하고 같은 Wi-Fi에 연결하세요.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    ForEach(browser.hosts) { host in
                        if host.name == wired.hostName {
                            hostRow(host, icon: "cable.connector", subtitle: "USB 케이블로 연결됨 · 유선을 먼저 씀")
                        } else {
                            hostRow(host, icon: "desktopcomputer", subtitle: "같은 네트워크")
                        }
                    }
                } header: {
                    Text("내 Mac")
                } footer: {
                    if let problem = browser.problem {
                        Text(problem).foregroundStyle(.orange)
                    }
                }

                Section("주소로 연결") {
                    ForEach(settings.manualHosts, id: \.self) { address in
                        if let target = PadDeskHostBrowser.manualTarget(address) {
                            hostRow(target, icon: "network", subtitle: "직접 입력한 주소")
                        }
                    }
                    .onDelete { offsets in
                        settings.manualHosts.remove(atOffsets: offsets)
                    }
                    Button {
                        addressInput = ""
                        showAddAddress = true
                    } label: {
                        Label("IP 주소 추가", systemImage: "plus.circle")
                    }
                }

                Section {
                    tipRow("bolt.fill", "키보드는 누르는 즉시 전송되고, 한글은 Mac에서 조합되어 입력 지연이 없습니다.")
                    tipRow("ipad.landscape", "'iPad 전용 화면' 모드는 Mac 화면을 iPad 비율·해상도에 정확히 맞춥니다.")
                    tipRow("cable.connector", "USB 케이블로 Mac에 꽂으면 Wi‑Fi보다 유선을 먼저 써서 더 빠르고 끊기지 않습니다. 보는 중에 꽂아도 유선으로 바뀝니다.")
                    tipRow("wifi", "무선으로 쓸 때는 5GHz/6GHz Wi-Fi가 지연이 가장 적습니다.")
                }
            }
            .navigationTitle("PadDesk")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                PadDeskSettingsView()
            }
            .alert("비밀번호 입력", isPresented: $showPasswordPrompt, presenting: passwordTarget) { target in
                SecureField("비밀번호", text: $passwordInput)
                Button("연결") {
                    let password = passwordInput
                    guard !password.isEmpty else { return }
                    SessionPresenter.present(target, password: password)
                }
                Button("취소", role: .cancel) {}
            } message: { target in
                Text("\(target.name)의 메뉴 막대에 있는 LAena Host 아이콘을 누르면 비밀번호가 보입니다.")
            }
            .alert("Mac 주소 추가", isPresented: $showAddAddress) {
                TextField("예: 192.168.0.10", text: $addressInput)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("추가") {
                    let address = addressInput.trimmingCharacters(in: .whitespaces)
                    guard PadDeskHostBrowser.manualTarget(address) != nil,
                          !settings.manualHosts.contains(address) else { return }
                    settings.manualHosts.append(address)
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("Mac 메뉴 막대의 LAena Host에 표시된 IP 주소를 입력하세요.")
            }
        }
        .onAppear {
            browser.start()
            handleRouterRequest()
        }
        .onChange(of: router.padDeskRequest) { handleRouterRequest() }
    }

    /// 허브에서 "원격 화면"을 누르고 들어온 경우 그 기기로 바로 연결
    private func handleRouterRequest() {
        guard let name = router.padDeskRequest else { return }
        router.padDeskRequest = nil
        guard let target = browser.hosts.first(where: { $0.name == name })
                ?? (wired.hostName == name ? .wired(name) : nil) else { return }
        // 탭 전환 애니메이션이 끝난 뒤에 세션 화면/비밀번호 창을 띄움
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            connect(target)
        }
    }

    private func hostRow(_ target: ConnectTarget, icon: String, subtitle: String) -> some View {
        Button {
            connect(target)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
        }
        .contextMenu {
            Button(role: .destructive) {
                KeychainStore.delete(account: target.keychainAccount)
            } label: {
                Label("저장된 비밀번호 지우기", systemImage: "trash")
            }
        }
    }

    private func tipRow(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text).font(.footnote).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
    }

    private func connect(_ target: ConnectTarget) {
        if let saved = KeychainStore.load(account: target.keychainAccount), !saved.isEmpty {
            SessionPresenter.present(target, password: saved)
        } else {
            passwordTarget = target
            passwordInput = ""
            showPasswordPrompt = true
        }
    }
}
