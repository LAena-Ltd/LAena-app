import AppKit
import SwiftUI
import Combine
import Foundation
import Observation

/// 이미지 분석(Caption) 서비스 상태와 설정. 서버(HTTP)는 가볍게 늘 켜 두고, 모델은 요청이 올 때만 켭니다.
@MainActor
@Observable
final class CaptionHostController {
    enum ListenerStatus: Equatable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    private(set) var listener: ListenerStatus = .stopped
    private(set) var phase: CaptionEngine.Phase = .unloaded
    private(set) var unloadAt: Date?
    private(set) var remoteConnected = false
    private(set) var addresses: [String] = []

    private(set) var jobCount = 0
    private(set) var cacheHits = 0
    private(set) var savedCount = 0
    private(set) var lastResult: CaptionResult?
    private(set) var lastClient: String?
    private(set) var lastActivity: Date?

    var serverBinary: String { didSet { save(serverBinary, Keys.binary) } }
    var modelPath: String { didSet { save(modelPath, Keys.model) } }
    var projectorPath: String { didSet { save(projectorPath, Keys.projector) } }
    var idleTimeout: TimeInterval { didSet { save(idleTimeout, Keys.idle) } }
    var pauseDuringRemote: Bool { didSet { save(pauseDuringRemote, Keys.pauseRemote) } }

    // 페르소나 (Gemini · Grok)
    var geminiModel: String { didSet { save(geminiModel, Keys.geminiModel); applyPersonaSettings() } }
    var grokModel: String { didSet { save(grokModel, Keys.grokModel); applyPersonaSettings() } }
    var personas: [Persona] { didSet { savePersonas() } }
    private(set) var keyStatus: [PersonaProvider: Bool] = [:]
    private(set) var testResult: [PersonaProvider: String] = [:]
    private(set) var lastPersonaResult: PersonaResult?
    private(set) var personaCount = 0

    let serviceName: String
    let engine: CaptionEngine
    let store = CaptionStore()
    let personaEngine: PersonaEngine
    let book: PersonaBook
    private var server: CaptionServer?
    private var remoteWatch: AnyCancellable?

    static let idleChoices: [TimeInterval] = [30, 60, 180, 600]

    private enum Keys {
        static let enabled = "caption.enabled"
        static let binary = "caption.serverBinary"
        static let model = "caption.modelPath"
        static let projector = "caption.projectorPath"
        static let idle = "caption.idleTimeout"
        static let pauseRemote = "caption.pauseDuringRemote"
        static let geminiModel = "persona.geminiModel"
        static let grokModel = "persona.grokModel"
        static let personas = "persona.list"
    }

    private static let defaultModelFolder = "/Volumes/outssd/models/joycaption-beta-one"

    init() {
        let defaults = UserDefaults.standard
        serviceName = HostInfo.computerName
        let config = CaptionEngine.Config(
            serverBinary: defaults.string(forKey: Keys.binary)
                ?? ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"].first { FileManager.default.fileExists(atPath: $0) }
                ?? "/opt/homebrew/bin/llama-server",
            modelPath: defaults.string(forKey: Keys.model)
                ?? Self.defaultModelFolder + "/Llama-Joycaption-Beta-One-Hf-Llava-Q4_K.gguf",
            projectorPath: defaults.string(forKey: Keys.projector)
                ?? Self.defaultModelFolder + "/llama-joycaption-beta-one-llava-mmproj-model-f16.gguf",
            idleTimeout: defaults.object(forKey: Keys.idle) as? TimeInterval ?? 60,
            pauseDuringRemote: defaults.object(forKey: Keys.pauseRemote) as? Bool ?? true)
        serverBinary = config.serverBinary
        modelPath = config.modelPath
        projectorPath = config.projectorPath
        idleTimeout = config.idleTimeout
        pauseDuringRemote = config.pauseDuringRemote

        engine = CaptionEngine(config: config)

        let gemini = defaults.string(forKey: Keys.geminiModel) ?? "gemini-flash-latest"
        let grok = defaults.string(forKey: Keys.grokModel) ?? ""
        let savedPersonas = defaults.data(forKey: Keys.personas).flatMap { try? JSONDecoder().decode([Persona].self, from: $0) }
        let list = (savedPersonas?.isEmpty == false ? savedPersonas : nil) ?? Persona.defaults
        geminiModel = gemini
        grokModel = grok
        personas = list
        personaEngine = PersonaEngine(config: .init(geminiModel: gemini, grokModel: grok))
        book = PersonaBook(list)
        refreshKeys()
        engine.onPhaseChange = { [weak self] phase in
            Task { @MainActor in self?.phase = phase }
        }
        engine.onUnloadScheduled = { [weak self] date in
            Task { @MainActor in self?.unloadAt = date }
        }
        savedCount = store.count
    }

