import Foundation
import Observation

/// 코딩 도우미가 쓰는 AI 회사
enum PythonAIProvider: String, CaseIterable, Identifiable {
    case gemini, claude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: "Gemini"
        case .claude: "Claude"
        }
    }
}

enum PythonClaudeModel: String, CaseIterable, Identifiable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .opus: "Claude Opus 5.5"
        case .sonnet: "Claude Sonnet 5.5"
        case .haiku: "Claude Haiku 5.5"
        }
    }

    var pickerTitle: String {
        switch self {
        case .opus: "Claude Opus 5.5 · 가장 똑똑함"
        case .sonnet: "Claude Sonnet 5.5 · 빠르고 저렴"
        case .haiku: "Claude Haiku 5.5 · 가장 빠르고 저렴"
        }
    }

    /// 안전 분류기가 거절하면 서버가 다른 모델로 다시 돌림 (Haiku는 대체 모델이 없음)
    var usesFallback: Bool { self != .haiku }
}

/// 대화 한 줄
struct PythonAssistantMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }

    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
    /// 사용자가 같이 보낸 콘솔 출력
    var attachment: String?
    /// AI가 이번 차례에 바꾼 파일 (되돌리기용으로 바꾸기 전 내용도 둠)
    var changes: [PythonFileChange] = []
    /// AI가 한 일 (파일 목록 봄, 읽음 등)
    var activity: [String] = []
    var error: String?
    /// 답한 모델
    var model: String?
}

struct PythonFileChange: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 프로젝트 폴더 기준 경로
    var path: String
    /// nil이면 이번에 새로 만든 파일
    var before: String?
    var after: String
    var reverted = false

    var isNew: Bool { before == nil }

    /// 늘어나거나 줄어든 줄 수 (대략)
    var lineDelta: Int {
        Self.lines(after) - Self.lines(before ?? "")
    }

    private static func lines(_ text: String) -> Int {
        text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
    }
}

/// Python 프로젝트 안에서 코드를 쓰고 파일을 만들어 주는 AI 도우미.
///
/// 사용자가 고른 회사(Gemini·Claude)의 API를 iPad에서 바로 부르고, AI가 도구(list_files·read_file·write_file·edit_file)로
/// 프로젝트 파일을 직접 읽고 씁니다. 대화는 프로젝트마다 따로 저장되고, AI가 바꾼 파일은 답마다 되돌릴 수 있습니다.
@MainActor
@Observable
final class PythonAssistant {
    static let shared = PythonAssistant()

    var provider: PythonAIProvider {
        didSet { UserDefaults.standard.set(provider.rawValue, forKey: Keys.provider) }
    }
    var claudeModel: PythonClaudeModel {
        didSet { UserDefaults.standard.set(claudeModel.rawValue, forKey: Keys.claudeModel) }
    }
    var geminiModel: GalleryDirectAnalysis.Model {
        didSet { UserDefaults.standard.set(geminiModel.rawValue, forKey: Keys.geminiModel) }
    }
    /// 다음 질문에 콘솔 마지막 출력을 같이 보냄 (에러를 고쳐 달라고 할 때)
    var attachConsole = false

    private(set) var hasClaudeKey: Bool
    /// 프로젝트 id → 대화
    private(set) var conversations: [String: [PythonAssistantMessage]] = [:]
    /// 지금 AI가 일하는 프로젝트
    private(set) var runningProject: String?
    /// 지금 하는 일 (생각하는 중, main.py 쓰는 중 …)
    private(set) var status: String?

    @ObservationIgnored private var task: Task<Void, Never>?

    /// API 주소. 테스트에서만 바꿈
    nonisolated(unsafe) static var claudeBaseURL = URL(string: "https://api.anthropic.com")!
    nonisolated(unsafe) static var geminiBaseURL = URL(string: "https://generativelanguage.googleapis.com")!

    /// Gallery의 'API 직접 분석'과 같은 키를 씀
    static let geminiKeyAccount = GalleryCaptionClient.geminiKeyAccount
    private static let claudeKeyAccount = "python.ai.anthropic"

