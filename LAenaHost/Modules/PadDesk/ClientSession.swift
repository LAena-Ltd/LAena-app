import Foundation
import Network
import CoreGraphics
import CoreVideo
import os

struct SessionStatus: Equatable {
    var deviceName: String
    var mode: DisplayMode
    var streamWidth: Int
    var streamHeight: Int
    var fps: Int
    var mbps: Double
    var codec: VideoCodec
}

@MainActor
protocol ClientSessionDelegate: AnyObject {
    /// 비밀번호(TLS) 인증 후 hello를 받음 → 이 세션이 활성 세션이 됨
    func sessionDidAuthenticate(_ session: ClientSession, deviceName: String)
    func session(_ session: ClientSession, didUpdate status: SessionStatus)
    func sessionDidEnd(_ session: ClientSession)
}

/// iPad 한 대와의 연결. 네트워크·입력·흐름제어는 `queue`(직렬)에서,
/// 디스플레이/캡처 재구성은 메인 액터에서 처리한다.
final class ClientSession {
    let connection: MessageConnection
    let queue: DispatchQueue
    let injector: InputInjector
    let streamer = ScreenStreamer()
    let cursorMonitor = CursorMonitor()
    let clipboardMonitor = ClipboardMonitor()
    let virtualDisplay: VirtualDisplayManager
    let syncClipboard: Bool
    private let password: String
    private let serverNonce = PadDeskAuth.randomNonce()
    private var authenticated = false
    /// 오디오 큐에서 읽음 (queue에서 갱신)
    private var audioSendEnabled = false
    weak var delegate: ClientSessionDelegate?
    let log = Logger(subsystem: "PadDesk", category: "Session")

    // MARK: 상태 (queue 전용)
    var hello: ClientHello?
    var settings = StreamSettings()
    var clientPixelSize = CGSize(width: 2048, height: 1536)
    var activeDisplayID: CGDirectDisplayID = 0
    var activeMode: DisplayMode = .mainDisplay
    var streamSize = (width: 0, height: 0)
    var started = false
    var ended = false

    // MARK: 흐름 제어 (queue 전용)
    private var encoder: VideoEncoder?
    private var nextFrameID: UInt32 = 1
    private var lastAckedFrameID: UInt32 = 0
    private var lastAckTime: TimeInterval = 0
    private var encodingCount = 0
    private var latestPixelBuffer: CVPixelBuffer?
    private var pendingFrame = false
    var keyframeRequested = true
    /// 네트워크에 쌓아둘 수 있는 최대 프레임 수. 작을수록 지연이 짧다
    private let maxFramesInFlight: UInt32 = 3

    // MARK: 적응형 비트레이트 / 통계 (queue 전용)
    private var targetBitrate = 30_000_000
    private var currentBitrate = 30_000_000
    private var congestionSkips = 0
    private var calmSeconds = 0
    private var framesThisSecond = 0
    private var bytesThisSecond = 0
    private var timers: [DispatchSourceTimer] = []
    private var lastCursorSent = CGPoint(x: -10_000, y: -10_000)

    // MARK: 재구성 (메인 액터 전용)
    @MainActor var reconfiguring = false
    @MainActor var pendingRequest: ReconfigureRequest?

    struct ReconfigureRequest {
        var settings: StreamSettings
        var pixelSize: CGSize
    }

