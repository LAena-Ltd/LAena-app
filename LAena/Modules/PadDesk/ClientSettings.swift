import Foundation
import Combine

enum PointerMode: String, CaseIterable, Identifiable {
    /// 손가락을 트랙패드처럼 사용 (커서를 상대 이동)
    case trackpad
    /// 터치한 곳을 바로 클릭
    case touch

    var id: String { rawValue }
    var title: String { self == .trackpad ? "트랙패드 모드" : "터치 모드" }
}

/// Mac 입력 소스(한/영) 전환에 쓸 iPad 키보드 키
enum InputSourceKey: String, CaseIterable, Identifiable {
    case capsLock
    case rightCommand
    case rightOption
    case none

    var id: String { rawValue }
    var title: String {
        switch self {
        case .capsLock: return "Caps Lock"
        case .rightCommand: return "오른쪽 Command"
        case .rightOption: return "오른쪽 Option"
        case .none: return "사용 안 함"
        }
    }
}

/// iPad 앱 설정 (UserDefaults에 저장)
final class ClientSettings: ObservableObject {
    static let shared = ClientSettings()

    @Published var stream: StreamSettings { didSet { saveStream() } }
    @Published var pointerMode: PointerMode { didSet { defaults.set(pointerMode.rawValue, forKey: Keys.pointerMode) } }
    @Published var inputSourceKey: InputSourceKey { didSet { defaults.set(inputSourceKey.rawValue, forKey: Keys.inputSourceKey) } }
    @Published var trackpadSpeed: Double { didSet { defaults.set(trackpadSpeed, forKey: Keys.trackpadSpeed) } }
    @Published var invertScroll: Bool { didSet { defaults.set(invertScroll, forKey: Keys.invertScroll) } }
    @Published var showStats: Bool { didSet { defaults.set(showStats, forKey: Keys.showStats) } }
    @Published var manualHosts: [String] { didSet { defaults.set(manualHosts, forKey: Keys.manualHosts) } }
    /// 밖에서 접속하면 화질 상한 자동 적용
    @Published var autoRemoteQuality: Bool { didSet { defaults.set(autoRemoteQuality, forKey: Keys.autoRemoteQuality) } }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let stream = "streamSettings"
        static let pointerMode = "pointerMode"
        static let inputSourceKey = "inputSourceKey"
        static let trackpadSpeed = "trackpadSpeed"
        static let invertScroll = "invertScroll"
        static let showStats = "showStats"
        static let manualHosts = "manualHosts"
        static let autoRemoteQuality = "autoRemoteQuality"
    }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Keys.stream),
           let saved = try? JSONDecoder().decode(StreamSettings.self, from: data) {
            stream = saved
        } else {
            stream = StreamSettings()
        }
        pointerMode = PointerMode(rawValue: d.string(forKey: Keys.pointerMode) ?? "") ?? .trackpad
        inputSourceKey = InputSourceKey(rawValue: d.string(forKey: Keys.inputSourceKey) ?? "") ?? .capsLock
        trackpadSpeed = d.object(forKey: Keys.trackpadSpeed) as? Double ?? 1.5
        invertScroll = d.bool(forKey: Keys.invertScroll)
        showStats = d.bool(forKey: Keys.showStats)
        manualHosts = d.stringArray(forKey: Keys.manualHosts) ?? []
        autoRemoteQuality = d.object(forKey: Keys.autoRemoteQuality) as? Bool ?? true
    }

    private func saveStream() {
        if let data = try? JSONEncoder().encode(stream) {
            defaults.set(data, forKey: Keys.stream)
        }
    }

    /// 화면 배율 선택지: (값, 이름)
    static let desktopScaleOptions: [(Double, String)] = [
        (2.0, "iPad와 같은 크기 (가장 선명)"),
        (1.6, "조금 넓게"),
        (1.33, "넓게"),
        (1.0, "가장 넓게 (글자 작음)"),
    ]
    static let bitrateOptions = [10, 20, 30, 50, 80]
    static let resolutionOptions: [(Double, String)] = [(1.0, "100%"), (0.75, "75%"), (0.5, "50%")]
    static let frameRateOptions = [60, 120]
}
