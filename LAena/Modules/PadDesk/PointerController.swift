import UIKit

/// 터치·트랙패드·마우스·Apple Pencil 입력을 Mac 마우스 이벤트로 바꾼다.
///
/// 트랙패드 모드: 한 손가락 이동 = 커서 이동, 탭 = 클릭, 두 손가락 탭 = 우클릭,
///               길게 누른 뒤 이동 = 드래그, 두 손가락 = 스크롤, 핀치 = 확대
/// 터치 모드:     탭 = 그 위치 클릭, 끌기 = 드래그, 길게 누르기 = 우클릭, 두 손가락 = 스크롤
/// 연결된 마우스/트랙패드는 iPad 포인터 위치가 그대로 Mac 커서 위치가 된다.
@MainActor
final class PointerController: NSObject, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    var mode: PointerMode = .trackpad
    var speed: CGFloat = 1.5
    var invertScroll = false
    /// Mac 디스플레이 크기(포인트). 스크롤 거리를 화면에 보이는 만큼 맞추는 데 사용
    var remoteDisplaySize = CGSize(width: 1366, height: 1024)

    /// 정규화된 커서 위치 (0~1)
    private(set) var cursor = CGPoint(x: 0.5, y: 0.5)

    var send: ((Message) -> Void)?
    var onCursorChanged: ((CGPoint) -> Void)?
    var onPinch: ((UIPinchGestureRecognizer) -> Void)?
    var onUserInteraction: (() -> Void)?
    /// true를 돌려주면 그 터치는 무시 (툴바 등)
    var shouldIgnoreTouch: ((UITouch) -> Bool)?

    private weak var hostView: UIView?
    private weak var contentView: UIView?

    private var tap = UITapGestureRecognizer()
    private var twoFingerTap = UITapGestureRecognizer()
    private var pan = UIPanGestureRecognizer()
    private var longPress = UILongPressGestureRecognizer()
    private var scrollPan = UIPanGestureRecognizer()
    private var pointerScroll = UIPanGestureRecognizer()
    private var pinch = UIPinchGestureRecognizer()
    private var hover: UIHoverGestureRecognizer?

    private var lastLocalMove: TimeInterval = 0
    private var lastTouchWasPencil = false
    private var dragging = false
    private var longPressLast = CGPoint.zero
    private var pointerButtons: [ObjectIdentifier: UInt8] = [:]

    private var momentumLink: CADisplayLink?
    private var momentumVelocity = CGPoint.zero
    private var momentumBegan = false

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - 설치

    func install(on host: UIView, content: UIView) {
        hostView = host
        contentView = content
        let fingers = [UITouch.TouchType.direct.rawValue, UITouch.TouchType.pencil.rawValue].map { NSNumber(value: $0) }

        tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.allowedTouchTypes = fingers

        twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = fingers

        pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = fingers

        longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 12
        longPress.allowedTouchTypes = fingers

        scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        scrollPan.allowedTouchTypes = fingers

        // 연결된 트랙패드/마우스 휠 스크롤만 받는 인식기
        pointerScroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        pointerScroll.allowedScrollTypesMask = .all
        pointerScroll.allowedTouchTypes = []

        pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = fingers

        let hoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover = hoverRecognizer

        for g in [tap, twoFingerTap, pan, longPress, scrollPan, pointerScroll, pinch, hoverRecognizer] as [UIGestureRecognizer] {
            g.delegate = self
            host.addGestureRecognizer(g)
        }
        // iPad 자체 포인터는 숨기고 Mac 커서를 직접 그림
        host.addInteraction(UIPointerInteraction(delegate: self))
    }

    // MARK: - 커서

    func setCursor(_ p: CGPoint, sendMove: Bool = true) {
        cursor = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        lastLocalMove = now
        onCursorChanged?(cursor)
        if sendMove {
            send?(.pointerMove(x: Float(cursor.x), y: Float(cursor.y)))
        }
    }

    /// Mac 쪽에서 커서가 움직였을 때 (iPad에서 막 움직인 직후에는 무시)
    func remoteCursorMoved(to p: CGPoint) {
        guard now - lastLocalMove > 0.4 else { return }
        cursor = p
        onCursorChanged?(p)
    }

    private func normalized(_ location: CGPoint) -> CGPoint {
        guard let content = contentView, content.bounds.width > 0, content.bounds.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        return CGPoint(x: location.x / content.bounds.width, y: location.y / content.bounds.height)
    }

    private func location(of g: UIGestureRecognizer) -> CGPoint {
        normalized(g.location(in: contentView))
    }

    /// 화면에 실제로 보이는 콘텐츠 크기 (확대 반영)
    private var visibleContentSize: CGSize {
        guard let content = contentView, let host = hostView else { return CGSize(width: 1, height: 1) }
        let rect = content.convert(content.bounds, to: host)
        return CGSize(width: max(1, rect.width), height: max(1, rect.height))
    }

    private func button(_ index: UInt8, down: Bool) {
        send?(.pointerButton(button: index, down: down, x: Float(cursor.x), y: Float(cursor.y)))
    }

    private func click(_ index: UInt8) {
        button(index, down: true)
        button(index, down: false)
    }

    private var directMode: Bool { mode == .touch || lastTouchWasPencil }

    // MARK: - 제스처 처리

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        stopMomentum()
        if directMode { setCursor(location(of: g)) }
        click(0)
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        stopMomentum()
        if directMode { setCursor(location(of: g)) }
        click(1)
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let host = hostView else { return }
        if directMode {
            // 터치 모드: 그대로 드래그
            switch g.state {
            case .began:
                stopMomentum()
                let translation = g.translation(in: contentView)
                let start = g.location(in: contentView)
                setCursor(normalized(CGPoint(x: start.x - translation.x, y: start.y - translation.y)))
                button(0, down: true)
                dragging = true
                setCursor(location(of: g))
            case .changed:
                setCursor(location(of: g))
            default:
                setCursor(location(of: g))
                if dragging { button(0, down: false) }
                dragging = false
            }
            return
        }
        // 트랙패드 모드: 상대 이동 + 가속
        if g.state == .began { stopMomentum() }
        let delta = g.translation(in: host)
        g.setTranslation(.zero, in: host)
        moveRelative(delta, velocity: g.velocity(in: host))
    }

    private func moveRelative(_ delta: CGPoint, velocity: CGPoint) {
        let fingerSpeed = hypot(velocity.x, velocity.y)
        let acceleration = 1 + min(fingerSpeed / 900, 2.2)   // 천천히 = 정밀, 빠르게 = 멀리
        let gain = speed * acceleration
        let size = visibleContentSize
        setCursor(CGPoint(x: cursor.x + delta.x * gain / size.width,
                          y: cursor.y + delta.y * gain / size.height))
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard let host = hostView else { return }
        if directMode {
            // 터치 모드: 길게 누르기 = 우클릭
            if g.state == .began {
                setCursor(location(of: g))
                click(1)
            }
            return
        }
        // 트랙패드 모드: 길게 누른 뒤 움직이면 드래그
        switch g.state {
        case .began:
            stopMomentum()
            longPressLast = g.location(in: host)
            button(0, down: true)
            dragging = true
        case .changed:
            let p = g.location(in: host)
            let delta = CGPoint(x: p.x - longPressLast.x, y: p.y - longPressLast.y)
            longPressLast = p
            moveRelative(delta, velocity: .zero)
        default:
            if dragging { button(0, down: false) }
            dragging = false
        }
    }

    private var scrollActive = false

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        guard let host = hostView else { return }
        // 핀치(확대) 중에는 스크롤 대신 화면 이동만
        if g === scrollPan, pinch.state == .began || pinch.state == .changed {
            g.setTranslation(.zero, in: host)
            if scrollActive {
                scrollActive = false
                send?(.scroll(dx: 0, dy: 0, phase: .cancelled, momentum: .none))
            }
            return
        }
        let size = visibleContentSize
        // 화면에서 손가락이 움직인 만큼 Mac 콘텐츠가 움직이도록 환산
        let factorX = remoteDisplaySize.width / size.width
        let factorY = remoteDisplaySize.height / size.height
        let sign: CGFloat = invertScroll ? -1 : 1
        let t = g.translation(in: host)
        g.setTranslation(.zero, in: host)
        let dx = Float(t.x * factorX * sign)
        let dy = Float(t.y * factorY * sign)

        switch g.state {
        case .began:
            stopMomentum()
            scrollActive = true
            send?(.scroll(dx: 0, dy: 0, phase: .began, momentum: .none))
            if dx != 0 || dy != 0 { send?(.scroll(dx: dx, dy: dy, phase: .changed, momentum: .none)) }
        case .changed:
            if !scrollActive {
                scrollActive = true
                send?(.scroll(dx: 0, dy: 0, phase: .began, momentum: .none))
            }
            send?(.scroll(dx: dx, dy: dy, phase: .changed, momentum: .none))
        case .ended:
            guard scrollActive else { return }
            scrollActive = false
            send?(.scroll(dx: 0, dy: 0, phase: .ended, momentum: .none))
            let v = g.velocity(in: host)
            startMomentum(CGPoint(x: v.x * factorX * sign, y: v.y * factorY * sign))
        default:
            guard scrollActive else { return }
            scrollActive = false
            send?(.scroll(dx: 0, dy: 0, phase: .cancelled, momentum: .none))
        }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        onPinch?(g)
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            setCursor(location(of: g))
        default:
            break
        }
    }

    // MARK: - 연결된 마우스/트랙패드 클릭 (세션 루트 뷰에서 전달)

    func indirectTouchBegan(_ touch: UITouch, event: UIEvent?) {
        stopMomentum()
        onUserInteraction?()
        var index: UInt8 = 0
        if let mask = event?.buttonMask {
            if mask.contains(.secondary) {
                index = 1
            } else if mask.contains(UIEvent.ButtonMask.button(3)) {
                index = 2
            }
        }
        pointerButtons[ObjectIdentifier(touch)] = index
        setCursor(normalized(touch.location(in: contentView)))
        button(index, down: true)
    }

    func indirectTouchMoved(_ touch: UITouch) {
        setCursor(normalized(touch.location(in: contentView)))
    }

    func indirectTouchEnded(_ touch: UITouch) {
        guard let index = pointerButtons.removeValue(forKey: ObjectIdentifier(touch)) else { return }
        setCursor(normalized(touch.location(in: contentView)))
        button(index, down: false)
    }

    /// 세션 종료/백그라운드 전환 시
    func cancelAll() {
        stopMomentum()
        if dragging { button(0, down: false) }
        dragging = false
        for index in pointerButtons.values { button(index, down: false) }
        pointerButtons.removeAll()
    }

    // MARK: - 관성 스크롤

    private func startMomentum(_ velocity: CGPoint) {
        stopMomentum()
        guard hypot(velocity.x, velocity.y) > 150 else { return }
        momentumVelocity = velocity
        momentumBegan = false
        let link = CADisplayLink(target: self, selector: #selector(stepMomentum(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    @objc private func stepMomentum(_ link: CADisplayLink) {
        let dt = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240.0), 1.0 / 30.0)
        // UIScrollView 기본 감속률(0.998/ms)과 동일
        let decay = CGFloat(pow(0.998, dt * 1000))
        momentumVelocity.x *= decay
        momentumVelocity.y *= decay
        if hypot(momentumVelocity.x, momentumVelocity.y) < 20 {
            stopMomentum()
            return
        }
        let dx = Float(momentumVelocity.x * CGFloat(dt))
        let dy = Float(momentumVelocity.y * CGFloat(dt))
        send?(.scroll(dx: dx, dy: dy, phase: .none, momentum: momentumBegan ? .continue : .begin))
        momentumBegan = true
    }

    func stopMomentum() {
        guard let link = momentumLink else { return }
        link.invalidate()
        momentumLink = nil
        if momentumBegan {
            send?(.scroll(dx: 0, dy: 0, phase: .none, momentum: .end))
        }
        momentumBegan = false
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if shouldIgnoreTouch?(touch) == true { return false }
        if touch.type == .pencil {
            lastTouchWasPencil = true
        } else if touch.type == .direct {
            lastTouchWasPencil = false
        }
        onUserInteraction?()
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === hover || other === hover { return true }
        // 두 손가락 스크롤 + 핀치 동시 인식 (확대 중 이동)
        let pair = [gestureRecognizer, other]
        return pair.contains(where: { $0 === scrollPan }) && pair.contains(where: { $0 === pinch })
    }

    // MARK: - UIPointerInteractionDelegate

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle.hidden()
    }
}