    init(connection: NWConnection, virtualDisplay: VirtualDisplayManager, syncClipboard: Bool, password: String) {
        self.password = password
        queue = DispatchQueue(label: "paddesk.session", qos: .userInteractive)
        self.connection = MessageConnection(connection: connection, queue: queue)
        injector = InputInjector(queue: queue)
        self.virtualDisplay = virtualDisplay
        self.syncClipboard = syncClipboard
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - 수명 주기

    func start() {
        connection.requireEncryption = true
        connection.onReady = { [weak self] in
            guard let self else { return }
            self.connection.send(.authChallenge(nonce: self.serverNonce))
        }
        connection.onMessage = { [weak self] message in self?.handle(message) }
        connection.onClose = { [weak self] error in
            if let error { self?.log.info("connection closed: \(error.localizedDescription)") }
            self?.end()
        }
        streamer.onFrame = { [weak self] pixelBuffer in
            guard let self else { return }
            self.queue.async { self.captured(pixelBuffer) }
        }
        streamer.onStop = { [weak self] error in
            guard let self else { return }
            self.queue.async { self.captureStopped(error) }
        }
        streamer.onAudio = { [weak self] sampleBuffer in
            guard let self, self.audioSendEnabled, !self.ended,
                  let chunk = AudioPacketizer.chunk(from: sampleBuffer) else { return }
            self.connection.send(.audio(chunk))
        }
        cursorMonitor.onChange = { [weak self] image in
            self?.connection.send(.cursorImage(image))
        }
        clipboardMonitor.onChange = { [weak self] text in
            self?.connection.send(.clipboard(text: text, paste: false))
        }
        connection.start()
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.hello == nil else { return }
            self.connection.cancel()
        }
    }

    /// 외부에서 연결 종료 요청
    func stop() {
        queue.async { self.connection.cancel() }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        injector.releaseAll()
        timers.forEach { $0.cancel() }
        timers.removeAll()
        encoder?.invalidate()
        encoder = nil
        latestPixelBuffer = nil
        Task { @MainActor in
            self.cursorMonitor.stop()
            self.clipboardMonitor.stop()
            await self.streamer.stop()
            self.delegate?.sessionDidEnd(self)
        }
    }

    func sendError(_ text: String) {
        connection.send(.sessionError(text))
    }

    // MARK: - 메시지 처리

    private func handle(_ message: Message) {
        if case .authResponse(let clientNonce, let proof) = message {
            handleAuth(clientNonce: clientNonce, proof: proof)
            return
        }
        guard authenticated else { return }
        switch message {
        case .hello(let h):
            handleHello(h)
        case .resize(let w, let h, _):
            guard hello != nil else { return }
            clientPixelSize = CGSize(width: w, height: h)
            scheduleReconfigure()
        case .streamSettings(let s):
            guard hello != nil else { return }
            let old = settings
            settings = s
            applySettingsChange(from: old)
        case .key(let code, let down):
            injector.key(code: code, down: down)
        case .text(let text):
            InputSourceSwitcher.ensureASCIICapableLayout()
            injector.typeText(text)
        case .pointerMove(let x, let y):
            injector.move(x: x, y: y)
        case .pointerButton(let button, let down, let x, let y):
            injector.button(button, down: down, x: x, y: y)
        case .scroll(let dx, let dy, let phase, let momentum):
            injector.scroll(dx: dx, dy: dy, phase: phase, momentum: momentum)
        case .frameAck(let id):
            handleAck(id)
        case .requestKeyframe:
            requestKeyframe()
        case .ping(let t):
            connection.send(.pong(t))
        case .inputSourceToggle:
            InputSourceSwitcher.toggle()
        case .releaseAllKeys:
            injector.releaseAll()
        case .clipboard(let text, let paste):
            DispatchQueue.main.async { self.clipboardMonitor.setString(text) }
            if paste {
                queue.asyncAfter(deadline: .now() + 0.08) {
                    self.injector.shortcut(MacKey.v, modifiers: [MacKey.command])
                }
            }
        default:
            break
        }
    }

    private func handleAuth(clientNonce: Data, proof: Data) {
        guard !authenticated else { return }
        if PadDeskAuth.verify(password: password, serverNonce: serverNonce, clientNonce: clientNonce, proof: proof) {
            authenticated = true
            connection.send(.authResult(ok: true))
            let keys = PadDeskAuth.sessionKeys(password: password, serverNonce: serverNonce, clientNonce: clientNonce)
            connection.enableEncryption(sendKey: keys.s2c, receiveKey: keys.c2s)
        } else {
            log.info("authentication failed")
            connection.send(.authResult(ok: false))
            queue.asyncAfter(deadline: .now() + 0.5) { self.connection.cancel() }
        }
    }

