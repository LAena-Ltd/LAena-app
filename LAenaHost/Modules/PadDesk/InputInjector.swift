import Foundation
import CoreGraphics
import AppKit

/// iPad에서 받은 입력을 CGEvent로 Mac에 주입한다.
/// 모든 메서드는 생성 시 넘긴 직렬 큐에서만 호출해야 한다.
final class InputInjector {
    private let queue: DispatchQueue
    private let source: CGEventSource?

    /// 스트리밍 중인 디스플레이의 전역 좌표(포인트, 좌상단 원점)
    var displayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())

    private var pressedKeys = Set<UInt16>()
    private var heldModifiers = Set<UInt16>()
    private var capsLockOn = false
    private var buttonsDown = Set<UInt8>()

    private(set) var lastPoint: CGPoint = .zero
    private(set) var lastPointerInjection: TimeInterval = 0

    private var lastClickTime: TimeInterval = 0
    private var lastClickPoint: CGPoint = .zero
    private var lastClickButton: UInt8 = 255
    private var clickCount: Int64 = 1

    private var repeatTimer: DispatchSourceTimer?
    private var repeatingKey: UInt16?
    private var scrollRemainder = CGPoint.zero

    init(queue: DispatchQueue) {
        self.queue = queue
        source = CGEventSource(stateID: .hidSystemState)
        // 주입 직후 Mac 본체의 실제 입력이 0.25초간 막히는 기본 동작 해제
        source?.localEventsSuppressionInterval = 0
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - 키보드

    func key(code: UInt16, down: Bool) {
        if code == MacKey.capsLock {
            // Mac의 Caps Lock은 누를 때만 상태가 바뀜
            if down {
                capsLockOn.toggle()
                postFlagsChanged(code)
            }
            return
        }
        if MacKey.modifiers.contains(code) {
            if down { heldModifiers.insert(code) } else { heldModifiers.remove(code) }
            postFlagsChanged(code)
            return
        }
        if down {
            pressedKeys.insert(code)
        } else {
            pressedKeys.remove(code)
        }
        postKey(code, down: down, autorepeat: false)
        if down {
            startRepeat(code)
        } else if repeatingKey == code {
            stopRepeat()
        }
    }

    /// 수정키 조합 단축키 한 번 누르기 (예: Cmd+V)
    func shortcut(_ code: UInt16, modifiers: [UInt16]) {
        for m in modifiers { key(code: m, down: true) }
        key(code: code, down: true)
        key(code: code, down: false)
        for m in modifiers.reversed() { key(code: m, down: false) }
    }

    /// 소프트웨어 키보드에서 온 완성된 텍스트 (유니코드 그대로 입력)
    func typeText(_ text: String) {
        for ch in text {
            switch ch {
            case "\n", "\r", "\r\n":
                tap(MacKey.returnKey)
            case "\t":
                tap(MacKey.tab)
            default:
                let units = Array(String(ch).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    units.withUnsafeBufferPointer { buffer in
                        event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                    }
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    func tap(_ code: UInt16) {
        postKey(code, down: true, autorepeat: false)
        postKey(code, down: false, autorepeat: false)
    }

    private var modifierFlags: CGEventFlags {
        var raw: UInt64 = 0
        for key in heldModifiers {
            switch key {
            case MacKey.command: raw |= CGEventFlags.maskCommand.rawValue | 0x08
            case MacKey.rightCommand: raw |= CGEventFlags.maskCommand.rawValue | 0x10
            case MacKey.shift: raw |= CGEventFlags.maskShift.rawValue | 0x02
            case MacKey.rightShift: raw |= CGEventFlags.maskShift.rawValue | 0x04
            case MacKey.option: raw |= CGEventFlags.maskAlternate.rawValue | 0x20
            case MacKey.rightOption: raw |= CGEventFlags.maskAlternate.rawValue | 0x40
            case MacKey.control: raw |= CGEventFlags.maskControl.rawValue | 0x01
            case MacKey.rightControl: raw |= CGEventFlags.maskControl.rawValue | 0x2000
            case MacKey.function: raw |= CGEventFlags.maskSecondaryFn.rawValue
            default: break
            }
        }
        if capsLockOn { raw |= CGEventFlags.maskAlphaShift.rawValue }
        return CGEventFlags(rawValue: raw)
    }

    private func postFlagsChanged(_ code: UInt16) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = modifierFlags
        event.post(tap: .cghidEventTap)
    }

    private func postKey(_ code: UInt16, down: Bool, autorepeat: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        var flags = modifierFlags
        if MacKey.navigation.contains(code) {
            // 실제 Apple 키보드의 화살표/탐색 키 이벤트와 동일한 플래그
            flags.insert(.maskSecondaryFn)
            if code >= MacKey.leftArrow && code <= MacKey.upArrow { flags.insert(.maskNumericPad) }
        }
        event.flags = flags
        if autorepeat {
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        }
        event.post(tap: .cghidEventTap)
    }

    /// 합성 이벤트는 macOS가 자동 반복을 만들어주지 않으므로 직접 반복 (시스템 설정 속도 사용)
    private func startRepeat(_ code: UInt16) {
        stopRepeat()
        repeatingKey = code
        let delay = min(max(0.15, NSEvent.keyRepeatDelay), 2.0)
        let interval = min(max(0.016, NSEvent.keyRepeatInterval), 1.0)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + delay, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.repeatingKey == code, self.pressedKeys.contains(code) else {
                self.stopRepeat()
                return
            }
            self.postKey(code, down: true, autorepeat: true)
        }
        timer.resume()
        repeatTimer = timer
    }

    private func stopRepeat() {
        repeatTimer?.cancel()
        repeatTimer = nil
        repeatingKey = nil
    }

    // MARK: - 마우스

    private func point(_ x: Float, _ y: Float) -> CGPoint {
        let b = displayBounds
        let nx = min(max(CGFloat(x), 0), 1)
        let ny = min(max(CGFloat(y), 0), 1)
        return CGPoint(x: b.minX + nx * max(0, b.width - 1), y: b.minY + ny * max(0, b.height - 1))
    }

    func move(x: Float, y: Float) {
        postMove(to: point(x, y))
    }

    private func postMove(to p: CGPoint) {
        let type: CGEventType
        let button: CGMouseButton
        if buttonsDown.contains(0) {
            type = .leftMouseDragged; button = .left
        } else if buttonsDown.contains(1) {
            type = .rightMouseDragged; button = .right
        } else if buttonsDown.contains(2) {
            type = .otherMouseDragged; button = .center
        } else {
            type = .mouseMoved; button = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: p, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - lastPoint.x).rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - lastPoint.y).rounded()))
        event.flags = modifierFlags
        event.post(tap: .cghidEventTap)
        lastPoint = p
        lastPointerInjection = now
    }

    func button(_ index: UInt8, down: Bool, x: Float, y: Float) {
        let p = point(x, y)
        if hypot(p.x - lastPoint.x, p.y - lastPoint.y) > 0.5 {
            postMove(to: p)
        }
        if down {
            let t = now
            // 더블/트리플 클릭 판정 (Mac 설정의 더블클릭 간격 사용)
            if index == lastClickButton,
               t - lastClickTime <= NSEvent.doubleClickInterval,
               hypot(p.x - lastClickPoint.x, p.y - lastClickPoint.y) <= 10 {   // 손가락 흔들림 허용
                clickCount += 1
            } else {
                clickCount = 1
            }
            lastClickTime = t
            lastClickPoint = p
            lastClickButton = index
            buttonsDown.insert(index)
        } else {
            guard buttonsDown.contains(index) else { return }
            buttonsDown.remove(index)
        }

        let type: CGEventType
        let button: CGMouseButton
        switch index {
        case 0: type = down ? .leftMouseDown : .leftMouseUp; button = .left
        case 1: type = down ? .rightMouseDown : .rightMouseUp; button = .right
        default: type = down ? .otherMouseDown : .otherMouseUp; button = .center
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: p, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        if index >= 2 {
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(index))
        }
        event.flags = modifierFlags
        event.post(tap: .cghidEventTap)
        lastPoint = p
        lastPointerInjection = now
    }

    /// 픽셀 단위 연속 스크롤 (트랙패드처럼 phase 포함 → Safari 등에서 자연스러운 탄성 스크롤)
    func scroll(dx: Float, dy: Float, phase: ScrollPhase, momentum: MomentumPhase) {
        scrollRemainder.x += CGFloat(dx)
        scrollRemainder.y += CGFloat(dy)
        let ix = Int32(scrollRemainder.x.rounded(.towardZero))
        let iy = Int32(scrollRemainder.y.rounded(.towardZero))
        scrollRemainder.x -= CGFloat(ix)
        scrollRemainder.y -= CGFloat(iy)

        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: iy, wheel2: ix, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(dx))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        event.flags = modifierFlags
        event.post(tap: .cghidEventTap)

        if phase == .ended || phase == .cancelled || momentum == .end {
            scrollRemainder = .zero
        }
    }

    // MARK: - 정리

    /// 연결이 끊기면 눌린 키/버튼을 모두 떼서 "키가 눌린 채로 남는" 문제 방지
    func releaseAll() {
        stopRepeat()
        for code in pressedKeys {
            postKey(code, down: false, autorepeat: false)
        }
        pressedKeys.removeAll()
        let modifiers = heldModifiers
        heldModifiers.removeAll()
        for code in modifiers {
            postFlagsChanged(code)
        }
        for index in buttonsDown {
            let type: CGEventType = index == 0 ? .leftMouseUp : (index == 1 ? .rightMouseUp : .otherMouseUp)
            let button: CGMouseButton = index == 0 ? .left : (index == 1 ? .right : .center)
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: lastPoint, mouseButton: button)?
                .post(tap: .cghidEventTap)
        }
        buttonsDown.removeAll()
    }
}
