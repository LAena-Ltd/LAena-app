import Foundation
import Observation

/// 프로젝트 하나 = Documents/Python 안의 폴더 하나 (파일 앱의 LAena › Python › 이름).
/// 설정(id, 시작 파일)은 폴더 안 숨김 파일 `.laena.json`에 있어서 폴더째 Mac으로 옮겨도 따라갑니다.
struct PythonProject: Identifiable, Hashable {
    let id: String
    let url: URL
    /// ▶로 실행할 파일 (프로젝트 폴더 기준 경로)
    var main: String
    var fileCount: Int
    var modified: Date?

    var name: String { url.lastPathComponent }
    var mainURL: URL { url.appending(path: main) }
}

/// 프로젝트 안의 파일·폴더 (폴더면 children이 있음)
struct PythonFileNode: Identifiable, Hashable {
    let url: URL
    var children: [PythonFileNode]?

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isFolder: Bool { children != nil }
}

/// 새 프로젝트의 처음 모양
enum PythonTemplate: String, CaseIterable, Identifiable {
    case empty, hello, discordBot

    var id: String { rawValue }

    var title: String {
        switch self {
        case .empty: "빈 프로젝트"
        case .hello: "Hello 예제"
        case .discordBot: "디스코드 봇"
        }
    }

    var symbol: String {
        switch self {
        case .empty: "doc"
        case .hello: "hand.wave"
        case .discordBot: "bubble.left.and.bubble.right"
        }
    }

    var defaultName: String {
        switch self {
        case .empty: "새 프로젝트"
        case .hello: "Hello"
        case .discordBot: "디스코드 봇"
        }
    }

    var files: [(String, String)] {
        switch self {
        case .empty:
            [("main.py", """
            # 새 프로젝트입니다. 위쪽 ▶를 누르면 시작 파일(main.py)부터 실행됩니다.
            # 같은 프로젝트의 다른 .py 파일은 import로 불러 쓸 수 있어요.

            print("Hello!")

            """)]
        case .hello:
            [("main.py", """
            # LAena Python 예제 프로젝트
            # 위쪽 ▶를 누르면 시작 파일(main.py)이 실행되고, 아래 콘솔에 결과가 나옵니다.
            # 같은 프로젝트의 utils.py를 import로 불러 씁니다.
            import platform
            import sys

            from utils import countdown, greet

            print(greet("iPad"))
            print("Python", sys.version.split()[0], "·", platform.platform())
            countdown(5)
            print("끝! 실행 중에 ■를 누르면 스크립트를 멈춥니다.")

            """), ("utils.py", """
            # main.py가 불러 쓰는 모듈. 여기를 고치고 다시 ▶하면 바로 반영됩니다.
            import time


            def greet(name):
                return f"안녕하세요, {name}의 Python입니다!"


            def countdown(seconds):
                for i in range(seconds, 0, -1):
                    print(f"{i}…")
                    time.sleep(0.5)

            """)]
        case .discordBot:
            [("main.py", """
            # 디스코드 봇 예제 (discord.py)
            #
            # 1. 왼쪽 '패키지'에서 'requirements.txt 설치'를 누릅니다 (discord.py).
            # 2. 왼쪽 '비밀 값'에 DISCORD_TOKEN을 넣습니다. '이 프로젝트만'에 넣으면
            #    봇 프로젝트마다 다른 토큰을 쓸 수 있어요.
            #    (디스코드 개발자 포털 › 내 앱 › Bot › Reset Token)
            # 3. 같은 Bot 화면에서 'Message Content Intent'를 켭니다.
            # 4. ▶로 실행하고, 봇이 있는 채널에 !ping 을 보내 봅니다.
            #
            # iPad에서는 LAena가 화면에 떠 있는 동안만 봇이 돕니다.
            # 다른 앱으로 가면 iOS가 잠시 뒤 멈추고, 돌아오면 다시 이어서 연결합니다.

            import os

            import discord

            intents = discord.Intents.default()
            intents.message_content = True
            client = discord.Client(intents=intents)


            @client.event
            async def on_ready():
                print(f"로그인했습니다: {client.user} · 서버 {len(client.guilds)}개")


            @client.event
            async def on_message(message):
                if message.author.bot:
                    return
                if message.content == "!ping":
                    await message.channel.send(f"pong! {client.latency * 1000:.0f}ms · iPad의 LAena에서 실행 중")


            token = os.environ.get("DISCORD_TOKEN")
            if not token:
                raise SystemExit("왼쪽 '비밀 값'에 DISCORD_TOKEN을 먼저 넣어 주세요.")

            client.run(token)

            """), ("requirements.txt", "discord.py\n")]
        }
    }
}

