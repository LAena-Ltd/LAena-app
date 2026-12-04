import Foundation
import Carbon

/// Mac의 입력 소스(한/영) 전환. iPad는 Ctrl+Space·Caps Lock을 자체적으로 가로채므로
/// iPad에서 지정한 '한/영 키'를 누르면 Mac 쪽에서 직접 입력 소스를 바꾼다.
enum InputSourceSwitcher {
    /// 활성화된 키보드 입력 소스 사이를 순환 (보통 ABC ↔ 두벌식)
    static func toggle() {
        DispatchQueue.main.async {
            let sources = selectableSources()
            guard sources.count >= 2,
                  let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
            let currentID = sourceID(current)
            let index = sources.firstIndex(where: { sourceID($0) == currentID }) ?? -1
            let next = sources[(index + 1) % sources.count]
            select(next)
        }
    }

    /// 유니코드 텍스트를 넣기 전, 한글 IME가 합성 이벤트를 가로채지 않도록 영문 배열로 맞춘다
    static func ensureASCIICapableLayout() {
        let work = {
            guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
            if stringProperty(current, kTISPropertyInputSourceType) == str(kTISTypeKeyboardLayout),
               boolProperty(current, kTISPropertyInputSourceIsASCIICapable) {
                return
            }
            if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
                TISSelectInputSource(ascii)
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
    }

    // MARK: - 내부

    private static func select(_ source: TISInputSource) {
        let target = sourceID(source)
        TISSelectInputSource(source)
        // CJK 입력기는 가끔 첫 선택이 반영되지 않아 한 번 더 확인
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard let now = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
            if sourceID(now) != target { TISSelectInputSource(source) }
        }
    }

    private static func selectableSources() -> [TISInputSource] {
        let filter: [String: Any] = [
            str(kTISPropertyInputSourceCategory): str(kTISCategoryKeyboardInputSource),
            str(kTISPropertyInputSourceIsSelectCapable): true,
            str(kTISPropertyInputSourceIsEnabled): true,
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue()
                as? [TISInputSource] else { return [] }
        let layout = str(kTISTypeKeyboardLayout)
        let inputMode = str(kTISTypeKeyboardInputMode)
        return list.filter { source in
            let type = stringProperty(source, kTISPropertyInputSourceType)
            return type == layout || type == inputMode
        }
    }

    private static func str(_ value: CFString?) -> String {
        (value as String?) ?? ""
    }

    private static func sourceID(_ source: TISInputSource) -> String {
        stringProperty(source, kTISPropertyInputSourceID) ?? ""
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString?) -> String? {
        guard let key, let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func boolProperty(_ source: TISInputSource, _ key: CFString?) -> Bool {
        guard let key, let pointer = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
}
