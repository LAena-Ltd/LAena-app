import SwiftUI

struct TigerRootView: View {
    @Environment(TigerHostBrowser.self) private var browser
    @Environment(SaveCoordinator.self) private var saver
    @Environment(LAenaRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var connection = ConnectionModel()
    @State private var selectedFolder: String?
    @State private var manualHosts: [DiscoveredHost] = []
    @State private var showManualConnect = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    @AppStorage("lastHostID") private var lastHostID = ""
    /// 접어 둔 공유 폴더 ("Mac 이름|폴더 경로", 줄바꿈으로 구분)
    @AppStorage("tigerCollapsedRoots") private var collapsedRoots = ""
    /// 사이드바에서 펼친 하위 폴더
    @State private var expandedFolders: Set<String> = []

    private var allHosts: [DiscoveredHost] {
        browser.hosts + manualHosts.filter { manual in !browser.hosts.contains { $0.id == manual.id } }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationTitle("Tiger")
        } detail: {
            detail
        }
        .overlay(alignment: .top) {
            SaveStatusOverlay()
        }
        .sheet(isPresented: $showManualConnect) {
            ManualConnectSheet { url in
                let host = DiscoveredHost.manual(url)
                if !manualHosts.contains(host) { manualHosts.append(host) }
                connect(host)
            }
        }
        .sheet(item: exportBinding) { batch in
            DocumentExporter(urls: batch.urls) { completed in
                saver.finishExport(batch, completed: completed)
            }
            .ignoresSafeArea()
        }
        .task {
            browser.start()
            if router.tigerRequest != nil {
                handleRouterRequest()
            } else if lastHostID.hasPrefix("http"), let url = URL(string: lastHostID) {
                let host = DiscoveredHost.manual(url)
                manualHosts = [host]
                connect(host)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { browser.refreshIfNeeded() }
        }
        .onChange(of: browser.hosts) { _, hosts in
            guard connection.phase == .idle, !lastHostID.isEmpty,
                  let host = hosts.first(where: { $0.id == lastHostID }) else { return }
            connect(host)
        }
        .onChange(of: router.tigerRequest) { handleRouterRequest() }
    }

    // MARK: 사이드바

    private var sidebar: some View {
        List(selection: $selectedFolder) {
            Section("Mac") {
                ForEach(allHosts) { host in
                    Button {
                        connect(host)
                    } label: {
                        HStack {
                            Label(host.name, systemImage: host.manualURL == nil ? "macmini" : "network")
                            Spacer()
                            hostStatus(host)
                        }
                    }
                    .foregroundStyle(.primary)
                }

                if browser.hosts.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("같은 네트워크에서 찾는 중…")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("다시 찾기") { browser.restart() }
                            .font(.subheadline)
                    }
                    .font(.subheadline)
                }

                Button {
                    showManualConnect = true
                } label: {
                    Label("주소로 연결…", systemImage: "plus")
                }
            }

            if connection.phase == .connected {
                ForEach(connection.roots) { root in
                    Section(isExpanded: rootExpanded(root)) {
                        Label("전체 보기", systemImage: "square.grid.2x2")
                            .badge(root.photoCount)
                            .tag(Optional(root.path))
                        ForEach(connection.children[root.path] ?? []) { folder in
                            FolderTreeRow(folder: folder, connection: connection, expanded: $expandedFolders)
                        }
                    } header: {
                        Text(root.name)
                    }
                }
            }

            Section("iPad") {
                Button {
                    openFilesApp()
                } label: {
                    Label("파일 앱에서 보기", systemImage: "folder")
                }
                .foregroundStyle(.primary)
            }
        }
        .refreshable { await connection.refreshRoot() }
        .toolbar {
            if connection.phase == .connected, !connection.roots.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation { toggleAllRoots() }
                    } label: {
                        Label(anyRootExpanded ? "모두 접기" : "모두 펼치기",
                              systemImage: anyRootExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                    }
                }
            }
        }
    }

    // MARK: 접기

    private func rootKey(_ root: ConnectionModel.SharedRoot) -> String {
        "\(connection.client?.name ?? "")|\(root.path)"
    }

    private var collapsedSet: Set<String> {
        Set(collapsedRoots.split(separator: "\n").map(String.init))
    }

    private func rootExpanded(_ root: ConnectionModel.SharedRoot) -> Binding<Bool> {
        let key = rootKey(root)
        return Binding(
            get: { !collapsedSet.contains(key) },
            set: { expanded in
                var set = collapsedSet
                if expanded { set.remove(key) } else { set.insert(key) }
                collapsedRoots = set.sorted().joined(separator: "\n")
            }
        )
    }

    private var anyRootExpanded: Bool {
        let set = collapsedSet
        return connection.roots.contains { !set.contains(rootKey($0)) }
    }

    /// 하나라도 펼쳐져 있으면 전부 접고(하위 폴더도), 다 접혀 있으면 전부 펼침
    private func toggleAllRoots() {
        var set = collapsedSet
        let keys = connection.roots.map(rootKey)
        if anyRootExpanded {
            set.formUnion(keys)
            expandedFolders = []
        } else {
            set.subtract(keys)
        }
        collapsedRoots = set.sorted().joined(separator: "\n")
    }

    @ViewBuilder
    private func hostStatus(_ host: DiscoveredHost) -> some View {
        if connection.hostID == host.id {
            switch connection.phase {
            case .connecting: ProgressView()
            case .connected: Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
            case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            case .idle: EmptyView()
            }
        }
    }

    // MARK: 본문

    @ViewBuilder
    private var detail: some View {
        switch connection.phase {
        case .connected:
            if let client = connection.client, let folder = selectedFolder {
                NavigationStack {
                    FolderView(client: client, path: folder)
                        .navigationDestination(for: FolderEntry.self) { entry in
                            FolderView(client: client, path: entry.path)
                        }
                }
                .id("\(client.baseURL.absoluteString)|\(folder)")
            } else {
                ContentUnavailableView("폴더를 선택하세요", systemImage: "sidebar.left", description: Text("왼쪽 목록에서 볼 폴더를 고르세요."))
            }

        case .connecting(let name):
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("\(name)에 연결하는 중…")
                    .foregroundStyle(.secondary)
            }

        case .failed(let message):
            ContentUnavailableView {
                Label("연결할 수 없음", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                if let host = allHosts.first(where: { $0.id == connection.hostID }) {
                    Button("다시 시도") { connect(host) }
                        .buttonStyle(.borderedProminent)
                }
            }

        case .idle:
            ContentUnavailableView {
                Label(browser.hosts.isEmpty ? "Mac을 찾는 중" : "Mac을 선택하세요", systemImage: "macmini")
            } description: {
                if browser.isPermissionDenied {
                    Text("로컬 네트워크 접근이 꺼져 있습니다. 설정 › 개인정보 보호 및 보안 › 로컬 네트워크에서 LAena를 켜 주세요.")
                } else {
                    Text("같은 Wi‑Fi에 있는 Mac에서 LAena Host를 켜면 여기에 나타납니다.")
                }
            } actions: {
                if let first = browser.hosts.first {
                    Button("\(first.name)에 연결") { connect(first) }
                        .buttonStyle(.borderedProminent)
                }
                Button("주소로 연결…") { showManualConnect = true }
            }
        }
    }

    // MARK: 동작

    /// 허브에서 "사진 가져오기"를 누르고 들어온 경우 그 기기로 바로 연결
    private func handleRouterRequest() {
        guard let name = router.tigerRequest else { return }
        router.tigerRequest = nil
        guard let host = allHosts.first(where: { $0.name == name }) else { return }
        if connection.hostID == host.id, connection.phase == .connected || connection.phase == .connecting(host.name) {
            return
        }
        connect(host)
    }

    private func connect(_ host: DiscoveredHost) {
        connection.connect(to: host) {
            lastHostID = host.id
            expandedFolders = []
            selectedFolder = connection.roots.first?.path ?? ""
        }
    }

    private func openFilesApp() {
        let documents = SaveCoordinator.documentsURL
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        if let url = URL(string: "shareddocuments://" + documents.path) {
            UIApplication.shared.open(url)
        }
    }

    private var exportBinding: Binding<ExportBatch?> {
        Binding(
            get: { saver.exportBatch },
            set: { newValue in
                if newValue == nil, let batch = saver.exportBatch {
                    saver.finishExport(batch, completed: false)
                }
            }
        )
    }
}

