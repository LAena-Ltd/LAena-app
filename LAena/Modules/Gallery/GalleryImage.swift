import ImageIO
import SwiftUI
import UIKit

/// 갤러리 그림 메모리 캐시. 셀마다 `.task`로 불러오므로 빨리 스크롤하면 요청이 알아서 취소됩니다.
enum GalleryImageCache {
    nonisolated(unsafe) private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 300 * 1024 * 1024
        return cache
    }()

    static func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    static func load(_ url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let mine = GalleryMine.fileURL(for: url) {
            // 내 사진: 이 iPad의 파일. 원래 주소로도 캐시해서 다음엔 바로 보임
            guard let image = await loadFile(mine) else { return nil }
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: url as NSURL, cost: cost)
            return image
        }
        if url.isFileURL { return await loadFile(url) }
        guard let (data, response) = try? await BooruClient.session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return nil }
        let prepared = await image.byPreparingForDisplay() ?? image
        let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
        cache.setObject(prepared, forKey: url as NSURL, cost: cost)
        return prepared
    }

    /// iPad에 저장된 그림. `#thumb`가 붙은 URL은 목록용 작은 그림으로 읽음
    private static func loadFile(_ url: URL) async -> UIImage? {
        let thumb = url.fragment == "thumb"
        let path = URL(fileURLWithPath: url.path)
        let image: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(path as CFURL, nil) else { return nil }
            if thumb {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 600,
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
            }
            guard let data = try? Data(contentsOf: path), let full = UIImage(data: data) else { return nil }
            return full.preparingForDisplay() ?? full
        }.value
        guard let image else { return nil }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }

    /// 저장된 그림 파일의 목록용 주소
    static func thumbnailURL(_ file: URL) -> URL {
        var parts = URLComponents(url: file, resolvingAgainstBaseURL: false)
        parts?.fragment = "thumb"
        return parts?.url ?? file
    }
}

/// URL 그림 한 장 (불러오는 동안 회색 칸)
struct GalleryRemoteImage: View {
    let url: URL
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image = image ?? GalleryImageCache.cached(url) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(Color(.secondarySystemFill))
                    .overlay {
                        if failed {
                            Image(systemName: "photo.badge.exclamationmark")
                                .foregroundStyle(.tertiary)
                        }
                    }
            }
        }
        .task(id: url) {
            guard GalleryImageCache.cached(url) == nil else { return }
            failed = false
            image = await GalleryImageCache.load(url)
            if image == nil, !Task.isCancelled { failed = true }
        }
    }
}
