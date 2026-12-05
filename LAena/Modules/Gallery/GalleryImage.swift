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
        guard let (data, response) = try? await BooruClient.session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return nil }
        let prepared = await image.byPreparingForDisplay() ?? image
        let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
        cache.setObject(prepared, forKey: url as NSURL, cost: cost)
        return prepared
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
