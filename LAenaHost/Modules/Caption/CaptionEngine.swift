import Foundation

/// 조이캡션 모델(llama-server)을 필요할 때만 켜고, 쉬면 끄는 엔진.
///
/// - 요청이 오면 llama-server를 띄우고 (외장 SSD에서 약 12초), 분석이 끝나면 `idleTimeout` 뒤에 종료
/// - 모델이 켜져 있는 동안 약 7.5GB를 차지하고 그 메모리는 압축·스왑이 안 되므로,
///   메모리가 부족하거나 원격 화면(PadDesk)이 연결돼 있으면 켜지 않음
/// - 분석은 한 번에 한 장씩 (요청이 몰리면 차례로 기다림)
final class CaptionEngine: @unchecked Sendable {
    struct Config: Equatable, Sendable {
        var serverBinary: String
        var modelPath: String
        var projectorPath: String
        var idleTimeout: TimeInterval
        var pauseDuringRemote: Bool
    }

    enum Phase: Equatable, Sendable {
        case unloaded
        case loading
        case ready
        case working
        case failed(String)
    }

    enum Failure: LocalizedError {
        /// 지금은 켤 수 없음 (원격 화면 연결 중 · 메모리 부족). 잠시 뒤 다시
        case paused(String)
        case missingFile(String)
        case launch(String)
        case inference(String)

        var errorDescription: String? {
            switch self {
            case .paused(let reason): reason
            case .missingFile(let path): "파일이 없습니다: \(path)"
            case .launch(let message): "모델을 켜지 못했습니다: \(message)"
            case .inference(let message): "분석 실패: \(message)"
            }
        }
    }

    /// 모델 전용 포트 (이 Mac 안에서만 열림)
    static let modelPort = 52799
    static let modelName = "JoyCaption Beta One (Q4)"

    var onPhaseChange: (@Sendable (Phase) -> Void)?
    /// 모델이 켜졌을 때 다음 자동 종료 예정 시각 (nil = 꺼짐 / 작업 중)
    var onUnloadScheduled: (@Sendable (Date?) -> Void)?

    private let lock = NSLock()
    /// 분석은 한 번에 하나
    private let jobLock = NSLock()
    private var config: Config
    private var process: Process?
    private var idleWork: DispatchWorkItem?
    private var remoteActive = false
    private var phase: Phase = .unloaded
    private let idleQueue = DispatchQueue(label: "laena.caption.idle")

    init(config: Config) {
        self.config = config
        // LAena Host가 비정상 종료돼 남아 있던 모델 프로세스가 있으면 정리 (7.5GB를 계속 잡고 있으므로)
        Self.killStrayServers()
    }

    // MARK: - 설정

    func update(config newValue: Config) {
        lock.lock()
        let old = config
        config = newValue
        let pauseNow = newValue.pauseDuringRemote && remoteActive
        lock.unlock()
        let pathsChanged = old.serverBinary != newValue.serverBinary
            || old.modelPath != newValue.modelPath
            || old.projectorPath != newValue.projectorPath
        if pathsChanged || pauseNow {
            unload()
        } else if old.idleTimeout != newValue.idleTimeout, isLoaded {
            scheduleIdleUnload()
        }
    }

    /// 원격 화면 연결 상태. 연결되면 모델을 바로 내려서 원격 화면이 버벅이지 않게 함
    func setRemoteActive(_ active: Bool) {
        lock.lock()
        remoteActive = active
        let shouldUnload = active && config.pauseDuringRemote
        lock.unlock()
        if shouldUnload { unload() }
    }