    private func handleHello(_ h: ClientHello) {
        guard hello == nil else { return }
        guard h.protocolVersion == PadDeskProtocol.version else {
            sendError("앱 버전이 서로 다릅니다. Mac과 iPad 앱을 같은 버전으로 설치하세요.")
            queue.asyncAfter(deadline: .now() + 0.5) { self.connection.cancel() }
            return
        }
        hello = h
        settings = h.settings
        audioSendEnabled = h.settings.audioEnabled
        clientPixelSize = CGSize(width: h.pixelWidth, height: h.pixelHeight)
        targetBitrate = Self.bitrate(for: settings)
        currentBitrate = targetBitrate
        log.info("hello from \(h.deviceName) \(h.pixelWidth)x\(h.pixelHeight)")
        startTimers()
        let localCursor = settings.localCursor
        let clipboard = syncClipboard
        let deviceName = h.deviceName
        Task { @MainActor in
            // 기존 세션 정리를 먼저 하고 재구성 시작
            self.delegate?.sessionDidAuthenticate(self, deviceName: deviceName)
            if localCursor { self.cursorMonitor.start() }
            if clipboard { self.clipboardMonitor.start() }
            self.queue.async { self.scheduleReconfigure() }
        }
    }

    private func applySettingsChange(from old: StreamSettings) {
        audioSendEnabled = settings.audioEnabled
        targetBitrate = Self.bitrate(for: settings)
        if settings.maxBitrateMbps != old.maxBitrateMbps {
            currentBitrate = targetBitrate
            encoder?.setBitrate(currentBitrate)
        }
        if settings.frameRate != old.frameRate {
            encoder?.setFrameRate(settings.frameRate)
        }
        if settings.codec != old.codec {
            replaceEncoder(nil)
            requestKeyframe()
        }
        if settings.localCursor != old.localCursor {
            let on = settings.localCursor
            DispatchQueue.main.async { on ? self.cursorMonitor.start() : self.cursorMonitor.stop() }
        }
        if settings.displayMode != old.displayMode || settings.desktopScale != old.desktopScale
            || settings.frameRate != old.frameRate || settings.resolutionScale != old.resolutionScale
            || settings.localCursor != old.localCursor || settings.audioEnabled != old.audioEnabled {
            scheduleReconfigure()
        }
    }

    static func bitrate(for s: StreamSettings) -> Int {
        min(max(s.maxBitrateMbps, 2), 200) * 1_000_000
    }

    // MARK: - 영상 흐름 제어

    private var framesInFlight: UInt32 { (nextFrameID &- 1) &- lastAckedFrameID }
    private var canSendFrame: Bool { framesInFlight + UInt32(encodingCount) < maxFramesInFlight }

    private func captured(_ pixelBuffer: CVPixelBuffer) {
        guard started, !ended else { return }
        latestPixelBuffer = pixelBuffer
        if canSendFrame {
            encodeLatest()
        } else {
            // 네트워크가 밀리면 인코딩 전에 건너뜀 (P프레임 참조가 깨지지 않음). 최신 화면만 기억
            pendingFrame = true
            congestionSkips += 1
        }
    }

    private func encodeLatest() {
        guard let pixelBuffer = latestPixelBuffer, !ended else { return }
        pendingFrame = false
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if encoder == nil || encoder?.width != width || encoder?.height != height || encoder?.codec != settings.codec {
            do {
                let newEncoder = try VideoEncoder(codec: settings.codec, width: width, height: height,
                                                  frameRate: settings.frameRate, bitrate: currentBitrate)
                newEncoder.onOutput = { [weak self] output in
                    guard let self else { return }
                    self.queue.async { self.sendEncoded(output) }
                }
                replaceEncoder(newEncoder)
            } catch {
                sendError(error.localizedDescription)
                return
            }
            keyframeRequested = true
        }
        let force = keyframeRequested
        keyframeRequested = false
        encodingCount += 1
        encoder?.encode(pixelBuffer, forceKeyframe: force)
    }

    private func replaceEncoder(_ newEncoder: VideoEncoder?) {
        encoder?.onOutput = nil
        encoder?.invalidate()
        encoder = newEncoder
        encodingCount = 0
    }

