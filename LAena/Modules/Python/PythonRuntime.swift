import Foundation
import Observation
import UIKit

/// iPad 안에서 도는 Python(3.12) 하나.
///
/// 앱이 켜져 있는 동안 한 번만 시작하고, 스크립트와 pip는 전용 스레드에서 차례로 돌립니다 (새 프로세스를 못 만들어서).
/// 출력(stdout·stderr)은 파이프로 받아 콘솔에 보여 줍니다. iOS는 앱이 뒤로 가면 곧 멈추게 하므로
/// 디스코드 봇 같은 오래 도는 스크립트는 LAena가 화면에 떠 있는 동안만 동작합니다.
@MainActor
@Observable
final class PythonRuntime {
    static let shared = PythonRuntime()

    enum Phase: Equatable {
        case idle
        case starting
        case ready
        case failed(String)
    }

    /// 지금 하고 있는 일
    enum Activity: Equatable {
        case script(String)
        case pip(String)

        var title: String {
            switch self {
            case .script(let name): name
            case .pip(let what): "pip \(what)"
            }
        }
    }

    struct Line: Identifiable, Equatable {
        enum Kind { case output, error, system }
        let id: Int
        var text: String
        let kind: Kind
    }

    struct Info: Decodable, Equatable {
        var python: String
        var platform: String
        var pip: String?
        var ssl: String
    }

    struct Package: Decodable, Identifiable, Hashable {
        var name: String
        var version: String
        var summary: String
        var id: String { name.lowercased() }
    }

    private(set) var phase: Phase = .idle
    private(set) var activity: Activity?
    private(set) var startedAt: Date?
    private(set) var lines: [Line] = []
    private(set) var info: Info?
    /// 지금 스크립트가 도는 프로젝트 폴더 (도는 동안 이름 바꾸기·지우기를 막음)
    private(set) var runningFolder: URL?

