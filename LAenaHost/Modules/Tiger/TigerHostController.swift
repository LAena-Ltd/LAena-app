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
    /// 공유하는 폴더들 (각 폴더의 하위 폴더까지 모두 공유)
    private(set) var roots: [URL]
    private(set) var addresses: [String] = []
    private(set) var connectionCount = 0
    private(set) var lastClient: String?
    private(set) var lastActivity: Date?

    let serviceName: String
    private var server: PhotoServer?

    private static let rootsKey = "sharedFolderPaths"
    /// 예전 버전 (폴더 하나만 공유)
    private static let rootKey = "sharedFolderPath"
    private static let enabledKey = "sharingEnabled"

    init() {
        // PadDesk와 같은 이름으로 알려야 iPad의 LAena가 한 기기로 묶어 보여줌
        serviceName = HostInfo.computerName
        let defaults = UserDefaults.standard
        if let saved = defaults.stringArray(forKey: Self.rootsKey) {
            // 지금 없는 폴더(빠진 외장 디스크 등)도 목록에는 남겨 둠
            roots = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
        } else if let saved = defaults.string(forKey: Self.rootKey), FileManager.default.fileExists(atPath: saved) {
            roots = [URL(fileURLWithPath: saved, isDirectory: true)]
        } else {
            roots = [FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]]
        }
    }

    /// 지금 열 수 있는 공유 폴더
    var availableRoots: [URL] {
        roots.filter(isAvailable)
    }

    func isAvailable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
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

        let server = PhotoServer(roots: availableRoots, serviceName: serviceName)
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

    /// 공유할 폴더 추가 (여러 개를 한 번에 고를 수 있음)
    func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = roots.last?.deletingLastPathComponent()
        panel.prompt = "공유"
        panel.message = "iPad에서 볼 사진 폴더를 고르세요. 여러 개를 고를 수 있고, 하위 폴더까지 모두 공유됩니다."
        guard panel.runModal() == .OK else { return }
        let known = Set(roots.map(\.standardizedFileURL.path))
        let added = panel.urls.filter { !known.contains($0.standardizedFileURL.path) }
        guard !added.isEmpty else { return }
        roots += added
        saveRoots()
    }

    func removeFolder(_ url: URL) {
        roots.removeAll { $0 == url }
        saveRoots()
    }

    func moveFolders(from source: IndexSet, to destination: Int) {
        roots.move(fromOffsets: source, toOffset: destination)
        saveRoots()
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 공유 폴더가 바뀌면 서버는 그대로 두고 내용만 바꿈 (iPad 연결이 끊기지 않게)
    private func saveRoots() {
        UserDefaults.standard.set(roots.map(\.path), forKey: Self.rootsKey)
        server?.library = SharedLibrary(roots: availableRoots)
    }

    func refreshAddresses() {
        addresses = NetworkInfo.ipv4Addresses()
        // 외장 디스크를 다시 꽂았으면 그 폴더도 다시 공유
        if let server, server.library.libraries.count != availableRoots.count {
            server.library = SharedLibrary(roots: availableRoots)
        }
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
