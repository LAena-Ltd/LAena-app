import Foundation
import Observation
import os

/// 현재 연결된 Mac과 공유 폴더 목록. 폴더별 하위 폴더는 사이드바에서 펼칠 때 받아 둡니다.
@MainActor
@Observable
final class ConnectionModel {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case connected
        case failed(String)
    }

    /// Mac이 공유하는 폴더 하나 (예전 버전 Mac은 경로가 ""인 폴더 하나)
    struct SharedRoot: Identifiable, Hashable {
        var name: String
        var path: String
        var photoCount: Int

        var id: String { path }
    }

    private(set) var phase: Phase = .idle
    private(set) var client: HostClient?
    private(set) var info: TigerHostInfo?
    private(set) var roots: [SharedRoot] = []
    /// 폴더 경로 → 바로 아래 하위 폴더
    private(set) var children: [String: [FolderEntry]] = [:]
    private(set) var hostID: String?

    private var connectTask: Task<Void, Never>?
    private var loading: Set<String> = []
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
                let client = HostClient(baseURL: baseURL, name: info.name, legacyRoot: info.roots?.first?.path)
                let (roots, children) = try await Self.loadRoots(client: client, info: info)
                try Task.checkCancellation()

                self.client = client
                self.info = info
                self.roots = roots
                self.children = children
                self.loading = []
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

    /// 당겨서 새로 고침: Mac에서 공유 폴더를 더하거나 뺀 것도 반영
    func refreshRoot() async {
        guard let client else { return }
        let info = (try? await client.info()) ?? self.info
        guard let info, let (roots, children) = try? await Self.loadRoots(client: client, info: info),
              self.client == client else { return }
        self.info = info
        self.roots = roots
        // 펼쳐 둔 하위 폴더는 다시 펼칠 때 새로 받음
        self.children = children
    }

    /// 사이드바에서 폴더를 펼칠 때 하위 폴더를 받음
    func loadChildren(_ path: String) async {
        guard let client, children[path] == nil, !loading.contains(path) else { return }
        loading.insert(path)
        defer { loading.remove(path) }
        let listing = try? await client.list(path)
        guard self.client == client else { return }
        children[path] = listing?.folders ?? []
    }

    func disconnect() {
        connectTask?.cancel()
        client = nil
        info = nil
        roots = []
        children = [:]
        loading = []
        hostID = nil
        phase = .idle
    }

    /// 공유 폴더들과 각 폴더의 바로 아래 하위 폴더
    private static func loadRoots(client: HostClient, info: TigerHostInfo) async throws -> ([SharedRoot], [String: [FolderEntry]]) {
        guard let entries = info.roots else {
            // 예전 버전 Mac: 공유 폴더 하나가 곧 루트
            let root = try await client.list("")
            return ([SharedRoot(name: info.rootName, path: "", photoCount: root.photos.count)], ["": root.folders])
        }
        let listings = await withTaskGroup(of: (String, [FolderEntry]?).self) { group in
            for entry in entries {
                group.addTask { (entry.path, try? await client.list(entry.path).folders) }
            }
            var result: [String: [FolderEntry]] = [:]
            for await (path, folders) in group {
                if let folders { result[path] = folders }
            }
            return result
        }
        let roots = entries.map { SharedRoot(name: $0.name, path: $0.path, photoCount: $0.photoCount) }
        return (roots, listings)
    }
}
