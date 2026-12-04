import SwiftUI
import UIKit
import ImageIO
import AVKit

// MARK: - 이미지 불러오기 (캐시 + 움직이는 GIF/APNG)

/// 원격 이미지를 받아 메모리에 캐시. GIF·APNG는 프레임을 풀어 움직이는 UIImage로 만듦
actor DAImageLoader {
    static let shared = DAImageLoader()

    private var running: [URL: Task<UIImage?, Never>] = [:]

    nonisolated func cached(_ url: URL) -> UIImage? {
        cacheLookup(url)
    }

    private nonisolated func cacheLookup(_ url: URL) -> UIImage? {
        // NSCache는 스레드 안전
        unsafeCache.object(forKey: url as NSURL)
    }

    private nonisolated var unsafeCache: NSCache<NSURL, UIImage> { DAImageLoader.sharedCache }
    private static let sharedCache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    func load(_ url: URL) async -> UIImage? {
        if let hit = cacheLookup(url) { return hit }
        if let task = running[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let image = Self.decode(data) else { return nil }
            return image
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4) * max(1, image.images?.count ?? 1)
            unsafeCache.setObject(image, forKey: url as NSURL, cost: cost)
        }
        return image
    }

    /// 여러 프레임이면 움직이는 이미지로
    static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return UIImage(data: data) }

        var frames: [UIImage] = []
        var total: Double = 0
        let maxFrames = min(count, 300)
        for i in 0..<maxFrames {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            frames.append(UIImage(cgImage: cg))
            total += frameDelay(source, i)
        }
        guard !frames.isEmpty else { return UIImage(data: data) }
        return UIImage.animatedImage(with: frames, duration: max(total, 0.1))
    }

    private static func frameDelay(_ source: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
        let dicts: [[CFString: Any]?] = [
            props?[kCGImagePropertyGIFDictionary] as? [CFString: Any],
            props?[kCGImagePropertyPNGDictionary] as? [CFString: Any],
            props?[kCGImagePropertyWebPDictionary] as? [CFString: Any],
        ]
        for d in dicts.compactMap({ $0 }) {
            let unclamped = (d[kCGImagePropertyGIFUnclampedDelayTime] ?? d[kCGImagePropertyAPNGUnclampedDelayTime]
                ?? d[kCGImagePropertyWebPUnclampedDelayTime]) as? Double
            let delay = (d[kCGImagePropertyGIFDelayTime] ?? d[kCGImagePropertyAPNGDelayTime]
                ?? d[kCGImagePropertyWebPDelayTime]) as? Double
            if let v = unclamped ?? delay { return v < 0.02 ? 0.1 : v }
        }
        return 0.1
    }
}

/// 움직이는 이미지도 그리는 이미지 뷰 (SwiftUI Image는 GIF 첫 프레임만 그림)
private struct DAUIImageView: UIViewRepresentable {
    let image: UIImage
    let contentMode: ContentMode

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.clipsToBounds = true
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        v.contentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
        if v.image !== image {
            v.image = image
            if image.images != nil { v.startAnimating() }
        }
    }
}

/// 원격 이미지 (캐시·GIF 지원, 실패하면 대체 화면)
struct DARemoteImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let image, loadedURL == url {
                if image.images != nil {
                    DAUIImageView(image: image, contentMode: contentMode)
                } else {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                }
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = DAImageLoader.shared.cached(url) {
                image = hit; loadedURL = url
                return
            }
            let loaded = await DAImageLoader.shared.load(url)
            image = loaded
            loadedURL = url
        }
    }
}

// MARK: - 글 속 커스텀 이모지

/// 글 사이에 넣을 작은 이모지 그림. 불러오면 화면이 다시 그려지도록 관찰 가능
@MainActor
@Observable
final class DAEmojiImages {
    static let shared = DAEmojiImages()

    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    /// 글자 크기에 맞춘 이모지 (없으면 불러오기 시작하고 nil)
    func image(for emoji: DAEmoji, pointSize: CGFloat) -> UIImage? {
        guard let id = emoji.id else { return nil }
        let key = "\(id)@\(Int(pointSize))"
        if let img = images[key] { return img }
        if !loading.contains(key), let url = emoji.imageURL(size: 64, animate: false) {
            loading.insert(key)
            Task {
                if let full = await DAImageLoader.shared.load(url) {
                    images[key] = Self.resized(full.images?.first ?? full, to: pointSize)
                }
                loading.remove(key)
            }
        }
        return nil
    }

    private static func resized(_ image: UIImage, to side: CGFloat) -> UIImage {
        let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
        let size = CGSize(width: side * ratio, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

// MARK: - 동영상

/// 소리 없이 반복 재생 (GIF 대신 쓰이는 mp4: Tenor 등)
struct DALoopingVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        let player = AVQueuePlayer()
        player.isMuted = true
        v.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        player.play()
        return v
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) {
        uiView.playerLayer.player?.pause()
    }
}

/// 동영상 첨부 (눌러서 재생)
struct DAVideoAttachment: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onDisappear { player?.pause() }
    }
}
