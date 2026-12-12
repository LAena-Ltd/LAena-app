import SwiftUI

/// Python: 프로젝트(폴더)를 열고, 그 안의 파일을 고쳐서 바로 실행. 아래에 콘솔, 왼쪽에 파일·패키지·비밀 값
struct PythonRootView: View {
    @State private var runtime = PythonRuntime.shared
    @State private var workspace = PythonWorkspace.shared
    @State private var secrets = PythonSecrets.shared
    @State private var assistant = PythonAssistant.shared
    @Environment(\.scenePhase) private var scenePhase
    /// 오른쪽 AI 도우미를 열어 둘지 (다음에 열 때도 그대로)
    @AppStorage("python.ai.open") private var showAssistant = false

    @State private var showProjects = false
    @State private var showPackages = false
    @State private var showSecrets = false
    @State private var request: NameRequest?
    @State private var name = ""
    @State private var confirmDelete: URL?
    /// 접어 둔 폴더 (처음엔 모두 펼침)
    @State private var collapsed: Set<URL> = []

    /// 이름을 물어보는 알림
    enum NameRequest: Identifiable {
        case newFile(URL)
        case newFolder(URL)
        case rename(URL)

        var id: String {
            switch self {
            case .newFile(let url): "file:\(url.path())"
            case .newFolder(let url): "folder:\(url.path())"
            case .rename(let url): "rename:\(url.path())"
            }
        }

        var title: String {
            switch self {
            case .newFile: "새 파일"
            case .newFolder: "새 폴더"
            case .rename(let url): "'\(url.lastPathComponent)' 이름 바꾸기"
            }
        }

        var placeholder: String {
            switch self {
            case .newFile: "이름 (예: utils.py)"
            case .newFolder: "이름 (예: cogs)"
            case .rename: "새 이름"
            }
        }

        var button: String {
            switch self {
            case .newFile, .newFolder: "만들기"
            case .rename: "바꾸기"
            }
        }
    }