    /// 실행하는 동안 화면이 꺼지지 않게 (봇을 켜 둘 때)
    var keepAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: Keys.keepAwake)
            updateIdleTimer()
        }
    }

    // MARK: 폴더

    /// 프로젝트들 (폴더 하나가 프로젝트 하나, 파일 앱의 'LAena › Python'에서도 보임)
    static let scriptsFolder = URL.documentsDirectory.appending(path: "Python", directoryHint: .isDirectory)
    /// 내가 pip로 설치한 패키지
    static let sitePackages = URL.applicationSupportDirectory
        .appending(path: "Python", directoryHint: .isDirectory)
        .appending(path: "site-packages", directoryHint: .isDirectory)
    /// 앱이 쓰는 것 (pip)
    static let runtimeFolder = URL.applicationSupportDirectory
        .appending(path: "Python", directoryHint: .isDirectory)
        .appending(path: "runtime", directoryHint: .isDirectory)
    static let pycacheFolder = URL.cachesDirectory.appending(path: "PythonCache", directoryHint: .isDirectory)

    private enum Keys {
        static let keepAwake = "python.keepAwake"
    }

    private static let maxLines = 4000

    private enum StartResult: Sendable {
        case success(String)
        case failure(String)
    }

    private let thread = PythonThread()
    private var nextLineID = 0
    /// 줄바꿈이 아직 안 온 마지막 조각 (stdout·stderr 따로)
    private var openLine: [Line.Kind: Int] = [:]
    private var readers: [FileHandle] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var disabledIdleTimer = false

    private init() {
        keepAwake = UserDefaults.standard.object(forKey: Keys.keepAwake) as? Bool ?? true
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    var isBusy: Bool { activity != nil }

    // MARK: 시작

    /// Python을 시작 (이미 시작했으면 바로 true)
    @discardableResult
    func start() async -> Bool {
        switch phase {
        case .ready: return true
        case .starting:
            while phase == .starting { try? await Task.sleep(for: .milliseconds(100)) }
            return phase == .ready
        case .idle, .failed: break
        }
        guard let home = Bundle.main.resourceURL?.appending(path: "python").path(percentEncoded: false),
              FileManager.default.fileExists(atPath: home) else {
            phase = .failed("앱 안에 Python이 없습니다. Xcode 빌드 단계 'Install Python'이 돌았는지 확인하세요.")
            return false
        }
        phase = .starting
        note("Python을 시작하는 중…")

        for folder in [Self.scriptsFolder, Self.sitePackages, Self.runtimeFolder, Self.pycacheFolder] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard let stdout = makePipe(kind: .output), let stderr = makePipe(kind: .error) else {
            phase = .failed("출력 파이프를 만들지 못했습니다.")
            return false
        }

        let paths = [Self.sitePackages, Self.runtimeFolder].map { $0.path(percentEncoded: false) }
            + [Bundle.main.resourcePath ?? ""]
        let pycache = Self.pycacheFolder.path(percentEncoded: false)
        let setup = Self.json([
            "stdout": Int(stdout), "stderr": Int(stderr),
            "sitePackages": Self.sitePackages.path(percentEncoded: false),
            "runtime": Self.runtimeFolder.path(percentEncoded: false),
            "scripts": Self.scriptsFolder.path(percentEncoded: false),
        ])

        let result: StartResult = await thread.perform {
            var error = [CChar](repeating: 0, count: 512)
            let status = Self.withCStrings(paths) { pointers in
                lapy_initialize(home, pointers, Int32(paths.count), pycache, &error, Int32(error.count))
            }
            guard status == 0 else { return .failure(String(cString: error)) }
            guard let reply = lapy_call("laena_runtime", "setup", setup) else {
                return .failure("laena_runtime을 불러오지 못했습니다. 콘솔을 확인하세요.")
            }
            defer { free(reply) }
            return .success(String(cString: reply))
        }
        switch result {
        case .success(let json):
            info = try? JSONDecoder().decode(Info.self, from: Data(json.utf8))
            phase = .ready
            if let info {
                note("Python \(info.python) 준비됨 · pip \(info.pip ?? "없음") · \(info.ssl)")
            }
            return true
        case .failure(let message):
            phase = .failed(message)
            note("Python을 시작하지 못했습니다: \(message)")
            return false
        }
    }

    // MARK: 실행

    /// 프로젝트의 파일 하나를 실행 (작업 폴더·import 위치는 프로젝트 폴더). 끝나면 종료 코드 (실행하지 못하면 nil)
    @discardableResult
    func run(_ file: URL, in project: URL, title: String, environment: [String: String]) async -> Int? {
        guard !isBusy, await start() else { return nil }
        begin(.script(title))
        runningFolder = project
        note("▶ \(title) 실행")
        let job = Self.json(["path": file.path(percentEncoded: false),
                             "root": project.path(percentEncoded: false),
                             "env": environment, "args": [String]()])
        let code = await call("run", job)
        await settleOutput()
        let seconds = Date().timeIntervalSince(startedAt ?? .now)
        runningFolder = nil
        finish()
        switch code {
        case 130: note("■ 중지했습니다 (\(Self.duration(seconds)))")
        case 0: note("■ 끝 (\(Self.duration(seconds)))")
        default: note("■ 종료 코드 \(code.map(String.init) ?? "?") (\(Self.duration(seconds)))")
        }
        return code
    }

    /// pip 실행. 끝나면 종료 코드
    @discardableResult
    func pip(_ arguments: [String], title: String) async -> Int? {
        guard !isBusy, await start() else { return nil }
        begin(.pip(title))
        note("$ pip \(arguments.joined(separator: " "))")
        let code = await call("pip", Self.json(arguments))
        await settleOutput()
        finish()
        note(code == 0 ? "■ pip 끝" : "■ pip 실패 (코드 \(code.map(String.init) ?? "?"))")
        return code
    }

    /// 순수 Python 패키지만 설치 (iPad에서는 내려받은 네이티브 확장을 읽을 수 없어서)
    @discardableResult
    func install(_ names: [String]) async -> Int? {
        await pip(Self.installArguments + names, title: "install \(names.joined(separator: " "))")
    }

    /// 프로젝트의 requirements.txt에 적힌 패키지를 설치
    @discardableResult
    func install(requirements file: URL) async -> Int? {
        await pip(Self.installArguments + ["-r", file.path(percentEncoded: false)],
                  title: "install -r \(file.lastPathComponent)")
    }

    private static var installArguments: [String] {
        ["install", "--target", sitePackages.path(percentEncoded: false), "--upgrade",
         "--only-binary=:all:", "--platform", "any", "--implementation", "py",
         "--python-version", "3.12", "--abi", "none",
         "--no-cache-dir", "--progress-bar", "off"]
    }

    @discardableResult
    func uninstall(_ name: String) async -> Int? {
        await pip(["uninstall", "-y", name], title: "uninstall \(name)")
    }

    /// 설치된 패키지 (봇이 도는 중에도 볼 수 있음)
    func installedPackages() async -> [Package] {
        guard await start(), let json = await sideCall("packages", "") else { return [] }
        return (try? JSONDecoder().decode([Package].self, from: Data(json.utf8))) ?? []
    }

    /// zip을 폴더에 풂 (Python의 zipfile, 봇이 도는 중에도 됨). 푼 파일 수, 실패하면 nil
    func extract(zip: URL, to folder: URL) async -> Int? {
        guard await start() else { return nil }
        let job = Self.json(["zip": zip.path(percentEncoded: false), "dest": folder.path(percentEncoded: false)])
        return await sideCall("unzip", job).flatMap { Int($0) }
    }

    /// 실행 중인 스크립트에 KeyboardInterrupt (asyncio 봇은 바로, time.sleep 중이면 깨어날 때 멈춤)
    func stop() {
        guard isBusy else { return }
        note("중지 요청…")
        lapy_interrupt()
    }

    func clearConsole() {
        lines = []
        openLine = [:]
    }

    // MARK: 내부

    private func call(_ function: String, _ argument: String) async -> Int? {
        let reply = await thread.perform { () -> String? in
            guard let reply = lapy_call("laena_runtime", function, argument) else { return nil }
            defer { free(reply) }
            return String(cString: reply)
        }
        return reply.flatMap { Int($0) }
    }

    /// 파이프에 남은 마지막 출력이 콘솔에 먼저 붙도록 잠깐 기다림 (끝 안내가 출력보다 앞서지 않게)
    private func settleOutput() async {
        try? await Task.sleep(for: .milliseconds(60))
    }

    /// 주 Python 스레드가 스크립트로 바빠도 짧게 GIL을 나눠 받아 부름
    private func sideCall(_ function: String, _ argument: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let reply = lapy_call_side("laena_runtime", function, argument)
                let text = reply.map { String(cString: $0) }
                free(reply)
                continuation.resume(returning: text)
            }
        }
    }

    private func begin(_ activity: Activity) {
        self.activity = activity
        startedAt = .now
        updateIdleTimer()
        if UIApplication.shared.applicationState == .background { enteredBackground() }
    }

    private func finish() {
        activity = nil
        startedAt = nil
        updateIdleTimer()
        endBackgroundTask()
    }

    private func updateIdleTimer() {
        let want = keepAwake && isBusy
        if want, !disabledIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = true
            disabledIdleTimer = true
        } else if !want, disabledIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = false
            disabledIdleTimer = false
        }
    }

    /// 뒤로 가면 iOS가 잠깐(보통 30초 안팎) 더 돌게 해 줌. 그 뒤에는 앱이 멈추고, 돌아오면 이어서 돎
    private func enteredBackground() {
        guard isBusy, backgroundTask == .invalid else { return }
        note("LAena가 뒤로 갔습니다. iOS가 잠시 뒤 실행을 멈춥니다 (돌아오면 이어서 돎).")
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Python") { [weak self] in
            MainActor.assumeIsolated {
                self?.note("백그라운드 시간이 끝나 iOS가 실행을 멈춥니다.")
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: 콘솔

    private func note(_ text: String) {
        closeOpenLines()
        appendLine(text, kind: .system)
    }

    private func appendLine(_ text: String, kind: Line.Kind) {
        lines.append(Line(id: nextLineID, text: text, kind: kind))
        nextLineID += 1
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
            openLine = openLine.filter { _, id in lines.contains { $0.id == id } }
        }
    }

    private func closeOpenLines() {
        openLine = [:]
    }

    /// 파이프에서 온 글: 줄 단위로 나눠 붙임 (마지막 조각은 다음 글과 이어짐)
    private func receive(_ text: String, kind: Line.Kind) {
        var pieces = text.components(separatedBy: "\n")
        let last = pieces.removeLast()
        for piece in pieces {
            appendPiece(piece, kind: kind)
            openLine[kind] = nil
        }
        if !last.isEmpty { appendPiece(last, kind: kind) }
    }

    private func appendPiece(_ piece: String, kind: Line.Kind) {
        if let id = openLine[kind], let index = lines.lastIndex(where: { $0.id == id }) {
            lines[index].text += piece
        } else {
            appendLine(piece, kind: kind)
            openLine[kind] = lines.last?.id
        }
    }

    /// Python이 쓸 파이프를 만들고 읽는 쪽을 콘솔에 연결. 쓰는 쪽 fd를 돌려줌
    private func makePipe(kind: Line.Kind) -> Int32? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let decoder = UTF8Stream()
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = decoder.decode(data)
            guard !text.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(text, kind: kind) }
            }
        }
        readers.append(reader)
        return fds[1]
    }

    // MARK: 도우미

    private static func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        seconds < 60 ? String(format: "%.1f초", seconds)
            : "\(Int(seconds) / 60)분 \(Int(seconds) % 60)초"
    }

    /// Swift 문자열 배열을 C의 `const char *const *`로 잠깐 빌려 줌
    nonisolated private static func withCStrings<T>(_ strings: [String],
                                                    _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> T) -> T {
        let copies = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let pointers: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } }
        return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
    }
}

/// Python 전용 스레드. Python의 '주 스레드'가 되어야 KeyboardInterrupt가 들어가므로 늘 같은 스레드에서 돌림
private final class PythonThread: Thread, @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    override init() {
        super.init()
        name = "LAena Python"
        stackSize = 16 << 20   // 깊은 재귀·큰 패키지 import에 넉넉하게
        qualityOfService = .userInitiated
        start()
    }

    func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            condition.lock()
            jobs.append { continuation.resume(returning: work()) }
            condition.signal()
            condition.unlock()
        }
    }

    override func main() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            job()
        }
    }
}

/// 파이프로 잘려 들어오는 UTF-8을 글자가 깨지지 않게 이어 붙임
private final class UTF8Stream: @unchecked Sendable {
    private var pending = Data()

    func decode(_ data: Data) -> String {
        pending.append(data)
        // 끝의 1~3바이트가 덜 온 글자일 수 있음
        for cut in 0...min(3, pending.count) {
            let head = pending.prefix(pending.count - cut)
            if let text = String(data: head, encoding: .utf8) {
                pending = Data(pending.suffix(cut))
                return text
            }
        }
        let text = String(decoding: pending, as: UTF8.self)
        pending = Data()
        return text
    }
}
