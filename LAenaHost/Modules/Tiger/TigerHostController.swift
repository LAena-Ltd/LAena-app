import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class TigerHostController {
    enum Status: Equatable {
        case stopped
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    private(set) var status: Status = .stopped
    private(set) var rootURL: URL
    private(set) var addresses: [String] = []
    private(set) var connectionCount = 0
    private(set) var lastClient: String?
    private(set) var lastActivity: Date?

    let serviceName: String
    private var server: PhotoServer?

    private static let rootKey = "sharedFolderPath"
    private static let enabledKey = "sharingEnabled"

    init() {
        // PadDesk와 같은 이름으로 알려야 iPad의 LAena가 한 기기로 묶어 보여줌
        serviceName = HostInfo.computerName
        if let saved = UserDefaults.standard.string(forKey: Self.rootKey),
           FileManager.default.fileExists(atPath: saved) {
            rootURL = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            rootURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        }
    }

    /// 앱이 준비되면 호출 (이전 설정이 켜짐이면 공유 시작)
    func startIfEnabled() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true {
            start()
        }
    }

    var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    var isEnabled: Bool {
        status != .stopped
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        enabled ? start() : stop()
    }

    func start() {
        server?.stop()
        status = .starting
        addresses = NetworkInfo.ipv4Addresses()

        let server = PhotoServer(root: rootURL, serviceName: serviceName)
        server.onStateChange = { [weak self] state in
            Task { @MainActor in self?.apply(state, from: server) }
        }
        server.onRequest = { [weak self] client in
            Task { @MainActor in
                self?.connectionCount += 1
                self?.lastClient = client
                self?.lastActivity = .now
            }
        }
        self.server = server
        server.start()
    }

    func stop() {
        server?.stop()
        server = nil
        status = .stopped
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = rootURL
        panel.prompt = "공유"
        panel.message = "iPad에서 볼 사진 폴더를 고르세요."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rootURL = url
        UserDefaults.standard.set(url.path, forKey: Self.rootKey)
        if isEnabled { start() }
    }

    func revealFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([rootURL])
    }

    func refreshAddresses() {
        addresses = NetworkInfo.ipv4Addresses()
    }

    private func apply(_ state: HTTPServer.State, from source: PhotoServer) {
        guard source === server else { return }
        switch state {
        case .ready(let port): status = .running(port: port)
        case .failed(let message): status = .failed(message)
        case .stopped: status = .stopped
        }
    }
}
