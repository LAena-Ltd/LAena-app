import UIKit
import Combine
import AVFoundation
import Network

struct ConnectTarget: Hashable, Identifiable {
    let name: String
    let endpoint: NWEndpoint
    /// USB 케이블로만 보이는 Mac (Wi‑Fi에서는 안 보임)
    var isWiredOnly = false
    var id: String { name }
    var keychainAccount: String { "client:\(name)" }

    /// USB 케이블로만 이어진 Mac (주소는 쓰지 않음)
    static func wired(_ name: String) -> ConnectTarget {
        ConnectTarget(name: name, endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: PadDeskWired.port)!),
                      isWiredOnly: true)
    }
}

/// 네트워크 스레드에서 프레임 수/바이트를 세는 카운터
final class FrameCounter {
    private let lock = NSLock()
    private var frames = 0
    private var bytes = 0

    func add(_ size: Int) {
        lock.lock(); frames += 1; bytes += size; lock.unlock()
    }

    func drain() -> (frames: Int, bytes: Int) {
        lock.lock(); defer { frames = 0; bytes = 0; lock.unlock() }
        return (frames, bytes)
    }
}

/// 원격 화면 세션 (전체 화면)
final class RemoteSessionViewController: UIViewController {
    let target: ConnectTarget
    var password: String
    let settings = ClientSettings.shared
    let connection = RemoteConnection()
    let frameCounter = FrameCounter()
    let audioPlayer = AudioStreamPlayer()
    /// 이번 연결이 밖(Tailscale·LTE)인지
    var isRemoteSession = false
    private var warnedPermissions = false

    let rootView = SessionRootView()
    let zoomContainer = UIView()
    let videoView = VideoRendererView()
    lazy var renderer = VideoStreamRenderer(layer: videoView.displayLayer)
    let cursorLayer = CALayer()
    let keyboardView = KeyboardCaptureView()
    let accessoryBar = KeyAccessoryBar()
    let pointer = PointerController()
    let toolbar = SessionToolbar()
    let overlay = StatusOverlayView()
    let statsLabel = PaddingLabel()
    let toastLabel = PaddingLabel()

    var videoSize = CGSize(width: 4, height: 3)
    var hostInfo: HostHello?
    var cursorImage: CursorImage?
    var cursorPosition = CGPoint(x: 0.5, y: 0.5)
    var zoomScale: CGFloat = 1
    var zoomTranslation = CGPoint.zero
    var pinchAnchor = CGPoint.zero
    var lastSentPixelSize = CGSize.zero
    var resizeTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    var tickTimer: Timer?
    var rttMs: Double = 0
    var isConnected = false
    var everConnected = false
    var didStart = false
    var reconnectAttempts = 0
    var reconnectOnForeground = false
    var closing = false
    private var wiredWatch: AnyCancellable?

    init(target: ConnectTarget, password: String) {
        self.target = target
        self.password = password
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() { view = rootView }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    /// 화면 가장자리 스와이프가 바로 iPad 시스템 동작(제어 센터 등)으로 가지 않게
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        rootView.backgroundColor = .black
        setupViews()
        setupPointer()
        setupKeyboard()
        setupToolbar()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidEnterBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillEnterForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)

