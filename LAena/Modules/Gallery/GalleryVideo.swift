import AVKit
import SwiftUI

/// 움짤·동영상을 받아 두는 곳 (Caches/GalleryVideo).
/// JoyReactor 동영상은 Referer가 있어야 받아져서, 플레이어에 주소를 바로 주지 않고 파일로 받은 뒤 틉니다.
enum GalleryVideoCache {
    /// 이만큼 넘으면 오래된 것부터 지움
    static let limit = 400 * 1024 * 1024

    static let folder: URL = {
        let folder = URL.cachesDirectory.appending(path: "GalleryVideo", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static func localURL(for post: GalleryPost) -> URL {
        let ext = post.videoURL?.pathExtension.isEmpty == false ? post.videoURL!.pathExtension : "mp4"
        return folder.appending(path: "\(post.source.rawValue)-\(post.postID).\(ext)")
    }

    static func cached(_ post: GalleryPost) -> URL? {
        let url = localURL(for: post)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 받아 둔 파일 (없으면 받음)
    static func load(_ post: GalleryPost) async throws -> URL {
        if let cached = cached(post) {
            // 최근에 본 것으로 표시 (지울 때 순서)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
            return cached
        }
        guard let remote = post.videoURL else { throw URLError(.badURL) }
        var request = URLRequest(url: remote)
        request.timeoutInterval = 60
        if post.source == .joyreactor {
            request.setValue(JoyReactorClient.referer, forHTTPHeaderField: "Referer")
        }
        let (temp, response) = try await BooruClient.session.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temp)
            throw URLError(.badServerResponse)
        }
        let target = localURL(for: post)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        prune()
        return target
    }

    static var totalBytes: Int {
        files().reduce(0) { $0 + $1.bytes }
    }

    static func removeAll() {
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
    }

    private static func prune() {
        var list = files().sorted { $0.date > $1.date }
        var total = list.reduce(0) { $0 + $1.bytes }
        while total > limit, let oldest = list.popLast() {
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.bytes
        }
    }

    private static func files() -> [(url: URL, bytes: Int, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
    }
}

/// 움짤·동영상 한 편: 받는 동안 첫 장면을 보여 주고, 받으면 소리 끈 채 반복 재생 (아래 막대로 소리·멈춤)
struct GalleryVideoView: View {
    let post: GalleryPost
    /// 받기 전·실패했을 때 보여 줄 그림 (분석함 파일 또는 첫 장면)
    let poster: URL

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else {
                GalleryRemoteImage(url: poster, contentMode: .fit)
                if failed {
                    Label("영상을 받지 못했습니다", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                } else {
                    ProgressView()
                        .padding(12)
                        .background(.regularMaterial, in: Circle())
                }
            }
        }
        .task(id: post.id) {
            failed = false
            do {
                let file = try await GalleryVideoCache.load(post)
                guard !Task.isCancelled else { return }
                let queue = AVQueuePlayer()
                queue.isMuted = true
                looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: file))
                player = queue
                queue.play()
            } catch {
                if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
                failed = true
            }
        }
        .onDisappear {
            player?.pause()
        }
    }
}