/// 지금 열린 파일과 고치는 중인 글
@MainActor
@Observable
final class PythonEditor {
    private(set) var file: URL?
    /// 열 수 없는 파일이면 이유
    private(set) var problem: String?
    var text = "" {
        didSet { if file != nil, problem == nil, text != oldValue { dirty = true } }
    }

    @ObservationIgnored private var dirty = false

    /// 이보다 크면 편집기에 열지 않음 (UITextView가 느려짐)
    private static let maxSize = 2 << 20

    func open(_ url: URL?) {
        save()
        file = url
        problem = nil
        guard let url else {
            text = ""
            dirty = false
            return
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Self.maxSize {
            problem = "파일이 커서 열지 않았습니다 (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))."
            text = ""
        } else if let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) {
            text = string
        } else {
            problem = "글자 파일이 아니라 여기서 편집할 수 없습니다."
            text = ""
        }
        dirty = false
    }

    /// 고친 내용을 파일에 씀 (바뀐 게 없으면 그대로)
    func save() {
        guard dirty, let file, problem == nil else { return }
        dirty = false
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// 파일·폴더가 옮겨졌으면 열린 파일 경로도 따라감
    func moved(from old: URL, to new: URL) {
        guard let file, let rest = PythonWorkspace.relativePath(file, in: old) else { return }
        self.file = rest.isEmpty ? new : new.appending(path: rest)
    }

    /// 밖에서(AI가) 이 파일을 바꿨으면 편집기 내용을 다시 읽음. 고치던 내용은 그 전에 저장돼 있어야 함
    func reload(_ url: URL) {
        guard let file, PythonWorkspace.isSame(file, url) else { return }
        guard let data = try? Data(contentsOf: url), let string = String(data: data, encoding: .utf8) else { return }
        problem = nil
        text = string
        dirty = false
    }

    /// 지워지는 곳 안의 파일이 열려 있으면 닫음 (저장하지 않음)
    func closeIfInside(_ url: URL) {
        guard let file, PythonWorkspace.relativePath(file, in: url) != nil else { return }
        dirty = false
        self.file = nil
        problem = nil
        text = ""
    }
}

/// 프로젝트 목록과 지금 연 프로젝트
@MainActor
@Observable
final class PythonWorkspace {
    static let shared = PythonWorkspace()

    let editor = PythonEditor()
    private(set) var projects: [PythonProject] = []
    private(set) var current: PythonProject?
    private(set) var tree: [PythonFileNode] = []

    var folder: URL { PythonRuntime.scriptsFolder }

    @ObservationIgnored private var prepared = false

    private enum Keys {
        static let lastProject = "python.lastProject"
        static let lastFiles = "python.lastFiles"
        static let samplesAdded = "python.samplesAdded"
    }

    private static let settingsName = ".laena.json"
    /// 목록에 안 보이고, 가져올 때도 빼는 것
    private static let skipped: Set<String> = [".git", ".venv", "venv", "__pycache__", "node_modules", "__MACOSX", ".DS_Store"]

    private struct Settings: Codable {
        var id: String
        var main: String?
    }

    // MARK: 시작

