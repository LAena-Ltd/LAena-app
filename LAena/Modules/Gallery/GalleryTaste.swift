import Foundation
import Observation

/// 내 취향: 좋아요한 그림, 숨긴 그림, 태그 가중치.
/// 좋아요를 누르면 그 그림의 태그 점수가 오르고, '별로예요'를 누르면 내려갑니다.
/// 추천은 점수 높은 태그로 검색한 뒤 태그 점수 합으로 순위를 매깁니다.
/// 모두 이 iPad 안(Application Support/Gallery)에만 저장합니다.
@MainActor
@Observable
final class GalleryTaste {
    private(set) var favorites: [GalleryPost] = []
    private(set) var weights: [String: Double] = [:]
    private(set) var hidden: Set<String> = []

    private struct Saved: Codable {
        var favorites: [GalleryPost]
        var weights: [String: Double]
        var hidden: [String]
    }

    private static let likeWeight = 1.0
    private static let dislikeWeight = -0.6
    /// 좋아요가 쌓여도 예전 취향이 영원히 남지 않도록 조금씩 줄임
    private static let decay = 0.985

    private let fileURL: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "Gallery", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "taste.json")
    }()

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            favorites = saved.favorites
            weights = saved.weights
            hidden = Set(saved.hidden)
        }
    }

    // MARK: 읽기

    func isFavorite(_ post: GalleryPost) -> Bool {
        favorites.contains { $0.id == post.id }
    }

    func isHidden(_ post: GalleryPost) -> Bool {
        hidden.contains(post.id)
    }

    var hasTaste: Bool { weights.values.contains { $0 > 0 } }

    /// 점수 높은 태그 (좋아하는 것만)
    func topTags(_ count: Int) -> [(tag: String, weight: Double)] {
        weights.filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(count)
            .map { ($0.key, $0.value) }
    }

    /// 그림이 내 취향에 얼마나 맞는지. 태그가 많은 그림이 무조건 이기지 않도록 태그 수로 나눔
    func score(_ post: GalleryPost) -> Double {
        let tags = post.tags.filter(GalleryTagFilter.counts)
        guard !tags.isEmpty else { return 0 }
        let sum = tags.reduce(0) { $0 + (weights[$1] ?? 0) }
        return sum / Double(tags.count).squareRoot()
    }

    // MARK: 바꾸기

    func toggleFavorite(_ post: GalleryPost) {
        if isFavorite(post) {
            favorites.removeAll { $0.id == post.id }
            adjust(post, by: -Self.likeWeight, decaying: false)
        } else {
            favorites.insert(post, at: 0)
            hidden.remove(post.id)
            adjust(post, by: Self.likeWeight, decaying: true)
        }
        save()
    }

    /// 별로예요: 목록에서 숨기고 태그 점수를 내림
    func dislike(_ post: GalleryPost) {
        guard !hidden.contains(post.id) else { return }
        hidden.insert(post.id)
        if isFavorite(post) {
            favorites.removeAll { $0.id == post.id }
            adjust(post, by: -Self.likeWeight, decaying: false)
        }
        adjust(post, by: Self.dislikeWeight, decaying: false)
        save()
    }

    func forget(tag: String) {
        weights[tag] = nil
        save()
    }

    func resetTaste() {
        weights = [:]
        hidden = []
        save()
    }

    func removeAllFavorites() {
        favorites = []
        save()
    }

    // MARK: 내부

    private func adjust(_ post: GalleryPost, by amount: Double, decaying: Bool) {
        if decaying {
            for key in weights.keys { weights[key]! *= Self.decay }
        }
        // 작가는 취향을 강하게 드러내서 조금 더 무겁게
        for tag in Set(post.tags + post.artists) where GalleryTagFilter.counts(tag) {
            let factor = post.artists.contains(tag) ? 1.5 : 1
            let value = (weights[tag] ?? 0) + amount * factor
            weights[tag] = abs(value) < 0.05 ? nil : value
        }
    }

    private func save() {
        let saved = Saved(favorites: favorites, weights: weights, hidden: Array(hidden))
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