    /// 원격 화면(PadDesk)이 연결되면 모델을 내리고 쉬도록 연결
    func watchRemote(_ host: HostServer) {
        remoteWatch = host.$connectedDevice
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] connected in
                guard let self else { return }
                self.remoteConnected = connected
                // 무거운 프로세스 종료는 메인 스레드 밖에서
                let engine = self.engine
                DispatchQueue.global(qos: .userInitiated).async { engine.setRemoteActive(connected) }
            }
    }

    // MARK: - 켜고 끄기

    var isEnabled: Bool { listener != .stopped }

    var isRunning: Bool {
        if case .running = listener { return true }
        return false
    }

    func startIfEnabled() {
        if UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true {
            start()
        }
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Keys.enabled)
        enabled ? start() : stop()
    }

    func start() {
        server?.stop()
        listener = .starting
        addresses = NetworkInfo.ipv4Addresses()

        let server = CaptionServer(engine: engine, store: store, persona: personaEngine, book: book, serviceName: serviceName)
        server.onStateChange = { [weak self] state in
            Task { @MainActor in self?.apply(state, from: server) }
        }
        server.onConnection = { [weak self] client in
            Task { @MainActor in
                self?.lastClient = client
                self?.lastActivity = .now
            }
        }
        server.onResult = { [weak self] result in
            Task { @MainActor in self?.record(result) }
        }
        server.onPersonaResult = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.lastPersonaResult = result
                self.lastActivity = .now
                if !result.cached { self.personaCount += 1 }
                self.savedCount = self.store.count
            }
        }
        self.server = server
        server.start()
    }

    /// 서버를 끄고 모델도 내림
    func stop() {
        server?.stop()
        server = nil
        listener = .stopped
        unloadNow()
    }

    /// 앱 종료 때: 모델 프로세스가 남지 않도록 기다렸다가 끝냄
    func shutdown() {
        server?.stop()
        server = nil
        engine.unload()
    }

    func unloadNow() {
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async { engine.unload() }
    }

    func applySettings() {
        let config = CaptionEngine.Config(
            serverBinary: serverBinary, modelPath: modelPath, projectorPath: projectorPath,
            idleTimeout: idleTimeout, pauseDuringRemote: pauseDuringRemote)
        let engine = self.engine
        DispatchQueue.global(qos: .userInitiated).async { engine.update(config: config) }
    }

    func clearSaved() {
        store.removeAll()
        savedCount = 0
    }

    func refreshAddresses() {
        addresses = NetworkInfo.ipv4Addresses()
    }

    // MARK: - 페르소나

    func refreshKeys() {
        for provider in PersonaProvider.allCases {
            keyStatus[provider] = KeyStore.has(provider)
        }
    }

    func setKey(_ key: String, for provider: PersonaProvider) {
        KeyStore.set(key, for: provider)
        testResult[provider] = nil
        refreshKeys()
        applyPersonaSettings()   // Grok 자동 모델 다시 고르기
    }

    func removeKey(for provider: PersonaProvider) {
        KeyStore.set(nil, for: provider)
        testResult[provider] = nil
        refreshKeys()
    }

    func test(_ provider: PersonaProvider) {
        testResult[provider] = "확인 중…"
        let engine = personaEngine
        DispatchQueue.global(qos: .userInitiated).async {
            let result = engine.test(provider)
            Task { @MainActor in
                switch result {
                case .success(let text): self.testResult[provider] = "연결됨 · \(text)"
                case .failure(let error): self.testResult[provider] = "실패 · \(error.localizedDescription)"
                }
            }
        }
    }

    func addPersona() {
        personas.append(Persona(id: UUID().uuidString.prefix(8).lowercased(), name: "새 페르소나", style: "", provider: nil))
    }

    func removePersona(_ id: String) {
        guard personas.count > 1 else { return }
        personas.removeAll { $0.id == id }
    }

    private func applyPersonaSettings() {
        personaEngine.update(config: .init(geminiModel: geminiModel, grokModel: grokModel))
    }

    private func savePersonas() {
        book.replace(personas)
        if let data = try? JSONEncoder().encode(personas) {
            UserDefaults.standard.set(data, forKey: Keys.personas)
        }
    }

    // MARK: - 파일

    var missingFiles: [String] {
        [serverBinary, modelPath, projectorPath].filter { !FileManager.default.fileExists(atPath: $0) }
    }

    func choose(_ keyPath: ReferenceWritableKeyPath<CaptionHostController, String>, message: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: self[keyPath: keyPath]).deletingLastPathComponent()
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return }
        self[keyPath: keyPath] = url.path
        applySettings()
    }

    func revealLog() {
        NSWorkspace.shared.activateFileViewerSelecting([CaptionEngine.logURL])
    }

    // MARK: - 내부

    private func record(_ result: CaptionResult) {
        lastResult = result
        lastActivity = .now
        if result.cached {
            cacheHits += 1
        } else {
            jobCount += 1
            savedCount = store.count
        }
    }

    private func apply(_ state: HTTPServer.State, from source: CaptionServer) {
        guard source === server else { return }
        switch state {
        case .ready(let port): listener = .running(port: port)
        case .failed(let message): listener = .failed(message)
        case .stopped: listener = .stopped
        }
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

// MARK: - 한 줄 상태

extension CaptionHostController {
    var summaryText: String {
        switch listener {
        case .stopped: return "꺼짐"
        case .starting: return "시작하는 중…"
        case .failed(let message): return "오류: \(message)"
        case .running: break
        }
        if !missingFiles.isEmpty { return "모델 파일 없음" }
        if remoteConnected && pauseDuringRemote && phase == .unloaded { return "원격 화면 연결 중 · 쉬는 중" }
        switch phase {
        case .unloaded: return "대기 중 · 모델 꺼짐"
        case .loading: return "모델 켜는 중…"
        case .ready: return "모델 켜짐"
        case .working: return "분석 중…"
        case .failed(let message): return "모델 오류: \(message)"
        }
    }

    var summaryColor: Color {
        switch listener {
        case .stopped: return .gray
        case .starting: return .yellow
        case .failed: return .red
        case .running: break
        }
        if !missingFiles.isEmpty { return .orange }
        switch phase {
        case .unloaded: return .green
        case .loading, .working: return .yellow
        case .ready: return HostModule.caption.color
        case .failed: return .red
        }
    }
}