    /// 처음 열 때: 1.5의 낱개 스크립트를 프로젝트로 옮기고, 비어 있으면 예제를 넣고, 마지막 프로젝트를 엶
    func prepare() {
        guard !prepared else { return refresh() }
        prepared = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        migrateLooseFiles()
        refreshProjects()
        // 예제는 처음 한 번만 (다 지운 뒤에 다시 생기지 않게)
        if projects.isEmpty, !UserDefaults.standard.bool(forKey: Keys.samplesAdded) {
            _ = makeProject(named: PythonTemplate.hello.defaultName, template: .hello)
            _ = makeProject(named: PythonTemplate.discordBot.defaultName, template: .discordBot)
            refreshProjects()
        }
        UserDefaults.standard.set(true, forKey: Keys.samplesAdded)
        if current == nil {
            let last = UserDefaults.standard.string(forKey: Keys.lastProject)
            if let project = projects.first(where: { $0.id == last }) ?? projects.first { open(project) }
        }
    }

    /// 파일 앱에서 바뀐 것까지 다시 읽음
    func refresh() {
        refreshProjects()
        refreshTree()
    }

    // MARK: 프로젝트

    func open(_ project: PythonProject) {
        editor.save()
        current = project
        UserDefaults.standard.set(project.id, forKey: Keys.lastProject)
        refreshTree()
        editor.open(initialFile(for: project))
    }

    /// 새 프로젝트를 만들고 엶
    @discardableResult
    func createProject(named raw: String, template: PythonTemplate) -> PythonProject? {
        guard let url = makeProject(named: raw, template: template) else { return nil }
        refreshProjects()
        guard let project = projects.first(where: { Self.isSame($0.url, url) }) else { return nil }
        open(project)
        return project
    }

    func renameProject(_ project: PythonProject, to raw: String) -> Bool {
        guard let name = Self.cleanName(raw), name != project.name else { return false }
        let target = uniqueURL(in: folder, name: name)
        editor.save()
        guard (try? FileManager.default.moveItem(at: project.url, to: target)) != nil else { return false }
        editor.moved(from: project.url, to: target)
        refreshProjects()
        if current?.id == project.id { current = projects.first { $0.id == project.id } }
        refreshTree()
        return true
    }

    /// 같은 내용의 프로젝트를 하나 더 (비밀 값도 복사)
    func duplicateProject(_ project: PythonProject) {
        editor.save()
        let target = uniqueURL(in: folder, name: "\(project.name) 복사본")
        guard (try? Self.copyFolder(from: project.url, to: target)) != nil else { return }
        let id = UUID().uuidString
        writeSettings(Settings(id: id, main: project.main), in: target)
        PythonSecrets.shared.copyAll(from: project.id, to: id)
        refreshProjects()
    }

    /// 프로젝트 폴더와 그 프로젝트의 비밀 값을 지움 (되돌릴 수 없음)
    func deleteProject(_ project: PythonProject) {
        let wasOpen = current?.id == project.id
        editor.closeIfInside(project.url)
        try? FileManager.default.removeItem(at: project.url)
        PythonSecrets.shared.removeAll(project: project.id)
        PythonAssistant.shared.forget(project.id)
        var files = UserDefaults.standard.dictionary(forKey: Keys.lastFiles) as? [String: String] ?? [:]
        files[project.id] = nil
        UserDefaults.standard.set(files, forKey: Keys.lastFiles)
        refreshProjects()
        if wasOpen {
            current = nil
            tree = []
            if let next = projects.first { open(next) }
        }
    }

    /// 파일 앱에서 고른 폴더·zip·.py 파일을 새 프로젝트로 가져와 엶. 실패하면 이유
    func importProject(from source: URL, runtime: PythonRuntime) async -> String? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let isZip = source.pathExtension.lowercased() == "zip"
        let isScript = source.pathExtension.lowercased() == "py"
        let baseName = isZip || isScript ? source.deletingPathExtension().lastPathComponent : source.lastPathComponent
        let target = uniqueURL(in: folder, name: Self.cleanName(baseName) ?? "가져온 프로젝트")