    private var editor: PythonEditor { workspace.editor }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task {
            workspace.prepare()
            await runtime.start()
        }
        // 고치면 잠깐 뒤 저장 (파일 앱에서도 바로 보이게)
        .task(id: editor.text) {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            editor.save()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { workspace.refresh() } else { editor.save() }
        }
        .onDisappear { editor.save() }
        .sheet(isPresented: $showProjects) {
            NavigationStack { PythonProjectsView(workspace: workspace, runtime: runtime) }
        }
        .sheet(isPresented: $showPackages) {
            NavigationStack {
                PythonPackagesView(runtime: runtime, requirements: workspace.currentRequirements,
                                   projectName: workspace.current?.name)
            }
        }
        .sheet(isPresented: $showSecrets) {
            NavigationStack { PythonSecretsView(secrets: secrets, project: workspace.current) }
        }
        .alert(Text(request?.title ?? ""),
               isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
               presenting: request) { request in
            TextField(request.placeholder, text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(request.button) { commit(request) }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog(deleteMessage,
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("지우기", role: .destructive) {
                if let url = confirmDelete { workspace.delete(url) }
            }
        }
    }

    // MARK: 왼쪽

    private var sidebar: some View {
        List(selection: fileSelection) {
            Section {
                Button {
                    showProjects = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .font(.title2)
                            .foregroundStyle(LAenaModule.python.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(workspace.current?.name ?? "프로젝트 없음")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("프로젝트 \(workspace.projects.count)개 · 바꾸기·새로 만들기·가져오기")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("프로젝트 \(workspace.current?.name ?? "없음"), 다른 프로젝트 열기")
            }

            if let project = workspace.current {
                Section {
                    if workspace.tree.isEmpty {
                        Text("파일이 없습니다. 위쪽 + 로 만드세요.").foregroundStyle(.secondary)
                    }
                    rows(workspace.tree, project: project)
                } header: {
                    Text("파일")
                } footer: {
                    Text("파일 앱의 LAena › Python › \(project.name) 폴더와 같습니다. ▶는 시작 파일(\(project.main))부터 실행해요.")
                }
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
                        Text("\(secrets.count(project: workspace.current?.id))개").foregroundStyle(.secondary)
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
                Menu {
                    if let project = workspace.current {
                        Button("새 파일", systemImage: "doc.badge.plus") { ask(.newFile(project.url)) }
                        Button("새 폴더", systemImage: "folder.badge.plus") { ask(.newFolder(project.url)) }
                        Divider()
                    }
                    Button("새 프로젝트…", systemImage: "plus.rectangle.on.folder") { showProjects = true }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("새로 만들기")
            }
        }
        .refreshable { workspace.refresh() }
    }

    /// 파일 트리 (폴더는 펼치고 접을 수 있음)
    private func rows(_ nodes: [PythonFileNode], project: PythonProject) -> AnyView {
        AnyView(ForEach(nodes) { node in
            if let children = node.children {
                DisclosureGroup(isExpanded: expansion(node.url)) {
                    if children.isEmpty {
                        Text("비어 있음").font(.footnote).foregroundStyle(.secondary)
                    }
                    rows(children, project: project)
                } label: {
                    Label(node.name, systemImage: "folder")
                        .contextMenu { folderMenu(node.url) }
                }
            } else {
                let isMain = PythonWorkspace.isSame(node.url, project.mainURL)
                fileRow(node.url, isMain: isMain)
                    .tag(node.url)
                    .contextMenu { fileMenu(node.url, isMain: isMain) }
            }
        })
    }

    private func fileRow(_ url: URL, isMain: Bool) -> some View {
        HStack {
            Label(url.lastPathComponent, systemImage: Self.symbol(for: url))
            Spacer()
            if isMain {
                Text("시작")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.green.opacity(0.2), in: Capsule())
                    .foregroundStyle(.green)
                    .accessibilityLabel("시작 파일")
            }
        }
    }

    @ViewBuilder
    private func fileMenu(_ url: URL, isMain: Bool) -> some View {
        if url.pathExtension == "py" {
            Button("이 파일 실행", systemImage: "play") { run(url) }
                .disabled(runtime.isBusy || runtime.phase != .ready)
            if !isMain {
                Button("시작 파일로 지정", systemImage: "flag") { workspace.setMain(url) }
            }
        }
        Button("이름 바꾸기", systemImage: "pencil") { ask(.rename(url)) }
        Button("지우기", systemImage: "trash", role: .destructive) { confirmDelete = url }
    }

    @ViewBuilder
    private func folderMenu(_ url: URL) -> some View {
        Button("이 안에 새 파일", systemImage: "doc.badge.plus") { ask(.newFile(url)) }
        Button("이 안에 새 폴더", systemImage: "folder.badge.plus") { ask(.newFolder(url)) }
        Button("이름 바꾸기", systemImage: "pencil") { ask(.rename(url)) }
        Button("지우기", systemImage: "trash", role: .destructive) { confirmDelete = url }
    }

    // MARK: 오른쪽

    @ViewBuilder
    private var detail: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                editorAndConsole(height: geometry.size.height)
                // 넓으면 오른쪽에 나란히 (코드를 보면서 대화), 좁으면 아래 시트로
                if showAssistant, geometry.size.width >= Self.sideBySideWidth {
                    Divider()
                    assistantPanel
                        .frame(width: min(440, max(300, geometry.size.width * 0.42)))
                }
            }
            .sheet(isPresented: Binding(get: { showAssistant && geometry.size.width < Self.sideBySideWidth },
                                        set: { if !$0 { showAssistant = false } })) {
                assistantPanel
            }
        }
        .navigationTitle(editor.file.map(workspace.displayPath) ?? workspace.current?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                runButton
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAssistant.toggle()
                } label: {
                    Label("AI 도우미", systemImage: assistant.runningProject != nil ? "sparkles.rectangle.stack.fill" : "sparkles")
                }
                .accessibilityLabel(showAssistant ? "AI 도우미 닫기" : "AI 도우미 열기")
            }
        }
    }

    /// 이보다 넓으면 AI 도우미를 편집기 옆에 둠
    private static let sideBySideWidth: CGFloat = 600

    private var assistantPanel: some View {
        PythonAssistantView(assistant: assistant, workspace: workspace, runtime: runtime)
    }

    private func editorAndConsole(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let file = editor.file {
                if let problem = editor.problem {
                    ContentUnavailableView(file.lastPathComponent, systemImage: "doc.questionmark",
                                           description: Text(problem))
                } else {
                    PythonCodeEditor(text: Binding(get: { editor.text }, set: { editor.text = $0 }))
                        .id(file)
                }
            } else if workspace.current != nil {
                ContentUnavailableView("파일을 고르세요", systemImage: "doc.text",
                                       description: Text("왼쪽에서 고르거나 + 로 새로 만듭니다."))
            } else {
                ContentUnavailableView("프로젝트가 없습니다", systemImage: "folder",
                                       description: Text("왼쪽 위 프로젝트 버튼에서 새로 만들거나 가져옵니다."))
            }
            Divider()
            PythonConsoleView(runtime: runtime)
                .frame(height: max(180, height * 0.4))
        }
    }

    @ViewBuilder
    private var runButton: some View {
        if runtime.activity != nil {
            Button {
                runtime.stop()
            } label: {
                Label("중지", systemImage: "stop.fill")
            }
            .tint(.red)
        } else if let target = workspace.runTarget {
            Group {
                if let file = editor.file, file.pathExtension == "py", !PythonWorkspace.isSame(file, target) {
                    // 기본은 시작 파일, 길게 누르면 지금 연 파일도 실행
                    Menu {
                        Button("\(workspace.displayPath(target)) 실행 (시작 파일)", systemImage: "play.fill") { run(target) }
                        Button("\(workspace.displayPath(file)) 실행 (지금 파일)", systemImage: "play") { run(file) }
                    } label: {
                        runLabel(target)
                    } primaryAction: {
                        run(target)
                    }
                } else {
                    Button {
                        run(target)
                    } label: {
                        runLabel(target)
                    }
                }
            }
            .disabled(runtime.phase != .ready)
            .accessibilityLabel("\(target.lastPathComponent) 실행")
        }
    }

    /// ▶와 실행할 파일 이름을 같이 보여 줌 (지금 연 파일이 아니라 시작 파일이 돈다는 걸 알 수 있게)
    private func runLabel(_ target: URL) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
            Text(target.lastPathComponent).lineLimit(1)
        }
        .padding(.horizontal, 4)
    }

    // MARK: 동작

    private var fileSelection: Binding<URL?> {
        Binding(get: { editor.file }, set: { if let url = $0 { workspace.openFile(url) } })
    }

    private func expansion(_ url: URL) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(url) },
                set: { open in if open { collapsed.remove(url) } else { collapsed.insert(url) } })
    }

    private func ask(_ next: NameRequest) {
        if case .rename(let url) = next { name = url.lastPathComponent } else { name = "" }
        request = next
    }

    private func commit(_ request: NameRequest) {
        switch request {
        case .newFile(let parent):
            collapsed.remove(parent)
            workspace.createFile(named: name, in: parent)
        case .newFolder(let parent):
            collapsed.remove(parent)
            workspace.createFolder(named: name, in: parent)
        case .rename(let url):
            _ = workspace.rename(url, to: name)
        }
    }

    private var deleteMessage: String {
        guard let url = confirmDelete else { return "" }
        var folder: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &folder)
        return folder.boolValue
            ? "'\(url.lastPathComponent)' 폴더와 안의 파일을 모두 지울까요? 되돌릴 수 없습니다."
            : "'\(url.lastPathComponent)'을(를) 지울까요? 되돌릴 수 없습니다."
    }

    private func run(_ file: URL) {
        guard let project = workspace.current else { return }
        editor.save()
        let title = "\(project.name) › \(workspace.displayPath(file))"
        let environment = secrets.environment(project: project.id)
        Task { await runtime.run(file, in: project.url, title: title, environment: environment) }
    }

    private static func symbol(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "py": "doc.text"
        case "json": "curlybraces"
        case "txt", "md", "cfg", "ini", "toml", "yaml", "yml", "env": "doc.plaintext"
        case "png", "jpg", "jpeg", "gif", "webp": "photo"
        default: "doc"
        }
    }
}

