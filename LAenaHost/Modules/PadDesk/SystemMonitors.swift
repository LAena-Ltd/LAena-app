import AppKit

/// 현재 Mac 커서 모양을 감시해 바뀌면 PNG로 전달 → iPad가 커서를 직접 그려서 커서 지연이 0
final class CursorMonitor {
    /// 메인 스레드에서 호출됨
    var onChange: ((CursorImage) -> Void)?
    private var timer: Timer?
    private var lastSignature: Int?

    func start() {
        stop()
        lastSignature = nil
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func resend() {
        lastSignature = nil
        poll()
    }

    private func poll() {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        // iPad Retina에서 선명하도록 2배 해상도로 래스터화
        var rect = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
        let signature = Self.signature(cgImage, hotspot: cursor.hotSpot)
        guard signature != lastSignature else { return }
        lastSignature = signature
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        onChange?(CursorImage(hotspotX: Float(cursor.hotSpot.x), hotspotY: Float(cursor.hotSpot.y),
                              width: Float(size.width), height: Float(size.height), png: png))
    }

    private static func signature(_ image: CGImage, hotspot: NSPoint) -> Int {
        var hasher = Hasher()
        hasher.combine(image.width)
        hasher.combine(image.height)
        hasher.combine(hotspot.x)
        hasher.combine(hotspot.y)
        if let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        }
        return hasher.finalize()
    }
}

/// Mac 클립보드 변경을 감시해 iPad로 보낸다 (텍스트만)
final class ClipboardMonitor {
    /// 메인 스레드에서 호출됨
    var onChange: ((String) -> Void)?
    private var timer: Timer?
    private var lastChangeCount = 0

    func start() {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// iPad에서 받은 텍스트를 Mac 클립보드에 넣음 (다시 iPad로 되돌려 보내지 않도록 changeCount 기억)
    func setString(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        lastChangeCount = pasteboard.changeCount
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string), !text.isEmpty,
              text.utf8.count < 4_000_000 else { return }
        onChange?(text)
    }
}