    private func sendEncoded(_ output: VideoEncoder.Output?) {
        encodingCount = max(0, encodingCount - 1)
        guard let output, !ended else { return }
        let id = nextFrameID
        nextFrameID &+= 1
        if framesInFlight == 1 { lastAckTime = now }
        let frame = VideoFrame(frameID: id, isKeyframe: output.isKeyframe, codec: output.codec,
                               width: output.width, height: output.height,
                               parameterSets: output.parameterSets, sampleData: output.data)
        framesThisSecond += 1
        bytesThisSecond += output.data.count
        connection.send(.videoFrame(frame))
    }

    private func handleAck(_ id: UInt32) {
        // 순환(wrap) 안전 비교
        if id &- lastAckedFrameID < 0x8000_0000 {
            lastAckedFrameID = id
            lastAckTime = now
        }
        if pendingFrame && canSendFrame {
            encodeLatest()
        }
    }

    func requestKeyframe() {
        keyframeRequested = true
        guard latestPixelBuffer != nil else { return }
        if canSendFrame { encodeLatest() } else { pendingFrame = true }
    }

    private func captureStopped(_ error: Error?) {
        guard !ended else { return }
        log.error("capture stopped, restarting")
        scheduleReconfigure()
    }

    /// 캡처 대상이 바뀐 직후 (queue에서 호출)
    func didReconfigure() {
        latestPixelBuffer = nil
        pendingFrame = false
        keyframeRequested = true
    }

    // MARK: - 타이머

    private func startTimers() {
        let stats = DispatchSource.makeTimerSource(queue: queue)
        stats.schedule(deadline: .now() + 1, repeating: 1)
        stats.setEventHandler { [weak self] in self?.tick() }
        stats.resume()

        let cursor = DispatchSource.makeTimerSource(queue: queue)
        cursor.schedule(deadline: .now() + 0.5, repeating: 1.0 / 30.0, leeway: .milliseconds(5))
        cursor.setEventHandler { [weak self] in self?.pollCursorPosition() }
        cursor.resume()
        timers = [stats, cursor]
    }

    private func tick() {
        // 적응형 비트레이트: 밀림이 생기면 낮추고, 3초간 원활하면 서서히 올림
        if congestionSkips > 2 {
            currentBitrate = max(2_000_000, Int(Double(currentBitrate) * 0.8))
            encoder?.setBitrate(currentBitrate)
            calmSeconds = 0
        } else {
            calmSeconds += 1
            if calmSeconds >= 3, currentBitrate < targetBitrate {
                currentBitrate = min(targetBitrate, Int(Double(currentBitrate) * 1.15))
                encoder?.setBitrate(currentBitrate)
            }
        }
        congestionSkips = 0

        // ACK가 오래 안 오면 막힘 해소
        if framesInFlight > 0, now - lastAckTime > 2.5 {
            lastAckedFrameID = nextFrameID &- 1
            lastAckTime = now
            requestKeyframe()
        }

        if activeDisplayID != 0 {
            injector.displayBounds = CGDisplayBounds(activeDisplayID)
        }

        let status = SessionStatus(deviceName: hello?.deviceName ?? "iPad", mode: activeMode,
                                   streamWidth: streamSize.width, streamHeight: streamSize.height,
                                   fps: framesThisSecond, mbps: Double(bytesThisSecond * 8) / 1_000_000,
                                   codec: settings.codec)
        framesThisSecond = 0
        bytesThisSecond = 0
        Task { @MainActor in
            self.delegate?.session(self, didUpdate: status)
        }
    }

    /// Mac 쪽에서 커서가 움직였을 때(본체 마우스, 앱의 커서 이동 등) iPad 커서 위치 갱신
    private func pollCursorPosition() {
        guard started, settings.localCursor else { return }
        guard now - injector.lastPointerInjection > 0.3 else { return }
        guard let location = CGEvent(source: nil)?.location else { return }
        guard hypot(location.x - lastCursorSent.x, location.y - lastCursorSent.y) >= 1 else { return }
        lastCursorSent = location
        let b = injector.displayBounds
        guard b.width > 0, b.height > 0 else { return }
        connection.send(.cursorPosition(x: Float((location.x - b.minX) / b.width),
                                        y: Float((location.y - b.minY) / b.height)))
    }
}