    /// 지금 쉬어야 하는 이유 (없으면 nil)
    var pauseReason: String? {
        lock.lock()
        defer { lock.unlock() }
        if config.pauseDuringRemote && remoteActive {
            return "원격 화면이 연결돼 있어서 쉬는 중입니다"
        }
        return nil
    }

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning == true
    }

    // MARK: - 분석

    /// JPEG 이미지를 설명합니다. 오래 걸리는 동기 호출이라 백그라운드 스레드에서만 부르세요.
    func caption(jpeg: Data, mode: CaptionMode) throws -> String {
        if let reason = pauseReason { throw Failure.paused(reason) }

        jobLock.lock()
        defer { jobLock.unlock() }
        cancelIdleUnload()
        defer { scheduleIdleUnload() }

        // 기다리는 사이 원격 화면이 연결됐을 수 있음
        if let reason = pauseReason { throw Failure.paused(reason) }
        try ensureRunning()

        setPhase(.working)
        defer { if isLoaded { setPhase(.ready) } }
        return try complete(jpeg: jpeg, mode: mode)
    }

    /// 모델을 지금 내립니다 (분석 중이면 그 작업은 실패로 끝남)
    func unload() {
        lock.lock()
        let running = process
        process = nil
        idleWork?.cancel()
        idleWork = nil
        lock.unlock()

        if let running, running.isRunning {
            running.terminate()
            // 5초 안에 안 꺼지면 강제 종료
            let deadline = Date().addingTimeInterval(5)
            while running.isRunning && Date() < deadline { usleep(50_000) }
            if running.isRunning { kill(running.processIdentifier, SIGKILL) }
        }
        onUnloadScheduled?(nil)
        setPhase(.unloaded)
    }

    // MARK: - 모델 프로세스

    private func ensureRunning() throws {
        lock.lock()
        let alreadyRunning = process?.isRunning == true
        let config = self.config
        lock.unlock()
        if alreadyRunning { return }

        for path in [config.serverBinary, config.modelPath, config.projectorPath]
        where !FileManager.default.fileExists(atPath: path) {
            setPhase(.failed("파일 없음"))
            throw Failure.missingFile(path)
        }
        // 이미 메모리가 빠듯하면 켜지 않음 (켜면 다른 앱이 스왑으로 밀려나서 Mac 전체가 버벅임)
        if MemoryPressure.current >= .warning {
            throw Failure.paused("Mac 메모리가 부족해서 지금은 모델을 켜지 않습니다")
        }

        setPhase(.loading)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: config.serverBinary)
        proc.arguments = [
            "-m", config.modelPath,
            "--mmproj", config.projectorPath,
            "-c", "4096",          // 이미지(약 730토큰) + 긴 설명에 충분
            "-np", "1",            // 한 번에 한 장
            "-ngl", "99",          // 전부 GPU
            "--cache-ram", "0",    // 프롬프트 캐시 끄기 (기본 최대 8GB를 RAM에 더 씀)
            "--no-webui",
            "--host", "127.0.0.1",
            "--port", String(Self.modelPort),
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = Self.logHandle()
        proc.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.lock.lock()
            let wasCurrent = self.process === ended
            if wasCurrent { self.process = nil }
            self.lock.unlock()
            if wasCurrent {
                // 우리가 내린 게 아니라 스스로 꺼짐
                self.onUnloadScheduled?(nil)
                self.setPhase(ended.terminationStatus == 0 ? .unloaded : .failed("모델이 종료됨 (\(ended.terminationStatus))"))
            }
        }
        do {
            try proc.run()
        } catch {
            setPhase(.failed(error.localizedDescription))
            throw Failure.launch(error.localizedDescription)
        }
        lock.lock()
        process = proc
        lock.unlock()

        // 준비될 때까지 대기 (외장 SSD에서 보통 12초)
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if !proc.isRunning {
                throw Failure.launch("llama-server가 바로 종료됐습니다 (로그: \(Self.logURL.path))")
            }
            if Self.healthOK() {
                setPhase(.ready)
                return
            }
            usleep(300_000)
        }
        unload()
        throw Failure.launch("2분 안에 준비되지 않았습니다")
    }

    private func complete(jpeg: Data, mode: CaptionMode) throws -> String {
        let body: [String: Any] = [
            "messages": [
                ["role": "system", "content": "You are a helpful image captioner."],
                ["role": "user", "content": [
                    ["type": "text", "text": mode.prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]],
                ]],
            ],
            "temperature": 0.6,
            "top_p": 0.9,
            "max_tokens": mode.maxTokens,
        ]
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.modelPort)/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 300

        let (data, status) = try Self.send(request)
        guard status == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String
        else {
            let detail = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw Failure.inference("HTTP \(status) \(detail)")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 자동 종료

    private func scheduleIdleUnload() {
        lock.lock()
        idleWork?.cancel()
        guard process?.isRunning == true else {
            idleWork = nil
            lock.unlock()
            return
        }
        let timeout = config.idleTimeout
        let work = DispatchWorkItem { [weak self] in self?.unloadIfIdle() }
        idleWork = work
        lock.unlock()
        idleQueue.asyncAfter(deadline: .now() + timeout, execute: work)
        onUnloadScheduled?(Date().addingTimeInterval(timeout))
    }

    private func cancelIdleUnload() {
        lock.lock()
        idleWork?.cancel()
        idleWork = nil
        lock.unlock()
        onUnloadScheduled?(nil)
    }

    private func unloadIfIdle() {
        // 분석 중이면 그 작업이 끝날 때 다시 예약됨
        guard jobLock.try() else { return }
        defer { jobLock.unlock() }
        unload()
    }

    private func setPhase(_ newValue: Phase) {
        lock.lock()
        let changed = phase != newValue
        phase = newValue
        lock.unlock()
        if changed { onPhaseChange?(newValue) }
    }

    // MARK: - 도우미

    static let logURL: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/LAena Host", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("caption-model.log")
    }()

    private static func logHandle() -> FileHandle {
        // 실행할 때마다 새로 씀 (계속 쌓이지 않게)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        return (try? FileHandle(forWritingTo: logURL)) ?? FileHandle.nullDevice
    }

    private static func healthOK() -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(modelPort)/health")!)
        request.timeoutInterval = 2
        return (try? send(request))?.1 == 200
    }

    private static func send(_ request: URLRequest) throws -> (Data, Int) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<(Data, Int), Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result = .failure(error)
            } else {
                result = .success((data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return try result.get()
    }

    private static func killStrayServers() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "llama-server.*--port \(modelPort)"]
        try? pkill.run()
        pkill.waitUntilExit()
    }
}

/// macOS 메모리 압박 단계 (활성 상태 보기의 메모리 압력 색과 같음)
enum MemoryPressure: Int, Comparable {
    case normal = 1
    case warning = 2
    case critical = 4

    static var current: MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return MemoryPressure(rawValue: Int(level)) ?? (level > 2 ? .critical : .normal)
    }

    static func < (lhs: MemoryPressure, rhs: MemoryPressure) -> Bool { lhs.rawValue < rhs.rawValue }
}
