import SwiftUI
import UniformTypeIdentifiers

/// 프로젝트 목록: 열기, 새로 만들기, 파일 앱에서 가져오기(폴더·zip), 이름 바꾸기, 복제, 지우기
struct PythonProjectsView: View {
    @Bindable var workspace: PythonWorkspace
    @Bindable var runtime: PythonRuntime
    @Environment(\.dismiss) private var dismiss

    @State private var request: Request?
    @State private var name = ""
    @State private var confirmDelete: PythonProject?
    @State private var importing = false
    @State private var importBusy = false
    @State private var problem: String?

    enum Request: Identifiable {
        case create(PythonTemplate)
        case rename(PythonProject)

        var id: String {
            switch self {
            case .create(let template): "create:\(template.rawValue)"
            case .rename(let project): "rename:\(project.id)"
            }
        }

        var title: String {
            switch self {
            case .create(let template): "새 프로젝트 · \(template.title)"
            case .rename(let project): "'\(project.name)' 이름 바꾸기"
            }
        }
    }

    var body: some View {
        List {
            Section {
                if workspace.projects.isEmpty {
                    Text("아직 없습니다. 아래에서 새로 만들거나 가져오세요.").foregroundStyle(.secondary)
                }
                ForEach(workspace.projects) { project in
                    Button {
                        workspace.open(project)
                        dismiss()
                    } label: {
                        row(project)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(project) }
                    .swipeActions {
                        Button("지우기", role: .destructive) { confirmDelete = project }
                            .disabled(isRunning(project))
                        Button("이름 바꾸기") { ask(.rename(project)) }
                            .disabled(isRunning(project))
                    }
                }
            } header: {
                Text("프로젝트 \(workspace.projects.count)개")
            } footer: {
                Text("프로젝트 하나가 파일 앱의 LAena › Python 안 폴더 하나입니다. Mac에서 만든 프로젝트 폴더를 거기에 넣어도 여기에 보여요.")
            }

            Section("새로 만들기") {
                ForEach(PythonTemplate.allCases) { template in
                    Button {
                        ask(.create(template))
                    } label: {
                        Label(template.title, systemImage: template.symbol)
                    }
                }
            }

            Section {
                Button {
                    problem = nil
                    importing = true
                } label: {
                    Label("파일 앱에서 가져오기 (폴더·zip·.py)", systemImage: "square.and.arrow.down")
                }
                .disabled(importBusy)
                if importBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("가져오는 중…")
                    }
                    .foregroundStyle(.secondary)
                }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("불러오기")
            } footer: {
                Text("고른 폴더나 zip을 복사해 새 프로젝트로 만듭니다. GitHub에서 받은 zip도 되고, .git·가상환경(venv)·캐시 폴더는 빼고 가져와요. .py 파일 하나를 고르면 그 파일로 프로젝트를 만듭니다.")
            }
        }
        .navigationTitle("프로젝트")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("완료") { dismiss() }
            }
        }
        .onAppear { workspace.refresh() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .zip, .pythonScript]) { result in
            switch result {
            case .success(let url): importProject(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .alert(Text(request?.title ?? ""),
               isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
               presenting: request) { request in
            TextField("이름", text: $name)
                .autocorrectionDisabled()
            Button(request.isCreate ? "만들기" : "바꾸기") { commit(request) }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog("'\(confirmDelete?.name ?? "")' 프로젝트의 파일 \(confirmDelete?.fileCount ?? 0)개와 이 프로젝트만 쓰는 비밀 값을 지울까요? 되돌릴 수 없습니다.",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("지우기", role: .destructive) {
                if let project = confirmDelete { workspace.deleteProject(project) }
            }
        }
    }

    private func row(_ project: PythonProject) -> some View {
        let isCurrent = project.id == workspace.current?.id
        return HStack(spacing: 12) {
            Image(systemName: isCurrent ? "folder.fill" : "folder")
                .font(.title3)
                .foregroundStyle(LAenaModule.python.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).foregroundStyle(.primary)
                Text(details(project)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isRunning(project) {
                Label("실행 중", systemImage: "play.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if isCurrent {
                Image(systemName: "checkmark").foregroundStyle(.tint)
                    .accessibilityLabel("열려 있음")
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func menu(_ project: PythonProject) -> some View {
        Button("이름 바꾸기", systemImage: "pencil") { ask(.rename(project)) }
            .disabled(isRunning(project))
        Button("복제", systemImage: "plus.square.on.square") { workspace.duplicateProject(project) }
        Button("지우기", systemImage: "trash", role: .destructive) { confirmDelete = project }
            .disabled(isRunning(project))
    }

    private func details(_ project: PythonProject) -> String {
        var parts = ["파일 \(project.fileCount)개", "시작 \(project.main)"]
        if let modified = project.modified {
            parts.append(modified.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private func isRunning(_ project: PythonProject) -> Bool {
        runtime.runningFolder.map { PythonWorkspace.isSame($0, project.url) } ?? false
    }

    private func ask(_ next: Request) {
        switch next {
        case .create(let template): name = template.defaultName
        case .rename(let project): name = project.name
        }
        request = next
    }

    private func commit(_ request: Request) {
        switch request {
        case .create(let template):
            if workspace.createProject(named: name, template: template) != nil { dismiss() }
        case .rename(let project):
            _ = workspace.renameProject(project, to: name)
        }
    }

    private func importProject(_ url: URL) {
        importBusy = true
        problem = nil
        Task {
            problem = await workspace.importProject(from: url, runtime: runtime)
            importBusy = false
            if problem == nil { dismiss() }
        }
    }
}

private extension PythonProjectsView.Request {
    var isCreate: Bool {
        if case .create = self { return true }
        return false
    }
}