        // Wi‑Fi로 보는 중에 USB 케이블을 꽂으면 유선으로 바꿈
        wiredWatch = PadDeskWiredLink.shared.$hostName
            .receive(on: DispatchQueue.main)
            .sink { [weak self] name in self?.wiredBecameAvailable(name) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        keyboardView.becomeFirstResponder()
        if !didStart {
            didStart = true
            connect()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 화면 구성

    private func setupViews() {
        rootView.addSubview(zoomContainer)
        zoomContainer.addSubview(videoView)

        cursorLayer.zPosition = 10
        cursorLayer.contentsGravity = .resize
        cursorLayer.isHidden = true
        cursorLayer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
                               "hidden": NSNull(), "anchorPoint": NSNull()]
        cursorLayer.contents = Self.defaultCursorImage
        zoomContainer.layer.addSublayer(cursorLayer)

        rootView.addSubview(keyboardView)

        statsLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statsLabel.textColor = .white
        statsLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        statsLabel.layer.cornerRadius = 8
        statsLabel.clipsToBounds = true
        statsLabel.isHidden = true
        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(statsLabel)

        toastLabel.font = .systemFont(ofSize: 14, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toastLabel.layer.cornerRadius = 12
        toastLabel.clipsToBounds = true
        toastLabel.numberOfLines = 2
        toastLabel.textAlignment = .center
        toastLabel.alpha = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(toastLabel)

        toolbar.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(toolbar)

        overlay.frame = rootView.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isHidden = true
        overlay.alpha = 0
        rootView.addSubview(overlay)

        let guide = rootView.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            toolbar.centerXAnchor.constraint(equalTo: rootView.centerXAnchor),
            toolbar.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 8),
            toolbar.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -8),
            statsLabel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 60),
            statsLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 10),
            toastLabel.centerXAnchor.constraint(equalTo: rootView.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -30),
            toastLabel.widthAnchor.constraint(lessThanOrEqualTo: rootView.widthAnchor, constant: -60),
        ])

        rootView.onLayout = { [weak self] in
            self?.layoutVideo()
            self?.scheduleResizeIfNeeded()
        }
        renderer.onVideoSize = { [weak self] size in
            guard let self else { return }
            self.videoSize = size
            self.layoutVideo()
        }
    }

    private func setupPointer() {
        pointer.mode = settings.pointerMode
        pointer.speed = CGFloat(settings.trackpadSpeed)
        pointer.invertScroll = settings.invertScroll
        pointer.install(on: rootView, content: zoomContainer)
        let conn = connection
        pointer.send = { [weak self] message in
            guard self?.isConnected == true else { return }
            conn.send(message)
        }
        pointer.onCursorChanged = { [weak self] p in
            guard let self else { return }
            self.cursorPosition = p
            self.updateCursorLayer()
            self.ensureCursorVisible()
        }
        pointer.onPinch = { [weak self] g in self?.handlePinch(g) }
        pointer.onUserInteraction = { [weak self] in
            guard let self, !self.keyboardView.isFirstResponder, self.presentedViewController == nil else { return }
            self.keyboardView.becomeFirstResponder()
        }
        pointer.shouldIgnoreTouch = { [weak self] touch in
            guard let self, let view = touch.view else { return false }
            return view.isDescendant(of: self.toolbar) || view.isDescendant(of: self.overlay)
        }
        rootView.onIndirectBegan = { [weak self] touch, event in self?.pointer.indirectTouchBegan(touch, event: event) }
        rootView.onIndirectMoved = { [weak self] touch in self?.pointer.indirectTouchMoved(touch) }
        rootView.onIndirectEnded = { [weak self] touch in self?.pointer.indirectTouchEnded(touch) }
    }

    // MARK: - 연결

    func connect() {
        closing = false
        isConnected = false
        // USB 케이블로 이어져 있으면 유선이 먼저
        let wired = PadDeskWiredLink.shared.take(for: target.name)
        if wired == nil && target.isWiredOnly {
            overlay.show(title: "USB 케이블 연결이 끊겼습니다",
                         message: "케이블을 다시 꽂거나, 같은 Wi‑Fi에서 Mac을 다시 고르세요.",
                         spinner: false,
                         primary: ("다시 시도", { [weak self] in
                             self?.reconnectAttempts = 0
                             self?.connect()
                         }),
                         secondary: ("닫기", { [weak self] in self?.close() }))
            return
        }
        overlay.show(title: wired != nil ? "\(target.name)에 USB로 연결하는 중…" : "\(target.name)에 연결하는 중…",
                     spinner: true,
                     secondary: ("취소", { [weak self] in self?.close() }))

        let pixel = currentPixelSize()
        lastSentPixelSize = pixel
        let hello = ClientHello(protocolVersion: PadDeskProtocol.version,
                                deviceName: UIDevice.current.name,
                                pixelWidth: Int(pixel.width), pixelHeight: Int(pixel.height),
                                screenScale: Double(traitCollection.displayScale),
                                settings: settings.stream)

        let conn = connection
        let renderer = self.renderer
        let counter = frameCounter
        renderer.onNeedKeyframe = { conn.send(.requestKeyframe) }
        conn.queue.async { renderer.reset() }
        conn.onVideoFrame = { frame in
            counter.add(frame.sampleData.count)
            renderer.enqueue(frame)
        }
        let player = audioPlayer
        conn.onAudio = { chunk in player.enqueue(chunk) }
        conn.autoRemoteQuality = settings.autoRemoteQuality
        conn.onEvent = { [weak self] event in self?.handle(event) }
        if let wired {
            conn.connect(wired: wired, password: password, hello: hello)
        } else {
            conn.connect(endpoint: target.endpoint, password: password, hello: hello)
        }
    }

    /// USB 대기 연결이 생겼을 때: Wi‑Fi로 보는 중이면 유선으로 다시 연결
    private func wiredBecameAvailable(_ name: String?) {
        guard let name, name == target.name, isConnected, !connection.isWired, !closing else { return }
        connection.send(.releaseAllKeys)
        pointer.cancelAll()
        audioPlayer.stop()
        tickTimer?.invalidate()
        tickTimer = nil
        reconnectAttempts = 0
        connect()
    }

    private func handle(_ event: RemoteConnection.Event) {
        switch event {
        case .connected(let info, let remote):
            isConnected = true
            isRemoteSession = remote
            if settings.stream.audioEnabled { audioPlayer.start() }
            everConnected = true
            reconnectAttempts = 0
            KeychainStore.save(password, account: target.keychainAccount)
            applyHostInfo(info)
            overlay.hide()
            startTicking()
            keyboardView.becomeFirstResponder()
            if let notice = info.notice {
                showToast(notice)
            } else if connection.isWired {
                showToast("USB 케이블로 연결됨 — 유선이 Wi‑Fi보다 먼저 쓰입니다")
            } else if remote && settings.autoRemoteQuality {
                showToast("밖에서 접속 중 — 끊김을 줄이도록 화질을 낮췄습니다")
            }
            showHelpIfFirstTime()
        case .displayInfo(let info):
            applyHostInfo(info)
            if let notice = info.notice { showToast(notice) }
        case .cursorImage(let image):
            cursorImage = image
            cursorLayer.contents = UIImage(data: image.png)?.cgImage ?? Self.defaultCursorImage
            updateCursorLayer()
        case .cursorPosition(let x, let y):
            pointer.remoteCursorMoved(to: CGPoint(x: CGFloat(x), y: CGFloat(y)))
        case .clipboard(let text):
            UIPasteboard.general.string = text
            showToast("Mac에서 복사한 내용을 iPad에서도 붙여넣을 수 있습니다")
        case .pong(let sent):
            rttMs = Double(monotonicNanos() &- sent) / 1_000_000
        case .error(let message):
            overlay.show(title: "Mac에서 문제가 발생했습니다", message: message, spinner: false,
                         primary: ("확인", { [weak self] in self?.overlay.hide() }),
                         secondary: ("연결 끊기", { [weak self] in self?.close() }))
        case .closed(let reason):
            handleClosed(reason)
        }
    }

    private func applyHostInfo(_ info: HostHello) {
        hostInfo = info
        warnAboutPermissions(info)
        pointer.remoteDisplaySize = CGSize(width: info.displayWidthPoints, height: info.displayHeightPoints)
        updateCursorLayer()
        refreshSettingsMenu()
    }

    /// Mac 권한이 꺼져 있으면 무엇이 안 되는지 바로 알려줌
    private func warnAboutPermissions(_ info: HostHello) {
        guard !warnedPermissions else { return }
        var problems: [String] = []
        if info.screenRecordingGranted == false { problems.append("화면 기록(꺼져 있으면 화면이 검게 나옴)") }
        if info.accessibilityGranted == false { problems.append("손쉬운 사용(꺼져 있으면 키보드·마우스가 안 먹힘)") }
        guard !problems.isEmpty else { return }
        warnedPermissions = true
        overlay.show(title: "Mac 권한을 확인하세요",
                     message: "Mac의 시스템 설정 > 개인정보 보호 및 보안에서 LAena Host의 다음 권한을 켠 뒤 Mac 앱을 다시 실행하세요.\n\n• "
                        + problems.joined(separator: "\n• "),
                     spinner: false, alignment: .left,
                     primary: ("확인", { [weak self] in self?.overlay.hide() }))
    }

    private func handleClosed(_ reason: RemoteConnection.CloseReason) {
        let wasConnected = isConnected
        isConnected = false
        audioPlayer.stop()
        tickTimer?.invalidate()
        tickTimer = nil
        pointer.cancelAll()
        updateCursorLayer()
        guard !closing else { return }

        switch reason {
        case .userInitiated:
            return
        case .authenticationFailed:
            KeychainStore.delete(account: target.keychainAccount)
            askPassword(message: everConnected ? "Mac의 비밀번호가 바뀌었습니다." : "비밀번호가 맞지 않습니다.")
        case .unreachable(let detail):
            if everConnected && reconnectAttempts < 4 {
                scheduleReconnect()
            } else {
                overlay.show(title: "\(target.name)에 연결할 수 없습니다",
                             message: "Mac에서 LAena Host가 실행 중인지, iPad와 같은 Wi-Fi에 있는지 확인하세요.\n(\(detail))",
                             spinner: false,
                             primary: ("다시 시도", { [weak self] in
                                 self?.reconnectAttempts = 0
                                 self?.connect()
                             }),
                             secondary: ("닫기", { [weak self] in self?.close() }))
            }
        case .disconnected(let detail):
            if UIApplication.shared.applicationState == .background {
                reconnectOnForeground = true
            } else if wasConnected && reconnectAttempts < 4 {
                scheduleReconnect()
            } else {
                overlay.show(title: "연결이 끊어졌습니다", message: detail, spinner: false,
                             primary: ("다시 연결", { [weak self] in
                                 self?.reconnectAttempts = 0
                                 self?.connect()
                             }),
                             secondary: ("닫기", { [weak self] in self?.close() }))
            }
        }
    }

    private func scheduleReconnect() {
        reconnectAttempts += 1
        overlay.show(title: "다시 연결하는 중…", spinner: true,
                     secondary: ("닫기", { [weak self] in self?.close() }))
        let delay = UInt64(reconnectAttempts) * 700_000_000
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !self.closing, !self.isConnected else { return }
            self.connect()
        }
    }

    private func askPassword(message: String) {
        overlay.hide()
        let alert = UIAlertController(title: "\(target.name) 비밀번호",
                                      message: "\(message)\nMac 메뉴 막대의 LAena Host에 표시된 비밀번호를 입력하세요.",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "비밀번호"
            field.keyboardType = .asciiCapable
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "닫기", style: .cancel) { [weak self] _ in self?.close() })
        alert.addAction(UIAlertAction(title: "연결", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let text = alert?.textFields?.first?.text ?? ""
            guard !text.isEmpty else { self.close(); return }
            self.password = text
            self.reconnectAttempts = 0
            self.connect()
        })
        present(alert, animated: true)
    }

    func close() {
        guard !closing else { return }
        closing = true
        if isConnected { connection.send(.releaseAllKeys) }
        pointer.cancelAll()
        audioPlayer.stop()
        connection.disconnect()
        tickTimer?.invalidate()
        tickTimer = nil
        keyboardView.softwareKeyboardVisible = false
        keyboardView.resignFirstResponder()
        dismiss(animated: true)
    }

    // MARK: - 앱 상태

    @objc private func appDidEnterBackground() {
        guard isConnected else { return }
        connection.send(.releaseAllKeys)
        pointer.cancelAll()
        reconnectOnForeground = true
        isConnected = false
        audioPlayer.stop()
        connection.disconnect()
    }

    @objc private func appWillEnterForeground() {
        guard reconnectOnForeground, !closing else { return }
        reconnectOnForeground = false
        reconnectAttempts = 0
        connect()
    }

    // MARK: - 주기 작업 (핑/통계)

    private func startTicking() {
        tickTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
        tick()
    }

    @objc private func tick() {
        guard isConnected else { return }
        connection.send(.ping(monotonicNanos()))
        let stats = frameCounter.drain()
        guard settings.showStats else {
            statsLabel.isHidden = true
            return
        }
        let mbps = Double(stats.bytes * 8) / 1_000_000
        let codec = settings.stream.codec == .h264 ? "H.264" : "HEVC"
        statsLabel.text = "지연(왕복) \(String(format: "%.1f", rttMs))ms · \(stats.frames)fps · "
            + "\(String(format: "%.1f", mbps))Mbps · \(Int(videoSize.width))×\(Int(videoSize.height)) \(codec)"
        statsLabel.isHidden = false
    }

    // MARK: - 크기 / 배치

    func currentPixelSize() -> CGSize {
        let scale = max(1, traitCollection.displayScale)
        var size = rootView.bounds.size
        if size.width < 10 || size.height < 10 {
            size = view.window?.bounds.size ?? CGSize(width: 1024, height: 768)
        }
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// 화면 회전·Stage Manager 창 크기 변경 → Mac 가상 디스플레이도 같은 비율로
    private func scheduleResizeIfNeeded() {
        guard isConnected else { return }
        let size = currentPixelSize()
        guard size.width > 0, size != lastSentPixelSize else { return }
        resizeTask?.cancel()
        resizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled, self.isConnected else { return }
            let current = self.currentPixelSize()
            guard current != self.lastSentPixelSize else { return }
            self.lastSentPixelSize = current
            self.connection.send(.resize(pixelWidth: Int(current.width), pixelHeight: Int(current.height),
                                         scale: Double(self.traitCollection.displayScale)))
        }
    }

    func layoutVideo() {
        let bounds = rootView.bounds
        guard bounds.width > 0, bounds.height > 0, videoSize.width > 0, videoSize.height > 0 else { return }
        let fit = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        zoomContainer.transform = .identity
        zoomContainer.frame = fit
        videoView.frame = zoomContainer.bounds
        applyZoom()
        updateCursorLayer()
    }

    func updateCursorLayer() {
        let p = cursorPosition
        let inside = (0...1).contains(p.x) && (0...1).contains(p.y)
        let visible = settings.stream.localCursor && isConnected && inside
        cursorLayer.isHidden = !visible
        guard visible else { return }
        let image = cursorImage ?? Self.defaultCursor
        let size = zoomContainer.bounds.size
        let displayWidth = CGFloat(hostInfo?.displayWidthPoints ?? Double(size.width))
        let factor = max(0.75, size.width / max(1, displayWidth))
        let width = CGFloat(image.width) * factor
        let height = CGFloat(image.height) * factor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        cursorLayer.anchorPoint = CGPoint(x: CGFloat(image.hotspotX / max(1, image.width)),
                                          y: CGFloat(image.hotspotY / max(1, image.height)))
        cursorLayer.position = CGPoint(x: p.x * size.width, y: p.y * size.height)
        CATransaction.commit()
    }

    // MARK: - 확대/축소

    func applyZoom() {
        let viewSize = rootView.bounds.size
        let size = zoomContainer.bounds.size
        let center = zoomContainer.center
        let s = zoomScale
        var t = zoomTranslation
        let w = size.width * s
        let h = size.height * s
        if w <= viewSize.width + 0.5 {
            t.x = viewSize.width / 2 - center.x
        } else {
            t.x = min(max(t.x, viewSize.width - center.x - w / 2), w / 2 - center.x)
        }
        if h <= viewSize.height + 0.5 {
            t.y = viewSize.height / 2 - center.y
        } else {
            t.y = min(max(t.y, viewSize.height - center.y - h / 2), h / 2 - center.y)
        }
        zoomTranslation = t
        zoomContainer.transform = CGAffineTransform(translationX: t.x, y: t.y).scaledBy(x: s, y: s)
    }

    func handlePinch(_ g: UIPinchGestureRecognizer) {
        let anchor = g.location(in: rootView)
        switch g.state {
        case .began:
            pinchAnchor = anchor
            g.scale = 1
        case .changed:
            let center = zoomContainer.center
            let newScale = min(max(zoomScale * g.scale, 1), 6)
            // 이전 손가락 위치 아래의 콘텐츠 점이 새 손가락 위치로 오도록 (확대 + 이동)
            let q = CGPoint(x: (pinchAnchor.x - center.x - zoomTranslation.x) / zoomScale,
                            y: (pinchAnchor.y - center.y - zoomTranslation.y) / zoomScale)
            zoomScale = newScale
            zoomTranslation = CGPoint(x: anchor.x - center.x - newScale * q.x,
                                      y: anchor.y - center.y - newScale * q.y)
            pinchAnchor = anchor
            g.scale = 1
            applyZoom()
        default:
            if zoomScale < 1.08 { resetZoom(animated: true) }
        }
    }

    func resetZoom(animated: Bool) {
        zoomScale = 1
        zoomTranslation = .zero
        if animated {
            UIView.animate(withDuration: 0.25) { self.applyZoom() }
        } else {
            applyZoom()
        }
    }

    /// 확대 상태에서 커서가 화면 밖으로 나가면 따라가며 이동
    private func ensureCursorVisible() {
        guard zoomScale > 1.01 else { return }
        let local = CGPoint(x: cursorPosition.x * zoomContainer.bounds.width,
                            y: cursorPosition.y * zoomContainer.bounds.height)
        let p = zoomContainer.convert(local, to: rootView)
        let safe = rootView.bounds.insetBy(dx: 50, dy: 50)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if p.x < safe.minX { dx = safe.minX - p.x } else if p.x > safe.maxX { dx = safe.maxX - p.x }
        if p.y < safe.minY { dy = safe.minY - p.y } else if p.y > safe.maxY { dy = safe.maxY - p.y }
        guard dx != 0 || dy != 0 else { return }
        zoomTranslation.x += dx
        zoomTranslation.y += dy
        applyZoom()
    }

    // MARK: - 토스트

    func showToast(_ text: String) {
        toastLabel.text = text
        UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 1 }
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.3) { self.toastLabel.alpha = 0 }
        }
    }

    // MARK: - 기본 커서 (Mac에서 커서 모양을 받기 전)

    static let defaultCursor = CursorImage(hotspotX: 4, hotspotY: 3, width: 17, height: 24, png: Data())

    static let defaultCursorImage: CGImage? = {
        let size = CGSize(width: 17, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 4, y: 3))
            path.addLine(to: CGPoint(x: 4, y: 19))
            path.addLine(to: CGPoint(x: 8, y: 15.5))
            path.addLine(to: CGPoint(x: 10.8, y: 21.5))
            path.addLine(to: CGPoint(x: 13.2, y: 20.4))
            path.addLine(to: CGPoint(x: 10.5, y: 14.6))
            path.addLine(to: CGPoint(x: 15.5, y: 14.6))
            path.close()
            path.lineJoinStyle = .round
            UIColor.black.setFill()
            path.fill()
            UIColor.white.setStroke()
            path.lineWidth = 1.4
            path.stroke()
        }
        return image.cgImage
    }()
}

/// 안쪽 여백이 있는 라벨
final class PaddingLabel: UILabel {
    var insets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right,
                      height: size.height + insets.top + insets.bottom)
    }
}