        if isZip {
            // 풀 곳은 임시 폴더. 맨 위에 폴더 하나만 있으면 (GitHub zip처럼) 그 폴더가 프로젝트
            let work = fm.temporaryDirectory.appending(path: "python-import-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? fm.removeItem(at: work) }
            let zip = work.appending(path: "project.zip")
            let unpacked = work.appending(path: "unpacked", directoryHint: .isDirectory)
            do {
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: zip)
            } catch {
                return "zip을 읽지 못했습니다: \(error.localizedDescription)"
            }
            guard let count = await runtime.extract(zip: zip, to: unpacked) else {
                return "zip을 풀지 못했습니다. 콘솔에 이유가 나옵니다."
            }
            guard count > 0 else { return "zip 안에 파일이 없습니다." }
            let items = Self.visibleItems(in: unpacked)
            let root = items.count == 1 && Self.isFolder(items[0]) ? items[0] : unpacked
            do {
                try fm.moveItem(at: root, to: target)
            } catch {
                return "프로젝트를 만들지 못했습니다: \(error.localizedDescription)"
            }
        } else if isScript {
            // .py 하나 → 그 파일만 든 프로젝트 (시작 파일은 그 파일)
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: target.appending(path: source.lastPathComponent))
            } catch {
                try? fm.removeItem(at: target)
                return "파일을 복사하지 못했습니다: \(error.localizedDescription)"
            }
            writeSettings(Settings(id: UUID().uuidString, main: source.lastPathComponent), in: target)
        } else {
            guard Self.isFolder(source) else { return "폴더, zip, .py 파일 중 하나를 골라 주세요." }
            do {
                try Self.copyFolder(from: source, to: target)
            } catch {
                try? fm.removeItem(at: target)
                return "폴더를 복사하지 못했습니다: \(error.localizedDescription)"
            }
        }

        // 다른 iPad에서 온 프로젝트일 수 있으니 id는 새로, 시작 파일은 그대로
        let main = readSettings(in: target)?.main
        writeSettings(Settings(id: UUID().uuidString, main: main), in: target)
        refreshProjects()
        if let project = projects.first(where: { Self.isSame($0.url, target) }) {
            open(project)
        }
        return nil
    }

    // MARK: 파일

    func openFile(_ url: URL) {
        if let file = editor.file, Self.isSame(file, url) { return }
        editor.open(url)
        remember(url)
    }

    /// 새 파일 (확장자가 없으면 .py, 같은 이름이 있으면 번호를 붙임)
    @discardableResult
    func createFile(named raw: String, in parent: URL) -> URL? {
        guard var name = Self.cleanName(raw) else { return nil }
        if (name as NSString).pathExtension.isEmpty { name += ".py" }
        let url = uniqueURL(in: parent, name: name)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data()) else { return nil }
        refreshTree()
        openFile(url)
        return url
    }

    @discardableResult
    func createFolder(named raw: String, in parent: URL) -> URL? {
        guard let name = Self.cleanName(raw) else { return nil }
        let url = uniqueURL(in: parent, name: name)
        guard (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil else { return nil }
        refreshTree()
        return url
    }

    func rename(_ url: URL, to raw: String) -> Bool {
        guard let project = current, let name = Self.cleanName(raw), name != url.lastPathComponent else { return false }
        let target = uniqueURL(in: url.deletingLastPathComponent(), name: name)
        editor.save()
        guard (try? FileManager.default.moveItem(at: url, to: target)) != nil else { return false }
        editor.moved(from: url, to: target)
        // 시작 파일(또는 그 폴더)을 바꿨으면 설정도 따라감
        if let old = Self.relativePath(project.mainURL, in: url) {
            let moved = old.isEmpty ? target : target.appending(path: old)
            if let main = Self.relativePath(moved, in: project.url) { setMain(main) }
        }
        if let file = editor.file { remember(file) }
        refreshProjects()
        refreshTree()
        return true
    }

    /// 파일·폴더를 지움 (되돌릴 수 없음)
    func delete(_ url: URL) {
        editor.closeIfInside(url)
        try? FileManager.default.removeItem(at: url)
        refreshProjects()
        refreshTree()
    }

    func setMain(_ url: URL) {
        guard let project = current, let main = Self.relativePath(url, in: project.url) else { return }
        setMain(main)
    }

    /// 프로젝트 폴더 기준 경로 (예: cogs/music.py)
    func displayPath(_ url: URL) -> String {
        guard let project = current, let path = Self.relativePath(url, in: project.url), !path.isEmpty else {
            return url.lastPathComponent
        }
        return path
    }

    /// ▶로 실행할 파일: 시작 파일이 있으면 그것, 없으면 지금 연 .py
    var runTarget: URL? {
        guard let project = current else { return nil }
        if Self.exists(project.mainURL), project.main.hasSuffix(".py") { return project.mainURL }
        if let file = editor.file, file.pathExtension == "py" { return file }
        return nil
    }

    var currentRequirements: URL? {
        guard let project = current else { return nil }
        let url = project.url.appending(path: "requirements.txt")
        return Self.exists(url) ? url : nil
    }

    // MARK: 읽기

    private func refreshProjects() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var seen = Set<String>()
        var found: [PythonProject] = []
        for url in urls where Self.isFolder(url) && !Self.skipped.contains(url.lastPathComponent) {
            let stored = readSettings(in: url)
            var settings = stored ?? Settings(id: UUID().uuidString, main: nil)
            // 파일 앱에서 복제한 폴더는 id가 겹침 → 새 id
            if seen.contains(settings.id) { settings.id = UUID().uuidString }
            let main = settings.main ?? Self.guessMain(in: url)
            if stored?.id != settings.id || (settings.main == nil && main != nil) {
                settings.main = main
                writeSettings(settings, in: url)
            }
            seen.insert(settings.id)
            let (count, modified) = Self.summary(of: url)
            found.append(PythonProject(id: settings.id, url: url, main: main ?? "main.py",
                                       fileCount: count, modified: modified))
        }
        projects = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // 파일 앱에서 이름을 바꿨거나 지웠으면 열린 파일도 따라감
        if let old = current {
            current = projects.first { $0.id == old.id }
            if let current, !Self.isSame(current.url, old.url) {
                editor.moved(from: old.url, to: current.url)
            } else if current == nil {
                editor.closeIfInside(old.url)
            }
        }
    }

    private func refreshTree() {
        guard let project = current else {
            tree = []
            return
        }
        tree = Self.nodes(in: project.url)
    }

    private func initialFile(for project: PythonProject) -> URL? {
        let files = UserDefaults.standard.dictionary(forKey: Keys.lastFiles) as? [String: String] ?? [:]
        if let last = files[project.id], Self.exists(project.url.appending(path: last)) {
            return project.url.appending(path: last)
        }
        if Self.exists(project.mainURL) { return project.mainURL }
        return Self.firstFile(in: tree)
    }

    private func remember(_ file: URL) {
        guard let project = current, let path = Self.relativePath(file, in: project.url), !path.isEmpty else { return }
        var files = UserDefaults.standard.dictionary(forKey: Keys.lastFiles) as? [String: String] ?? [:]
        files[project.id] = path
        UserDefaults.standard.set(files, forKey: Keys.lastFiles)
    }

    private func setMain(_ main: String) {
        guard let project = current else { return }
        writeSettings(Settings(id: project.id, main: main), in: project.url)
        refreshProjects()
    }

    // MARK: 만들기

    private func makeProject(named raw: String, template: PythonTemplate) -> URL? {
        let url = uniqueURL(in: folder, name: Self.cleanName(raw) ?? template.defaultName)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, text) in template.files {
                try text.write(to: url.appending(path: name), atomically: true, encoding: .utf8)
            }
        } catch {
            return nil
        }
        writeSettings(Settings(id: UUID().uuidString, main: "main.py"), in: url)
        return url
    }

    /// 1.5에서는 Documents/Python에 스크립트를 바로 뒀음 → '내 스크립트' 프로젝트로 옮김
    private func migrateLooseFiles() {
        let fm = FileManager.default
        let loose = Self.visibleItems(in: folder).filter { !Self.isFolder($0) }
        guard !loose.isEmpty else { return }
        let target = uniqueURL(in: folder, name: "내 스크립트")
        guard (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return }
        for file in loose {
            try? fm.moveItem(at: file, to: target.appending(path: file.lastPathComponent))
        }
        writeSettings(Settings(id: UUID().uuidString, main: Self.guessMain(in: target)), in: target)
    }

    // MARK: 설정 파일

    private func readSettings(in project: URL) -> Settings? {
        guard let data = try? Data(contentsOf: project.appending(path: Self.settingsName)) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: data)
    }

    private func writeSettings(_ settings: Settings, in project: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: project.appending(path: Self.settingsName), options: .atomic)
    }

    // MARK: 도우미

    /// 파일·폴더 이름으로 쓸 수 있게 다듬음 (빈 이름, '.'으로 시작, '/'는 안 됨)
    static func cleanName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        return name
    }

    /// url이 folder 안에 있으면 folder 기준 경로 (folder 자신이면 "")
    nonisolated static func relativePath(_ url: URL, in folder: URL) -> String? {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        var base = folder.standardizedFileURL.path(percentEncoded: false)
        if base.hasSuffix("/") { base.removeLast() }
        if path == base || path == base + "/" { return "" }
        guard path.hasPrefix(base + "/") else { return nil }
        var rest = String(path.dropFirst(base.count + 1))
        if rest.hasSuffix("/") { rest.removeLast() }
        return rest
    }

    /// 같은 파일·폴더인지 (폴더 URL은 끝에 /가 붙기도 해서 경로로 비교)
    nonisolated static func isSame(_ a: URL, _ b: URL) -> Bool {
        relativePath(a, in: b) == ""
    }

    private func uniqueURL(in parent: URL, name: String) -> URL {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var url = parent.appending(path: name)
        var number = 2
        while Self.exists(url) {
            url = parent.appending(path: ext.isEmpty ? "\(name) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return url
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &folder) && folder.boolValue
    }

    /// 숨김 파일·캐시·가상환경을 뺀 항목
    private static func visibleItems(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter { !skipped.contains($0.lastPathComponent) && !$0.lastPathComponent.hasPrefix(".") }
    }

    private static func nodes(in folder: URL) -> [PythonFileNode] {
        visibleItems(in: folder)
            .map { url in PythonFileNode(url: url, children: isFolder(url) ? nodes(in: url) : nil) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private static func firstFile(in nodes: [PythonFileNode]) -> URL? {
        for node in nodes where !node.isFolder && node.url.pathExtension == "py" { return node.url }
        for node in nodes where !node.isFolder { return node.url }
        for node in nodes {
            if let children = node.children, let file = firstFile(in: children) { return file }
        }
        return nil
    }

    /// 시작 파일 짐작: main.py → __main__.py → bot.py → app.py → 맨 위의 첫 .py
    private static func guessMain(in folder: URL) -> String? {
        let files = visibleItems(in: folder).filter { !isFolder($0) }.map(\.lastPathComponent)
        for name in ["main.py", "__main__.py", "bot.py", "app.py"] where files.contains(name) { return name }
        return files.filter { $0.hasSuffix(".py") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.first
    }

    /// 파일 수와 마지막으로 고친 때
    private static func summary(of folder: URL) -> (Int, Date?) {
        var count = 0
        var latest: Date?
        func walk(_ url: URL) {
            for item in visibleItems(in: url) {
                if isFolder(item) {
                    walk(item)
                } else {
                    count += 1
                    let date = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    if let date, latest.map({ date > $0 }) ?? true { latest = date }
                }
            }
        }
        walk(folder)
        return (count, latest)
    }

    /// 폴더를 복사하되 .git·가상환경·캐시·맥 찌꺼기(._)는 뺌
    private static func copyFolder(from source: URL, to target: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let items = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])
        for item in items {
            let name = item.lastPathComponent
            // ._는 맥 찌꺼기, .이름.icloud는 아직 안 내려받은 iCloud 파일
            if skipped.contains(name) || name.hasPrefix("._") || (name.hasPrefix(".") && name.hasSuffix(".icloud")) {
                continue
            }
            if isFolder(item) {
                try copyFolder(from: item, to: target.appending(path: name))
            } else {
                try fm.copyItem(at: item, to: target.appending(path: name))
            }
        }
    }
}