// MARK: - 패키지

/// pip로 순수 Python 패키지 설치·삭제 (모든 프로젝트가 같이 씀)
struct PythonPackagesView: View {
    @Bindable var runtime: PythonRuntime
    /// 지금 프로젝트의 requirements.txt (있으면)
    var requirements: URL?
    var projectName: String?
    @Environment(\.dismiss) private var dismiss

    @State private var packages: [PythonRuntime.Package] = []
    @State private var name = ""
    @State private var loading = false

    var body: some View {
        List {
            if let requirements {
                Section {
                    let wanted = Self.requirementNames(requirements)
                    if wanted.isEmpty {
                        Text("적힌 패키지가 없습니다.").foregroundStyle(.secondary)
                    } else {
                        Text(wanted.joined(separator: ", ")).font(.body.monospaced())
                    }
                    Button {
                        Task {
                            await runtime.install(requirements: requirements)
                            await reload()
                        }
                    } label: {
                        Label("requirements.txt 설치", systemImage: "arrow.down.circle")
                    }
                    .disabled(runtime.isBusy || wanted.isEmpty)
                } header: {
                    Text(projectName.map { "\($0) 프로젝트에 필요한 것" } ?? "프로젝트에 필요한 것")
                } footer: {
                    Text("프로젝트 폴더의 requirements.txt에 적힌 패키지를 한 번에 설치합니다.")
                }
            }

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
                Text("순수 Python 패키지만 설치됩니다. iPad는 내려받은 네이티브 코드를 실행할 수 없어서 numpy처럼 C 확장만 있는 패키지는 안 돼요. 여러 개는 띄어서 적습니다. 설치한 패키지는 모든 프로젝트가 같이 씁니다.")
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

    /// requirements.txt의 패키지 줄 (주석·옵션 줄은 뺌)
    private static func requirementNames(_ url: URL) -> [String] {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline)
            .map { $0.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-") }
    }
}

// MARK: - 비밀 값

/// 스크립트에 넘길 토큰·키. os.environ["이름"]으로 읽음
struct PythonSecretsView: View {
    @Bindable var secrets: PythonSecrets
    var project: PythonProject?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var value = ""
    @State private var onlyThisProject = true
    @State private var problem: String?

    var body: some View {
        Form {
            if let project {
                savedSection(project: project.id,
                             header: "\(project.name) 프로젝트만",
                             footer: "이 프로젝트를 실행할 때만 들어갑니다. 아래 '모든 프로젝트'와 이름이 같으면 이 값이 쓰입니다.")
            }
            savedSection(project: nil, header: "모든 프로젝트",
                         footer: "스크립트에서 os.environ[\"이름\"]으로 읽습니다. 값은 이 iPad의 키체인에 있고, 스크립트를 실행하는 동안에만 환경 변수로 들어갑니다.")

            Section {
                TextField("이름 (예: DISCORD_TOKEN)", text: $name)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                SecureField("값", text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if let project {
                    Picker("쓰는 곳", selection: $onlyThisProject) {
                        Text("\(project.name)만").tag(true)
                        Text("모든 프로젝트").tag(false)
                    }
                }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
                Button("저장") {
                    let key = name.trimmingCharacters(in: .whitespaces)
                    guard PythonSecrets.isValidName(key) else {
                        problem = "이름은 영문·숫자·밑줄(_)만 쓰고 숫자로 시작할 수 없습니다."
                        return
                    }
                    let scope = onlyThisProject ? project?.id : nil
                    if secrets.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: key, project: scope) {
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
                Text("같은 곳에 같은 이름으로 저장하면 값을 바꿉니다.")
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

    private func savedSection(project: String?, header: String, footer: String) -> some View {
        Section {
            let names = secrets.names(project: project)
            ForEach(names, id: \.self) { key in
                LabeledContent(key, value: secrets.preview(key, project: project))
                    .font(.body.monospaced())
                    .swipeActions {
                        Button("지우기", role: .destructive) { secrets.remove(key, project: project) }
                    }
            }
            if names.isEmpty {
                Text("아직 없습니다.").foregroundStyle(.secondary)
            }
        } header: {
            Text(header)
        } footer: {
            Text(footer)
        }
    }
}
