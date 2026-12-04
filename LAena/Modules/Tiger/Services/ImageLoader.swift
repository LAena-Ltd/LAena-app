import os
import UIKit

private let logger = Logger(subsystem: "com.mclusky0626.tigerconnect", category: "images")

/// 썸네일·미리보기 메모리 캐시. 각 셀은 자기 `.task`에서 불러오므로
/// 화면 밖으로 빠르게 스크롤되면 요청이 자동으로 취소됩니다.
enum ImageLoader {
    nonisolated(unsafe) private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 400 * 1024 * 1024
        return cache
    }()

    static func cached(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)
    }

    static func load(_ url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        do {
            let (data, response) = try await HostClient.session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data) else {
                logger.error("Bad image response for \(url.path(), privacy: .public)")
                return nil
            }
            let prepared = await image.byPreparingForDisplay() ?? image
            let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
            cache.setObject(prepared, forKey: url as NSURL, cost: cost)
            return prepared
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                logger.error("Image load failed \(url.path(), privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            return nil
        }
    }

    static func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil {
            Task.detached(priority: .utility) { _ = await load(url) }
        }
    }
}
