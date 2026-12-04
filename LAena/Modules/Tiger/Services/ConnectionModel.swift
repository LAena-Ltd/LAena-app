import Foundation
import Observation
import os

/// 현재 연결된 Mac과 공유 폴더 최상위 목록
@MainActor
@Observable
final class ConnectionModel {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case connected
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var client: HostClient?
    private(set) var info: TigerHostInfo?
    private(set) var rootFolders: [FolderEntry] = []
    private(set) var rootPhotoCount = 0
    private(set) var hostID: String?

    private var connectTask: Task<Void, Never>?
    private static let logger = Logger(subsystem: "com.mclusky0626.tigerconnect", category: "connection")

    func connect(to host: DiscoveredHost, onConnected: @escaping @MainActor () -> Void) {
        connectTask?.cancel()
        phase = .connecting(host.name)
        hostID = host.id
        connectTask = Task {
            do {
                let baseURL: URL
                if let manual = host.manualURL {
                    baseURL = manual
                } else if let endpoint = host.endpoint {
                    baseURL = try await TigerHostBrowser.resolve(endpoint)
                } else {
                    throw URLError(.badURL)
                }
                let probe = HostClient(baseURL: baseURL, name: host.name)
                let info = try await probe.info()
                let client = HostClient(baseURL: baseURL, name: info.name)
                let root = try await client.list("")
                try Task.checkCancellation()

                self.client = client
                self.info = info
                self.rootFolders = root.folders
                self.rootPhotoCount = root.photos.count
                self.phase = .connected
                onConnected()
            } catch is CancellationError {
                return
            } catch {
                Self.logger.error("Connect to \(host.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                self.client = nil
                self.phase = .failed("\(host.name)에 연결할 수 없습니다. Mac에서 LAena Host가 켜져 있는지 확인해 주세요.")
            }
        }
    }

    func refreshRoot() async {
        guard let client, let root = try? await client.list("") else { return }
        rootFolders = root.folders
        rootPhotoCount = root.photos.count
    }

    func disconnect() {
        connectTask?.cancel()
        client = nil
        info = nil
        rootFolders = []
        hostID = nil
        phase = .idle
    }
}
