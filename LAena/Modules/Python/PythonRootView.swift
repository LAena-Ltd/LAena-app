import SwiftUI

/// Python: 스크립트를 고르고 고쳐서 바로 실행. 아래에 콘솔, 왼쪽에 파일·패키지·비밀 값
struct PythonRootView: View {
    @State private var runtime = PythonRuntime.shared
    @State private var workspace = PythonWorkspace.shared
    @State private var secrets = PythonSecrets.shared

    @State private var selected: URL?
    @State private var text = ""
    @State private var loadedFile: URL?
    @State private var showPackages = false
    @State private var showSecrets = false
    @State private var showNewFile = false
    @State private var newFileName = ""
    @State private var confirmDelete: URL?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task {
            workspace.addSamplesIfEmpty()
            if selected == nil { selected = workspace.files.first }
            await runtime.start()
        }
        .onChange(of: selected, initial: true) { old, new in
            if let old, old != new { save(to: old) }
            load(new)
        }
        // 고치면 잠깐 뒤 저장 (파일 앱에서도 바로 보이게)
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let loadedFile else { return }
            save(to: loadedFile)
        }
        .sheet(isPresented: $showPackages) {
            NavigationStack { PythonPackagesView(runtime: runtime) }
        }
        .sheet(isPresented: $showSecrets) {
            NavigationStack { PythonSecretsView(secrets: secrets) }
        }
        .alert("새 스크립트", isPresented: $showNewFile) {
            TextField("이름 (예: my_bot.py)", text: $newFileName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("만들기") {
                if let url = workspace.create(named: newFileName) { selected = url }
            }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog("\(confirmDelete?.lastPathComponent ?? "")을(를) 지울까요? 되돌릴 수 없습니다.",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("지우기", role: .destructive) {
                if let url = confirmDelete {
                    if url == selected { selected = nil; loadedFile = nil; text = "" }
                    workspace.delete(url)
                }
            }
        }
    }

    // MARK: 왼쪽

    private var sidebar: some View {
        List(selection: $selected) {
            Section {
                ForEach(workspace.files, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: url.pathExtension == "py" ? "doc.text" : "doc")
                        .tag(url)
                        .contextMenu {
                            Button("지우기", systemImage: "trash", role: .destructive) { confirmDelete = url }
                        }
                }
            } header: {
                Text("스크립트")
            } footer: {
                Text("파일 앱의 LAena › Python 폴더와 같습니다. Mac에서 쓴 .py 파일을 넣어도 여기에 보여요.")
            }

            Section {
                Button {
                    showPackages = true
                } label: {
                    Label("패키지 (pip)", systemImage: "shippingbox")
                }
                Button {
                    showSecrets = true
                } label: {
                    LabeledContent {
                        Text("\(secrets.names.count)개").foregroundStyle(.secondary)
                    } label: {
                        Label("비밀 값", systemImage: "key")
                    }
                }
            }

            Section("Python") {
                switch runtime.phase {
                case .idle, .starting:
                    Label("시작하는 중…", systemImage: "hourglass")
                case .ready:
                    if let info = runtime.info {
                        LabeledContent("버전", value: "Python \(info.python)")
                        LabeledContent("pip", value: info.pip ?? "없음")
                    }
                case .failed(let message):
                    Text(message).foregroundStyle(.orange).font(.footnote)
                }
            }
        }
        .navigationTitle(LAenaModule.python.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newFileName = ""
                    showNewFile = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("새 스크립트")
            }
        }
        .onAppear { workspace.refresh() }
        .refreshable { workspace.refresh() }
    }

    // MARK: 오른쪽

    @ViewBuilder
    private var detail: some View {
        if let selected {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    PythonCodeEditor(text: $text)
                    Divider()
                    PythonConsoleView(runtime: runtime)
                        .frame(height: max(180, geometry.size.height * 0.4))
                }
            }
            .navigationTitle(selected.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if runtime.activity != nil {
                        Button {
                            runtime.stop()
                        } label: {
                            Label("중지", systemImage: "stop.fill")
                        }
                        .tint(.red)
                    } else {
                        Button {
                            run(selected)
                        } label: {
                            Label("실행", systemImage: "play.fill")
                        }
                        .disabled(selected.pathExtension != "py" || runtime.phase != .ready)
                    }
                }
            }
        } else {
            ContentUnavailableView("스크립트를 고르세요", systemImage: "chevron.left.forwardslash.chevron.right",
                                   description: Text("왼쪽에서 고르거나 + 로 새로 만듭니다."))
        }
    }

    // MARK: 파일

    private func load(_ url: URL?) {
        loadedFile = url
        text = url.map(workspace.read) ?? ""
    }

    private func save(to url: URL) {
        guard url == loadedFile else { return }
        if workspace.read(url) != text { workspace.write(text, to: url) }
    }

    private func run(_ url: URL) {
        save(to: url)
        Task { await runtime.run(url, environment: secrets.environment) }
    }
}

