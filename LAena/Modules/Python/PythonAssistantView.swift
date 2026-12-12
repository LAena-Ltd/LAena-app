import SwiftUI

/// 오른쪽 AI 도우미: 프로젝트를 두고 대화하면 AI가 파일을 읽고 만들고 고침
struct PythonAssistantView: View {
    @Bindable var assistant: PythonAssistant
    var workspace: PythonWorkspace
    var runtime: PythonRuntime
    @Environment(GalleryCaptionClient.self) private var caption

    @State private var draft = ""
    @State private var showSettings = false
    @State private var confirmClear = false
    @State private var confirmRevert: PythonAssistantMessage?
    @FocusState private var focused: Bool

    private var project: PythonProject? { workspace.current }
    private var messages: [PythonAssistantMessage] { assistant.messages(for: project?.id) }
    private var running: Bool { assistant.isRunning(project?.id) }

    private var hasKey: Bool {
        assistant.provider == .claude ? assistant.hasClaudeKey : caption.hasDirectAPIKey
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if project == nil {
                ContentUnavailableView("프로젝트가 없습니다", systemImage: "folder",
                                       description: Text("프로젝트를 만들거나 열면 AI에게 코드를 부탁할 수 있어요."))
            } else if !hasKey {
                keyPrompt
            } else {
                conversation
            }
            Divider()
            inputBar
        }
        .background(Color(.systemBackground))
        .onChange(of: project?.id, initial: true) { _, id in
            if let id { assistant.load(id) }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { PythonAssistantSettingsView(assistant: assistant) }
        }
        .confirmationDialog("이 프로젝트의 AI 대화를 지울까요? 파일은 그대로 둡니다.",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("대화 지우기", role: .destructive) {
                if let id = project?.id { assistant.clear(id) }
            }
        }
        .confirmationDialog(revertMessage,
                            isPresented: Binding(get: { confirmRevert != nil }, set: { if !$0 { confirmRevert = nil } }),
                            titleVisibility: .visible) {
            Button("되돌리기", role: .destructive) {
                if let message = confirmRevert, let id = project?.id {
                    assistant.revert(message.id, projectID: id, workspace: workspace)
                }
            }
        }
    }

    // MARK: 위

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(LAenaModule.python.color)
            VStack(alignment: .leading, spacing: 1) {
                Text("AI 도우미").font(.headline)
                Text(assistant.modelTitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("AI 설정", systemImage: "gearshape") { showSettings = true }
                Button("새 대화", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(messages.isEmpty || running)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .accessibilityLabel("AI 메뉴")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var keyPrompt: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "key").font(.largeTitle).foregroundStyle(.secondary)
            Text("\(assistant.provider.title) API 키가 필요합니다")
                .font(.headline)
            Text("AI 설정에서 Gemini 또는 Claude를 고르고 API 키를 넣으세요. 요청마다 그 회사의 API 요금이 듭니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("AI 설정 열기") { showSettings = true }
                .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    // MARK: 대화

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if messages.isEmpty { suggestions }
                    ForEach(messages) { message in
                        row(message).id(message.id)
                    }
                    if running, let status = assistant.status {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(status).font(.footnote).foregroundStyle(.secondary)
                        }
                        .id("status")
                    }
                }
                .padding(14)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last) {
                let target: AnyHashable? = running ? AnyHashable("status") : messages.last.map { AnyHashable($0.id) }
                if let target { withAnimation { proxy.scrollTo(target, anchor: .bottom) } }
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("무엇을 만들까요?")
                .font(.title3.weight(.semibold))
            Text("AI가 이 프로젝트의 파일을 읽고, 새 파일을 만들거나 고칩니다. 바꾼 파일은 답마다 되돌릴 수 있어요.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(Self.examples, id: \.self) { example in
                Button {
                    draft = example
                    focused = true
                } label: {
                    Text(example)
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static let examples = [
        "이 프로젝트가 뭘 하는지 설명해 줘",
        "디스코드 봇에 !주사위 명령을 추가해 줘",
        "가계부 CSV를 읽어서 월별 합계를 출력하는 스크립트 만들어 줘",
        "콘솔에 나온 에러를 고쳐 줘",
    ]

    @ViewBuilder
    private func row(_ message: PythonAssistantMessage) -> some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 4) {
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(LAenaModule.python.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                if message.attachment != nil {
                    Label("콘솔 출력 같이 보냄", systemImage: "terminal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 30)
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.activity.isEmpty {
                    Text(message.activity.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !message.text.isEmpty {
                    GalleryCommentText(text: message.text)
                        .textSelection(.enabled)
                }
                if !message.changes.isEmpty { changes(message) }
                if let error = message.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let model = message.model, !message.text.isEmpty {
                    Text(model).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func changes(_ message: PythonAssistantMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(message.changes) { change in
                Button {
                    open(change)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: change.reverted ? "arrow.uturn.backward" : change.isNew ? "doc.badge.plus" : "pencil")
                            .frame(width: 20)
                        Text(change.path)
                            .font(.subheadline.monospaced())
                            .strikethrough(change.reverted)
                            .lineLimit(1)
                        Spacer()
                        Text(detail(change))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(change.reverted)
                .accessibilityHint("편집기에서 엽니다")
            }
            if message.changes.contains(where: { !$0.reverted }), !running {
                Button {
                    confirmRevert = message
                } label: {
                    Label("이 답의 변경 되돌리기", systemImage: "arrow.uturn.backward")
                        .font(.caption)
                }
            }
        }
    }

    private func detail(_ change: PythonFileChange) -> String {
        if change.reverted { return "되돌림" }
        if change.isNew { return "새 파일" }
        let delta = change.lineDelta
        return delta == 0 ? "고침" : delta > 0 ? "고침 · +\(delta)줄" : "고침 · \(delta)줄"
    }

    private var revertMessage: String {
        guard let message = confirmRevert else { return "" }
        let count = message.changes.filter { !$0.reverted }.count
        return "AI가 이 답에서 바꾼 파일 \(count)개를 바꾸기 전으로 되돌릴까요? 새로 만든 파일은 지워지고, 그 뒤에 직접 고친 내용도 사라집니다."
    }

    private func open(_ change: PythonFileChange) {
        guard let project else { return }
        workspace.openFile(project.url.appending(path: change.path))
    }

    // MARK: 입력

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Toggle(isOn: $assistant.attachConsole) {
                Image(systemName: "terminal")
            }
            .toggleStyle(.button)
            .accessibilityLabel("콘솔 출력 같이 보내기")
            .help("콘솔 출력 같이 보내기")

            TextField(running ? "AI가 일하는 중…" : "AI에게 부탁하기", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                .disabled(project == nil || !hasKey)

            if running {
                Button {
                    assistant.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title)
                }
                .tint(.red)
                .accessibilityLabel("AI 멈추기")
            } else {
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .disabled(!canSend)
                .accessibilityLabel("보내기")
            }
        }
        .padding(10)
    }

    private var canSend: Bool {
        project != nil && hasKey && assistant.runningProject == nil
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend, let project else { return }
        assistant.send(draft, project: project, workspace: workspace, runtime: runtime)
        draft = ""
    }
}

// MARK: - 설정

/// 어느 AI를 쓸지, 모델, API 키
struct PythonAssistantSettingsView: View {
    @Bindable var assistant: PythonAssistant
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.dismiss) private var dismiss

    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Picker("AI", selection: $assistant.provider) {
                    ForEach(PythonAIProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("요청마다 그 회사의 API 요금이 듭니다. 질문과 함께 프로젝트 파일 목록, AI가 읽은 파일 내용이 그 회사로 보내집니다. 비밀 값은 보내지 않아요.")
            }

            switch assistant.provider {
            case .gemini:
                Section {
                    Picker("모델", selection: $assistant.geminiModel) {
                        ForEach(GalleryDirectAnalysis.Model.allCases, id: \.self) { model in
                            Text(model.pickerTitle).tag(model)
                        }
                    }
                    LabeledContent("API 키", value: caption.hasDirectAPIKey ? "저장됨" : "없음")
                    keyField(placeholder: "Gemini API 키")
                    if caption.hasDirectAPIKey {
                        Button("키 지우기", role: .destructive) { caption.removeDirectAPIKey() }
                    }
                } header: {
                    Text("Gemini")
                } footer: {
                    Text("Google AI Studio(aistudio.google.com)에서 만든 키입니다. Gallery의 'API 직접 분석'과 같은 키를 같이 써서, 여기서 바꾸거나 지우면 Gallery에도 적용됩니다.")
                }
            case .claude:
                Section {
                    Picker("모델", selection: $assistant.claudeModel) {
                        ForEach(PythonClaudeModel.allCases) { model in
                            Text(model.pickerTitle).tag(model)
                        }
                    }
                    LabeledContent("API 키", value: assistant.hasClaudeKey ? "저장됨" : "없음")
                    keyField(placeholder: "Claude API 키 (sk-ant-…)")
                    if assistant.hasClaudeKey {
                        Button("키 지우기", role: .destructive) { assistant.removeClaudeKey() }
                    }
                } header: {
                    Text("Claude")
                } footer: {
                    Text("Claude Console(platform.claude.com) › API Keys에서 만든 키입니다. 이 iPad의 키체인에만 저장됩니다. 요청이 거절되면 Anthropic이 권하는 다른 Claude 모델로 자동으로 다시 시도합니다 (Haiku 제외).")
                }
            }
        }
        .navigationTitle("AI 설정")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("완료") { dismiss() }
            }
        }
        .onChange(of: assistant.provider) {
            key = ""
            problem = nil
        }
    }

    @ViewBuilder
    private func keyField(placeholder: String) -> some View {
        SecureField(placeholder, text: $key)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        if let problem {
            Text(problem).font(.footnote).foregroundStyle(.orange)
        }
        Button("키 저장") {
            let saved = assistant.provider == .claude ? assistant.saveClaudeKey(key) : caption.saveDirectAPIKey(key)
            if saved {
                key = ""
                problem = nil
            } else {
                problem = "저장하지 못했습니다. 공백 없이 키 전체를 넣어 주세요."
            }
        }
        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
    }
}