// MARK: - 사이드바 폴더 (펼치면 하위 폴더)

private struct FolderTreeRow: View {
    let folder: FolderEntry
    let connection: ConnectionModel
    @Binding var expanded: Set<String>

    var body: some View {
        if (folder.folderCount ?? 0) > 0 {
            DisclosureGroup(isExpanded: isExpanded) {
                if let children = connection.children[folder.path] {
                    ForEach(children) { child in
                        FolderTreeRow(folder: child, connection: connection, expanded: $expanded)
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .task { await connection.loadChildren(folder.path) }
                }
            } label: {
                row
            }
        } else {
            row
        }
    }

    private var row: some View {
        Label(folder.name, systemImage: "folder")
            .badge(folder.photoCount)
            .tag(Optional(folder.path))
    }

    private var isExpanded: Binding<Bool> {
        Binding(
            get: { expanded.contains(folder.path) },
            set: { open in
                if open { expanded.insert(folder.path) } else { expanded.remove(folder.path) }
            }
        )
    }
}

// MARK: - 주소로 연결

struct ManualConnectSheet: View {
    let onConnect: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("manualAddress") private var address = ""
    @State private var showError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.0.10", text: $address)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(connect)
                        .onChange(of: address) { showError = false }
                } header: {
                    Text("Mac 주소")
                } footer: {
                    if showError {
                        Text("주소 형식을 확인해 주세요. 예: 192.168.0.10")
                            .foregroundStyle(.red)
                    } else {
                        Text("Mac의 LAena Host 창에 보이는 주소를 입력하세요. 포트를 생략하면 \(String(TigerProtocol.defaultPort))을 씁니다.")
                    }
                }
            }
            .navigationTitle("주소로 연결")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("연결", action: connect)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func connect() {
        guard let url = TigerHostBrowser.manualURL(from: address) else {
            showError = true
            return
        }
        onConnect(url)
        dismiss()
    }
}

// MARK: - 저장 진행 / 결과

struct SaveStatusOverlay: View {
    @Environment(SaveCoordinator.self) private var saver

    var body: some View {
        VStack {
            if saver.isRunning {
                HStack(spacing: 12) {
                    ProgressRing(progress: saver.progress)
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("저장하는 중…")
                            .font(.subheadline.weight(.semibold))
                        Text("\(saver.completed) / \(saver.total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .glassBackground(in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if let toast = saver.toast {
                HStack(spacing: 10) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(toast.isError ? .orange : .green)
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .glassBackground(in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: toast.id) {
                    try? await Task.sleep(for: .seconds(toast.isError ? 4 : 2.6))
                    if saver.toast?.id == toast.id {
                        withAnimation { saver.toast = nil }
                    }
                }
            }
        }
        .padding(.top, 6)
        .animation(.spring(duration: 0.35), value: saver.isRunning)
        .animation(.spring(duration: 0.35), value: saver.toast)
        .sensoryFeedback(trigger: saver.toast) { _, toast in
            guard let toast else { return nil }
            return toast.isError ? .warning : .success
        }
        .allowsHitTesting(false)
    }
}

private struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: progress)
        }
    }
}