    private enum Keys {
        static let provider = "python.ai.provider"
        static let claudeModel = "python.ai.claudeModel"
        static let geminiModel = "python.ai.geminiModel"
    }

    /// 한 번의 질문에 AI가 도구를 부를 수 있는 최대 횟수
    private static let maxSteps = 30
    /// API로 다시 보내는 지난 대화 수
    private static let historyLimit = 24
    private static let maxReadCharacters = 200_000
    private static let maxWriteBytes = 1_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 900
        return URLSession(configuration: configuration)
    }()

    private static let folder = URL.applicationSupportDirectory
        .appending(path: "Python", directoryHint: .isDirectory)
        .appending(path: "assistant", directoryHint: .isDirectory)

    private init() {
        let defaults = UserDefaults.standard
        provider = PythonAIProvider(rawValue: defaults.string(forKey: Keys.provider) ?? "") ?? .gemini
        claudeModel = PythonClaudeModel(rawValue: defaults.string(forKey: Keys.claudeModel) ?? "") ?? .opus
        geminiModel = GalleryDirectAnalysis.Model(rawValue: defaults.string(forKey: Keys.geminiModel) ?? "") ?? .hydrogen
        hasClaudeKey = KeychainStore.load(account: Self.claudeKeyAccount) != nil
    }

    var modelTitle: String {
        provider == .claude ? claudeModel.title : geminiModel.title
    }

    // MARK: 키

    func saveClaudeKey(_ value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: \.isWhitespace),
              KeychainStore.save(key, account: Self.claudeKeyAccount) else { return false }
        hasClaudeKey = true
        return true
    }

    func removeClaudeKey() {
        KeychainStore.delete(account: Self.claudeKeyAccount)
        hasClaudeKey = false
    }

    // MARK: 대화

    /// 프로젝트를 열 때 저장된 대화를 읽어 둠
    func load(_ projectID: String) {
        guard conversations[projectID] == nil else { return }
        let url = Self.file(for: projectID)
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([PythonAssistantMessage].self, from: data) {
            conversations[projectID] = saved
        } else {
            conversations[projectID] = []
        }
    }

    func messages(for projectID: String?) -> [PythonAssistantMessage] {
        projectID.flatMap { conversations[$0] } ?? []
    }

    func isRunning(_ projectID: String?) -> Bool {
        projectID != nil && runningProject == projectID
    }

    /// 새 대화 (파일은 그대로)
    func clear(_ projectID: String) {
        guard runningProject != projectID else { return }
        conversations[projectID] = []
        try? FileManager.default.removeItem(at: Self.file(for: projectID))
    }

    /// 프로젝트를 지울 때
    func forget(_ projectID: String) {
        conversations[projectID] = nil
        try? FileManager.default.removeItem(at: Self.file(for: projectID))
    }

    func stop() {
        task?.cancel()
    }

    // MARK: 보내기

    func send(_ raw: String, project: PythonProject, workspace: PythonWorkspace, runtime: PythonRuntime) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, runningProject == nil else { return }
        let key: String
        switch provider {
        case .claude:
            guard let saved = KeychainStore.load(account: Self.claudeKeyAccount) else { return }
            key = saved
        case .gemini:
            guard let saved = KeychainStore.load(account: Self.geminiKeyAccount) else { return }
            key = saved
        }
        workspace.editor.save()
        load(project.id)

        let earlier = conversations[project.id] ?? []
        let console = attachConsole ? Self.consoleText(runtime) : nil
        attachConsole = false
        append(PythonAssistantMessage(role: .user, text: text, attachment: console), to: project.id)
        let answerID = UUID()
        append(PythonAssistantMessage(id: answerID, role: .assistant, text: "", model: modelTitle), to: project.id)

        let provider = provider
        let claudeModel = claudeModel
        let geminiModel = geminiModel
        let projectID = project.id
        let root = project.url
        runningProject = projectID
        status = "생각하는 중…"

        task = Task { [weak self] in
            guard let self else { return }
            let packages = await runtime.installedPackages().map { "\($0.name) \($0.version)" }
            let context = self.contextText(project: project, workspace: workspace, packages: packages, console: console)
            var history = Self.history(earlier)
            history.append(Turn(role: .user, text: text + "\n\n" + context))
            let job = Job(projectID: projectID, messageID: answerID, root: root, workspace: workspace)
            do {
                switch provider {
                case .claude:
                    try await self.runClaude(key: key, model: claudeModel, history: history, job: job)
                case .gemini:
                    try await self.runGemini(key: key, model: geminiModel, history: history, job: job)
                }
            } catch is CancellationError {
                self.update(job) { $0.error = "중지했습니다." }
            } catch let error as URLError where error.code == .cancelled {
                self.update(job) { $0.error = "중지했습니다." }
            } catch {
                self.update(job) { $0.error = error.localizedDescription }
            }
            workspace.refresh()
            self.runningProject = nil
            self.status = nil
            self.task = nil
            self.save(projectID)
        }
    }

    /// AI가 이 답에서 바꾼 파일을 바꾸기 전으로 되돌림
    func revert(_ messageID: UUID, projectID: String, workspace: PythonWorkspace) {
        guard runningProject != projectID,
              let root = workspace.projects.first(where: { $0.id == projectID })?.url,
              let index = conversations[projectID]?.firstIndex(where: { $0.id == messageID }) else { return }
        workspace.editor.save()
        var message = conversations[projectID]![index]
        for position in message.changes.indices.reversed() where !message.changes[position].reverted {
            let change = message.changes[position]
            let url = root.appending(path: change.path)
            if let before = change.before {
                try? before.write(to: url, atomically: true, encoding: .utf8)
                workspace.editor.reload(url)
            } else {
                workspace.editor.closeIfInside(url)
                try? FileManager.default.removeItem(at: url)
                Self.removeEmptyFolders(above: url, root: root)
            }
            message.changes[position].reverted = true
        }
        conversations[projectID]![index] = message
        save(projectID)
        workspace.refresh()
    }

    /// 새로 만든 파일을 지운 뒤 비어 버린 폴더도 지움 (프로젝트 폴더 바로 아래까지)
    private static func removeEmptyFolders(above file: URL, root: URL) {
        var folder = file.deletingLastPathComponent()
        let fm = FileManager.default
        while let path = PythonWorkspace.relativePath(folder, in: root), !path.isEmpty {
            let items = (try? fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? ["?"]
            guard items.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? fm.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
    }

    // MARK: Claude

    private struct Turn {
        enum Role { case user, assistant }
        var role: Role
        var text: String
    }

    private struct Job {
        var projectID: String
        var messageID: UUID
        var root: URL
        var workspace: PythonWorkspace
    }

    private func runClaude(key: String, model: PythonClaudeModel, history: [Turn], job: Job) async throws {
        var messages: [[String: Any]] = history.map {
            ["role": $0.role == .user ? "user" : "assistant", "content": $0.text]
        }
        let tools: [[String: Any]] = Self.tools.map { tool in
            var properties: [String: Any] = [:]
            for parameter in tool.parameters {
                properties[parameter.name] = ["type": "string", "description": parameter.description]
            }
            return ["name": tool.name, "description": tool.description,
                    "input_schema": ["type": "object", "properties": properties,
                                     "required": tool.parameters.map(\.name)]]
        }
        for _ in 0..<Self.maxSteps {
            try Task.checkCancellation()
            status = "생각하는 중…"
            var body: [String: Any] = [
                "model": model.rawValue,
                "max_tokens": 16000,
                "system": Self.systemPrompt,
                "messages": messages,
                "tools": tools,
                // 생각은 기본으로 켜져 있음 (adaptive). 코딩이라 깊이는 high
                "output_config": ["effort": "high"],
                // 도구를 여러 번 부르는 동안 앞부분을 캐시해 요금과 시간을 줄임
                "cache_control": ["type": "ephemeral"],
            ]
            var request = URLRequest(url: Self.claudeBaseURL.appending(path: "v1/messages"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            if model.usesFallback {
                // 안전 분류기가 거절하면 같은 요청을 Anthropic이 권하는 다른 모델로 다시 돌림
                body["fallbacks"] = "default"
                request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let reply = try await post(request, provider: .claude)
            let stop = reply["stop_reason"] as? String
            // 거절이면 내용(잘린 도구 호출일 수 있음)을 쓰지 않음
            if stop == "refusal" { throw Failure.refused }
            let content = reply["content"] as? [[String: Any]] ?? []
            let text = content.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined()
            addText(text, job: job)
            let calls = content.filter { $0["type"] as? String == "tool_use" }
            if calls.isEmpty {
                if stop == "max_tokens" { throw Failure.truncated }
                if stop == "model_context_window_exceeded" { throw Failure.contextFull }
                return
            }
            // 받은 내용은 그대로 다시 보냄 (생각·대체 모델 표시 블록 포함)
            messages.append(["role": "assistant", "content": content])
            var results: [[String: Any]] = []
            for call in calls {
                let id = call["id"] as? String ?? ""
                let name = call["name"] as? String ?? ""
                let input = call["input"] as? [String: Any] ?? [:]
                let (output, failed) = stop == "max_tokens"
                    ? (Self.truncatedToolNote, true)
                    : execute(name, input, job: job)
                var result: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": output]
                if failed { result["is_error"] = true }
                results.append(result)
            }
            messages.append(["role": "user", "content": results])
        }
        throw Failure.tooManySteps
    }

    // MARK: Gemini

    private func runGemini(key: String, model: GalleryDirectAnalysis.Model, history: [Turn], job: Job) async throws {
        var contents: [[String: Any]] = history.map {
            ["role": $0.role == .user ? "user" : "model", "parts": [["text": $0.text]]]
        }
        let declarations: [[String: Any]] = Self.tools.map { tool in
            var declaration: [String: Any] = ["name": tool.name, "description": tool.description]
            if !tool.parameters.isEmpty {
                var properties: [String: Any] = [:]
                for parameter in tool.parameters {
                    properties[parameter.name] = ["type": "STRING", "description": parameter.description]
                }
                declaration["parameters"] = ["type": "OBJECT", "properties": properties,
                                             "required": tool.parameters.map(\.name)]
            }
            return declaration
        }
        for _ in 0..<Self.maxSteps {
            try Task.checkCancellation()
            status = "생각하는 중…"
            var request = URLRequest(url: Self.geminiBaseURL.appending(path: "v1beta/models/\(model.rawValue):generateContent"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "systemInstruction": ["parts": [["text": Self.systemPrompt]]],
                "contents": contents,
                "tools": [["functionDeclarations": declarations]],
            ])

            let reply = try await post(request, provider: .gemini)
            if let feedback = reply["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil {
                throw Failure.refused
            }
            let candidate = (reply["candidates"] as? [[String: Any]])?.first ?? [:]
            let finish = candidate["finishReason"] as? String ?? ""
            if ["SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII"].contains(finish) { throw Failure.refused }
            var content = candidate["content"] as? [String: Any] ?? [:]
            let parts = content["parts"] as? [[String: Any]] ?? []
            let text = parts.filter { ($0["thought"] as? Bool) != true }
                .compactMap { $0["text"] as? String }.joined()
            addText(text, job: job)
            let calls = parts.compactMap { $0["functionCall"] as? [String: Any] }
            if calls.isEmpty {
                if finish == "MALFORMED_FUNCTION_CALL" { throw Failure.malformedCall }
                if finish == "MAX_TOKENS" { throw Failure.truncated }
                return
            }
            // 받은 내용(생각 서명 포함)을 그대로 다시 보냄
            content["role"] = "model"
            contents.append(content)
            var responses: [[String: Any]] = []
            for call in calls {
                let name = call["name"] as? String ?? ""
                let input = call["args"] as? [String: Any] ?? [:]
                let (output, failed) = finish == "MAX_TOKENS"
                    ? (Self.truncatedToolNote, true)
                    : execute(name, input, job: job)
                var response: [String: Any] = ["name": name,
                                               "response": failed ? ["error": output] : ["result": output]]
                if let id = call["id"] { response["id"] = id }
                responses.append(["functionResponse": response])
            }
            contents.append(["role": "user", "parts": responses])
        }
        throw Failure.tooManySteps
    }

    // MARK: 도구

    private struct Tool {
        struct Parameter {
            var name: String
            var description: String
        }
        var name: String
        var description: String
        var parameters: [Parameter]
    }

    private static let tools: [Tool] = [
        Tool(name: "list_files",
             description: "프로젝트의 파일 목록(경로와 줄 수)을 돌려줍니다. 어떤 파일이 있는지 확인할 때 부르세요.",
             parameters: []),
        Tool(name: "read_file",
             description: "프로젝트 파일 하나의 내용을 그대로 돌려줍니다. 파일을 고치기 전, 또는 코드에 대한 질문에 답하기 전에 부르세요.",
             parameters: [.init(name: "path", description: "프로젝트 폴더 기준 경로 (예: main.py, cogs/music.py)")]),
        Tool(name: "write_file",
             description: "파일을 새로 만들거나 내용 전체를 바꿉니다. 필요한 하위 폴더는 자동으로 만듭니다. 새 파일을 만들거나 파일 대부분을 바꿀 때 부르세요.",
             parameters: [.init(name: "path", description: "프로젝트 폴더 기준 경로 (예: main.py, cogs/music.py)"),
                          .init(name: "content", description: "파일 전체 내용")]),
        Tool(name: "edit_file",
             description: "기존 파일에서 old_text와 정확히 같은 부분 한 곳을 new_text로 바꿉니다. old_text는 파일에서 딱 한 번만 나와야 하므로 앞뒤 줄을 넉넉히 넣으세요. 작은 수정에 부르세요.",
             parameters: [.init(name: "path", description: "프로젝트 폴더 기준 경로"),
                          .init(name: "old_text", description: "바꿀 부분 (공백·들여쓰기까지 파일과 똑같이)"),
                          .init(name: "new_text", description: "새 내용")]),
    ]

    private static let truncatedToolNote = "답이 출력 한도에 걸려 잘려서 이 도구를 실행하지 않았습니다. 파일을 더 작은 여러 파일로 나누거나 edit_file로 나눠서 다시 시도하세요."

    /// 도구 하나 실행. (AI에게 돌려줄 글, 실패했는지)
    private func execute(_ name: String, _ input: [String: Any], job: Job) -> (String, Bool) {
        let string = { (key: String) in input[key] as? String }
        do {
            switch name {
            case "list_files":
                status = "파일 목록 보는 중…"
                note("파일 목록을 봤습니다", job: job)
                let listing = Self.listing(job.root)
                return (listing.isEmpty ? "(파일 없음)" : listing, false)

            case "read_file":
                let (url, path) = try resolve(string("path"), root: job.root)
                status = "\(path) 읽는 중…"
                guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                    throw ToolError("\(path) 파일이 없습니다. list_files로 경로를 확인하세요.")
                }
                guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                    throw ToolError("\(path)는 글자 파일이 아니라 읽을 수 없습니다.")
                }
                note("\(path) 읽음", job: job)
                if text.count > Self.maxReadCharacters {
                    return (String(text.prefix(Self.maxReadCharacters))
                            + "\n\n[파일이 길어 앞 \(Self.maxReadCharacters)자만 보냈습니다. 전체 \(text.count)자]", false)
                }
                return (text, false)

            case "write_file":
                let (url, path) = try resolve(string("path"), root: job.root)
                guard let content = string("content") else { throw ToolError("content가 없습니다.") }
                guard content.utf8.count <= Self.maxWriteBytes else { throw ToolError("파일이 너무 큽니다 (1MB까지).") }
                status = "\(path) 쓰는 중…"
                let before = try currentText(url, job: job)
                try write(content, to: url, job: job)
                record(path: path, before: before, after: content, job: job)
                return (before == nil ? "\(path)를 새로 만들었습니다." : "\(path)를 저장했습니다.", false)

            case "edit_file":
                let (url, path) = try resolve(string("path"), root: job.root)
                guard let old = string("old_text"), !old.isEmpty else { throw ToolError("old_text가 비어 있습니다.") }
                let new = string("new_text") ?? ""
                guard let before = try currentText(url, job: job) else {
                    throw ToolError("\(path) 파일이 없습니다. 새 파일은 write_file로 만드세요.")
                }
                let count = before.components(separatedBy: old).count - 1
                guard count > 0 else {
                    throw ToolError("\(path)에서 old_text를 찾지 못했습니다. read_file로 지금 내용을 다시 확인하세요.")
                }
                guard count == 1 else {
                    throw ToolError("old_text가 \(path)에 \(count)번 나옵니다. 앞뒤 줄을 더 넣어 한 곳만 가리키게 하세요.")
                }
                status = "\(path) 고치는 중…"
                let after = before.replacingOccurrences(of: old, with: new)
                try write(after, to: url, job: job)
                record(path: path, before: before, after: after, job: job)
                return ("\(path)를 고쳤습니다.", false)

            default:
                throw ToolError("\(name)라는 도구는 없습니다.")
            }
        } catch let error as ToolError {
            return (error.message, true)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private struct ToolError: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    /// AI가 준 경로를 프로젝트 안 파일로 바꿈 (밖으로 나가거나 숨김 파일이면 거절)
    private func resolve(_ raw: String?, root: URL) throws -> (URL, String) {
        var path = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/") else {
            throw ToolError("경로는 프로젝트 폴더 기준 파일 경로로 주세요 (예: main.py).")
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != ".." && !$0.hasPrefix(".") }) else {
            throw ToolError("\(path): 프로젝트 밖이나 숨김 파일은 다룰 수 없습니다.")
        }
        let url = root.appending(path: path)
        guard PythonWorkspace.relativePath(url, in: root) != nil else {
            throw ToolError("\(path): 프로젝트 밖은 다룰 수 없습니다.")
        }
        return (url, path)
    }

    /// 파일의 지금 내용 (없으면 nil). 편집기에서 고치던 내용은 먼저 저장
    private func currentText(_ url: URL, job: Job) throws -> String? {
        if job.workspace.editor.file.map({ PythonWorkspace.isSame($0, url) }) == true { job.workspace.editor.save() }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &folder) else { return nil }
        guard !folder.boolValue else { throw ToolError("같은 이름의 폴더가 있습니다.") }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            throw ToolError("글자 파일이 아니라 바꿀 수 없습니다.")
        }
        return text
    }

    private func write(_ text: String, to url: URL, job: Job) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        job.workspace.editor.reload(url)
        job.workspace.refresh()
    }

    // MARK: 기록

    private func record(path: String, before: String?, after: String, job: Job) {
        update(job) { message in
            // 한 답에서 같은 파일을 여러 번 바꾸면 하나로 (처음 내용은 그대로 둠)
            if let index = message.changes.firstIndex(where: { $0.path == path && !$0.reverted }) {
                message.changes[index].after = after
            } else {
                message.changes.append(PythonFileChange(path: path, before: before, after: after))
            }
        }
    }

    private func note(_ text: String, job: Job) {
        update(job) { message in
            if message.activity.last != text { message.activity.append(text) }
        }
    }

    private func addText(_ text: String, job: Job) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(job) { message in
            message.text = message.text.isEmpty ? trimmed : message.text + "\n\n" + trimmed
        }
    }

    private func update(_ job: Job, _ change: (inout PythonAssistantMessage) -> Void) {
        guard let index = conversations[job.projectID]?.firstIndex(where: { $0.id == job.messageID }) else { return }
        change(&conversations[job.projectID]![index])
        save(job.projectID)
    }

    private func append(_ message: PythonAssistantMessage, to projectID: String) {
        conversations[projectID, default: []].append(message)
        save(projectID)
    }

    private func save(_ projectID: String) {
        guard let messages = conversations[projectID] else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(messages) else { return }
        try? data.write(to: Self.file(for: projectID), options: .atomic)
    }

    private static func file(for projectID: String) -> URL {
        folder.appending(path: "\(projectID).json")
    }

    // MARK: 보낼 내용

    private static let systemPrompt = """
        당신은 iPad 앱 LAena의 Python 코딩 도우미입니다. 사용자의 Python 프로젝트(폴더 하나) 안에서 코드를 쓰고, 파일을 만들고 고칩니다.

        실행 환경:
        - iPadOS 안에 들어 있는 CPython 3.12입니다. 사용자가 ▶를 누르면 프로젝트의 시작 파일이 프로젝트 폴더를 작업 폴더로 삼아 실행되고, 출력은 앱 아래 콘솔에 나옵니다. 같은 프로젝트의 다른 .py 파일은 import로 불러 쓸 수 있습니다.
        - pip로는 순수 Python 패키지만 설치됩니다. numpy, pandas, Pillow, lxml처럼 C 확장이 필요한 패키지는 쓸 수 없으니 표준 라이브러리나 순수 Python 대안을 쓰세요. 새 패키지가 필요하면 requirements.txt에 적고, 사용자에게 왼쪽 '패키지'에서 'requirements.txt 설치'를 누르라고 알려 주세요.
        - subprocess, multiprocessing, os.fork, tkinter 같은 GUI는 쓸 수 없고, input()으로 키보드 입력을 받을 수 없습니다 (EOFError).
        - 토큰과 API 키는 코드에 직접 쓰지 말고 os.environ["이름"]으로 읽으세요. 값은 사용자가 왼쪽 '비밀 값'에 넣습니다.
        - LAena가 화면에 떠 있는 동안만 실행됩니다. 디스코드 봇처럼 오래 도는 코드는 asyncio로 쓰세요.

        일하는 방식:
        - 파일을 만들거나 고칠 때는 반드시 write_file 또는 edit_file 도구를 쓰세요. 답에 파일 전체 코드를 다시 붙이지 마세요.
        - 있는 파일을 고치기 전에는 read_file로 지금 내용을 먼저 읽으세요. 작은 수정은 edit_file, 새 파일이나 큰 변경은 write_file을 쓰세요.
        - 사용자가 설명이나 질문만 하면 파일을 바꾸지 말고 답만 하세요.
        - 시작 파일을 바꿔야 하면 사용자에게 파일을 길게 눌러 '시작 파일로 지정'하라고 알려 주세요.
        - 일을 마치면 무엇을 만들거나 바꿨는지, 어떻게 실행하는지 한국어로 짧게 알려 주세요.
        - 사용자 메시지 끝의 [지금 프로젝트 상황]은 LAena가 자동으로 붙인 정보입니다.
        """

    private func contextText(project: PythonProject, workspace: PythonWorkspace,
                             packages: [String], console: String?) -> String {
        var lines = ["[지금 프로젝트 상황]",
                     "프로젝트: \(project.name)",
                     "시작 파일: \(project.main)"]
        if let file = workspace.editor.file, let path = PythonWorkspace.relativePath(file, in: project.url), !path.isEmpty {
            lines.append("사용자가 지금 열어 둔 파일: \(path)")
        }
        let listing = Self.listing(project.url)
        lines.append("파일 목록:\n" + (listing.isEmpty ? "(파일 없음)" : listing))
        lines.append("설치된 패키지: " + (packages.isEmpty ? "없음" : packages.joined(separator: ", ")))
        if let console {
            lines.append("콘솔 마지막 출력:\n```\n\(console)\n```")
        }
        return lines.joined(separator: "\n")
    }

    /// 지난 대화를 API에 보낼 차례로 (user·assistant가 번갈아, user로 시작)
    private static func history(_ messages: [PythonAssistantMessage]) -> [Turn] {
        var turns: [Turn] = []
        for message in messages.suffix(historyLimit) {
            var text = message.text
            if message.role == .user, let attachment = message.attachment {
                text += "\n\n(이때 같이 보낸 콘솔 출력)\n```\n\(attachment.suffix(3000))\n```"
            }
            if message.role == .assistant {
                let changed = message.changes.map { change in
                    change.path + (change.reverted ? " (사용자가 되돌림)" : change.isNew ? " (새로 만듦)" : " (고침)")
                }
                if !changed.isEmpty { text += "\n\n[이 답에서 바꾼 파일: \(changed.joined(separator: ", "))]" }
                if let error = message.error, text.isEmpty { text = "[답하지 못함: \(error)]" }
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let role: Turn.Role = message.role == .user ? .user : .assistant
            if let last = turns.last, last.role == role {
                turns[turns.count - 1].text += "\n\n" + text
            } else {
                turns.append(Turn(role: role, text: text))
            }
        }
        while turns.first?.role == .assistant { turns.removeFirst() }
        // 다음에 붙일 새 질문과 이어지지 않게 마지막은 assistant여야 함
        if turns.last?.role == .user { turns.removeLast() }
        return turns
    }

    /// 프로젝트 파일 목록 (경로 · 줄 수), 숨김·캐시·가상환경은 뺌
    private static func listing(_ root: URL) -> String {
        let skipped: Set<String> = ["__pycache__", "venv", ".venv", "node_modules"]
        var lines: [String] = []
        func walk(_ folder: URL) {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                                      options: [.skipsHiddenFiles])) ?? []
            for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                guard lines.count < 300, !skipped.contains(item.lastPathComponent) else { continue }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if values?.isDirectory == true {
                    walk(item)
                } else if let path = PythonWorkspace.relativePath(item, in: root) {
                    let size = values?.fileSize ?? 0
                    if size > 1_000_000 {
                        lines.append("- \(path) (큰 파일)")
                    } else if let data = try? Data(contentsOf: item), let text = String(data: data, encoding: .utf8) {
                        let count = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
                        lines.append("- \(path) (\(count)줄)")
                    } else {
                        lines.append("- \(path) (글자 파일 아님)")
                    }
                }
            }
        }
        walk(root)
        return lines.joined(separator: "\n")
    }

    private static func consoleText(_ runtime: PythonRuntime) -> String {
        let text = runtime.lines.suffix(80).map(\.text).joined(separator: "\n")
        return String(text.suffix(6000))
    }

    // MARK: 네트워크

    private func post(_ request: URLRequest, provider: PythonAIProvider) async throws -> [String: Any] {
        let (data, response) = try await Self.session.data(for: request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let error = json["error"] as? [String: Any]
            let message = error?["message"] as? String
            let details = (error?["details"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
            throw Failure.http(provider: provider, status: status, message: message,
                               invalidKey: details.contains("API_KEY_INVALID"))
        }
        return json
    }

    enum Failure: LocalizedError {
        case http(provider: PythonAIProvider, status: Int, message: String?, invalidKey: Bool)
        case refused, truncated, contextFull, malformedCall, tooManySteps

        var errorDescription: String? {
            switch self {
            case .http(let provider, let status, let message, let invalidKey):
                let name = provider.title
                if invalidKey || status == 401 { return "\(name) API 키가 잘못됐습니다. AI 설정에서 키를 확인하세요." }
                switch status {
                case 403: return "\(name) API 키에 이 모델을 쓸 권한이 없습니다. (\(message ?? "403"))"
                case 404: return "선택한 \(name) 모델을 쓸 수 없습니다. AI 설정에서 다른 모델을 골라 보세요."
                case 429: return "\(name) API 요청 한도에 걸렸습니다. 잠시 뒤 다시 시도하세요."
                case 500...599: return "\(name) 서버가 바쁘거나 문제가 있습니다. 잠시 뒤 다시 시도하세요. (\(status))"
                default: return "\(name) 요청에 실패했습니다 (\(status))" + (message.map { ": \($0)" } ?? "")
                }
            case .refused: return "AI가 이 요청에 답하지 않았습니다."
            case .truncated: return "답이 너무 길어 잘렸습니다. 일을 더 작게 나눠서 부탁해 보세요."
            case .contextFull: return "대화가 너무 길어졌습니다. 위쪽 메뉴에서 새 대화를 시작하세요."
            case .malformedCall: return "AI가 도구를 잘못 불렀습니다. 다시 시도해 보세요."
            case .tooManySteps: return "작업 단계가 너무 많아 멈췄습니다. 이어서 하려면 '계속해 줘'라고 보내세요."
            }
        }
    }
}