// MARK: - 패키지

/// pip로 순수 Python 패키지 설치·삭제
struct PythonPackagesView: View {
    @Bindable var runtime: PythonRuntime
    @Environment(\.dismiss) private var dismiss

    @State private var packages: [PythonRuntime.Package] = []
    @State private var name = ""
    @State private var loading = false

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("패키지 이름 (예: discord.py)", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { install(name) }
                    Button("설치") { install(name) }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || runtime.isBusy)
                }
                if runtime.isBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("\(runtime.activity?.title ?? "") · 진행 상황은 콘솔에 나옵니다")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text("설치")
            } footer: {
                Text("순수 Python 패키지만 설치됩니다. iPad는 내려받은 네이티브 코드를 실행할 수 없어서 numpy처럼 C 확장만 있는 패키지는 안 돼요. 여러 개는 띄어서 적습니다.")
            }

            Section("자주 쓰는 것") {
                ForEach(["discord.py", "requests", "beautifulsoup4"], id: \.self) { suggestion in
                    Button {
                        install(suggestion)
                    } label: {
                        Label(suggestion, systemImage: "plus.circle")
                    }
                    .disabled(runtime.isBusy || packages.contains { $0.name.lowercased() == suggestion })
                }
            }

            Section("설치됨 \(packages.count)개") {
                if packages.isEmpty, !loading {
                    Text("아직 없습니다.").foregroundStyle(.secondary)
                }
                ForEach(packages) { package in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(package.name)
                            Spacer()
                            Text(package.version).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if !package.summary.isEmpty {
                            Text(package.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button("지우기", role: .destructive) {
                            Task {
                                await runtime.uninstall(package.name)
                                await reload()
                            }
                        }
                        .disabled(runtime.isBusy)
                    }
                }
            }
        }
        .navigationTitle("패키지")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("완료") { dismiss() }
            }
        }
        .task { await reload() }
    }

    private func install(_ raw: String) {
        let names = raw.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !names.isEmpty, !runtime.isBusy else { return }
        name = ""
        Task {
            await runtime.install(names)
            await reload()
        }
    }

    private func reload() async {
        loading = true
        packages = await runtime.installedPackages()
        loading = false
    }
}

// MARK: - 비밀 값

/// 스크립트에 넘길 토큰·키. os.environ["이름"]으로 읽음
struct PythonSecretsView: View {
    @Bindable var secrets: PythonSecrets
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var value = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                ForEach(secrets.names, id: \.self) { key in
                    LabeledContent(key, value: secrets.preview(key))
                        .font(.body.monospaced())
                        .swipeActions {
                            Button("지우기", role: .destructive) { secrets.remove(key) }
                        }
                }
                if secrets.names.isEmpty {
                    Text("아직 없습니다.").foregroundStyle(.secondary)
                }
            } header: {
                Text("저장된 값")
            } footer: {
                Text("스크립트에서 os.environ[\"이름\"]으로 읽습니다. 값은 이 iPad의 키체인에 있고, 스크립트를 실행하는 동안에만 환경 변수로 들어갑니다.")
            }

            Section {
                TextField("이름 (예: DISCORD_TOKEN)", text: $name)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                SecureField("값", text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
                Button("저장") {
                    let key = name.trimmingCharacters(in: .whitespaces)
                    guard PythonSecrets.isValidName(key) else {
                        problem = "이름은 영문·숫자·밑줄(_)만 쓰고 숫자로 시작할 수 없습니다."
                        return
                    }
                    if secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: key) {
                        name = ""
                        value = ""
                        problem = nil
                    } else {
                        problem = "저장하지 못했습니다."
                    }
                }
                .disabled(name.isEmpty || value.isEmpty)
            } header: {
                Text("추가하거나 바꾸기")
            } footer: {
                Text("같은 이름으로 저장하면 값을 바꿉니다.")
            }
        }
        .navigationTitle("비밀 값")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("완료") { dismiss() }
            }
        }
    }
}
