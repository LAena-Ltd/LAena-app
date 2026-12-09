import Foundation
import Observation

/// 지금 보고 있는 목록(추천·인기·최신·좋아요)과 그 설정
@MainActor
@Observable
final class GalleryStore {
    var source: GallerySource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: Keys.source) }
    }
    var rating: GalleryRatingFilter {
        didSet { UserDefaults.standard.set(rating.stored, forKey: Keys.rating) }
    }
    var feed: GalleryFeed = .forYou
    var period: GalleryPeriod = .week
    /// 검색창 글자 (빈칸으로 태그 구분). 검색을 누르거나 태그를 고르면 `queryVersion`이 올라가 목록을 다시 받음
    var searchText = ""
    private(set) var queryVersion = 0
    /// 지금 목록에 적용된 태그 (검색을 누른 때의 검색창 글자)
    private(set) var activeTags: [String] = []

    private(set) var posts: [GalleryPost] = []
    private(set) var isLoading = false
    private(set) var hasMore = true
    private(set) var error: String?
    /// 추천 목록이 취향 없이 인기 그림으로 대신 채워졌는지
    private(set) var recommendationFallback = false

    let taste: GalleryTaste
    let archive: GalleryArchive

    private var page = 1
    /// JoyReactor 최신·인기 목록에서 다음에 받을 위치 (등급에 안 맞는 글을 건너뛴 만큼 앞서 감)
    private var joyOffset = 0
    private var generation = 0
    private var shown: Set<String> = []

    private enum Keys {
        static let source = "gallery.source"
        static let rating = "gallery.rating"
    }

    init(taste: GalleryTaste, archive: GalleryArchive) {
        self.taste = taste
        self.archive = archive
        let saved = GallerySource(rawValue: UserDefaults.standard.string(forKey: Keys.source) ?? "")
        source = saved == .mine ? .yandere : saved ?? .yandere
        rating = GalleryRatingFilter(stored: UserDefaults.standard.string(forKey: Keys.rating))
    }

    var searchTags: [String] {
        searchText.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "," })
            .map(String.init)
    }

    /// 목록을 처음부터 다시
    func reload() async {
        generation += 1
        page = 1
        joyOffset = 0
        posts = []
        shown = []
        hasMore = true
        error = nil
        recommendationFallback = false
        await loadPage(generation)
    }

    /// 끝까지 내리면 다음 쪽
    func loadMore() async {
        guard !isLoading, hasMore, error == nil else { return }
        await loadPage(generation)
    }

    /// 좋아요 목록은 따로 받지 않고 바로 보여 줌
    var favoritePosts: [GalleryPost] {
        taste.favorites.filter { rating.allows($0.rating) || $0.source == .mine }
    }

    /// 분석함 (iPad에 저장된 그림, 최근 저장 순)
    var analyzedPosts: [GalleryPost] {
        archive.entries.map(\.post).filter { rating.allows($0.rating) || $0.source == .mine }
    }

    func submitSearch() {
        activeTags = searchTags
        if !activeTags.isEmpty, feed.isLocal { feed = .latest }
        queryVersion += 1
    }

    func search(tag: String) {
        searchText = tag
        activeTags = [tag]
        if feed == .forYou || feed.isLocal { feed = .latest }
        queryVersion += 1
    }

    // MARK: 내부

    private func loadPage(_ token: Int) async {
        if feed.isLocal {
            hasMore = false
            // 사이트에서 받던 중에 바꿨으면 그 요청이 끝나도 표시를 끄지 않으므로 여기서 끔
            isLoading = false
            return
        }
        isLoading = true
        defer { if token == generation { isLoading = false } }

        do {
            let (batch, more) = try await fetch(page: page)
            guard token == generation else { return }
            let fresh = batch.filter { !shown.contains($0.id) && !taste.isHidden($0) }
            shown.formUnion(fresh.map(\.id))
            posts += fresh
            page += 1
            hasMore = more
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            if (error as? URLError)?.code == .cancelled { return }
            self.error = error.localizedDescription
        }
    }

    /// 한 쪽과, 더 받을 게 있는지
    private func fetch(page: Int) async throws -> ([GalleryPost], Bool) {
        if source == .joyreactor { return try await fetchJoyReactor(page: page) }
        let batch = try await fetchBooru(page: page)
        return (batch, !batch.isEmpty)
    }

    private func fetchBooru(page: Int) async throws -> [GalleryPost] {
        let tags = activeTags
        switch feed {
        case .favorites, .analyzed, .mine:
            return []
        case .latest:
            return try await BooruClient.posts(source, tags: tags, page: page, rating: rating)
        case .popular:
            if tags.isEmpty {
                return try await BooruClient.popular(source, period: period, page: page, rating: rating)
            }
            return try await BooruClient.posts(source, tags: tags + ["order:score"], page: page, rating: rating)
        case .forYou:
            if !tags.isEmpty {
                return rank(try await BooruClient.posts(source, tags: tags, page: page, rating: rating))
            }
            return try await recommend(page: page)
        }
    }

    // MARK: JoyReactor

    private func fetchJoyReactor(page: Int) async throws -> ([GalleryPost], Bool) {
        let tags = activeTags
        let token = generation
        // 받는 사이 목록을 새로 시작했으면 위치를 건드리지 않음
        func advance(_ result: JoyReactorClient.Page) {
            if token == generation { joyOffset = result.nextOffset }
        }
        switch feed {
        case .favorites, .analyzed, .mine:
            return ([], false)
        case .latest, .popular:
            let result = try await JoyReactorClient.feed(tags: tags, order: feed == .popular ? .best : .new,
                                                         offset: joyOffset, rating: rating)
            advance(result)
            return (result.posts, !result.exhausted)
        case .forYou:
            if !tags.isEmpty {
                let result = try await JoyReactorClient.feed(tags: tags, order: .new, offset: joyOffset, rating: rating)
                advance(result)
                return (rank(result.posts), !result.exhausted)
            }
            let top = taste.topTags(12)
            guard !top.isEmpty else {
                recommendationFallback = true
                let result = try await JoyReactorClient.feed(tags: [], order: .best, offset: joyOffset, rating: rating)
                advance(result)
                return (result.posts, !result.exhausted)
            }
            let picks = Self.weightedPicks(top, count: 4)
            let found = try await JoyReactorClient.recommend(tags: picks, page: page, rating: rating)
            return (rank(found.filter { !taste.isFavorite($0) }), !found.isEmpty)
        }
    }

    // MARK: booru 추천

    /// 취향 태그 몇 개로 나눠 검색하고, 합쳐서 취향 점수로 순위를 매김
    private func recommend(page: Int) async throws -> [GalleryPost] {
        // JoyReactor에서 생긴 러시아어 태그는 booru에 없어서 뺌
        let top = taste.topTags(24).filter { $0.tag.allSatisfy(\.isASCII) }.prefix(12).map { $0 }
        guard !top.isEmpty else {
            recommendationFallback = true
            return try await BooruClient.popular(source, period: .week, page: page, rating: rating)
        }
        let picks = Self.weightedPicks(top, count: 4)
        let source = self.source
        let rating = self.rating

        let results = await withTaskGroup(of: Result<[GalleryPost], Error>.self) { group in
            for tag in picks {
                group.addTask {
                    // 같은 태그라도 매번 다른 쪽을 섞어서 봄
                    let randomPage = Int.random(in: 1...3) + (page - 1) * 2
                    // Danbooru는 비로그인 검색 태그가 2개까지라 순서 태그를 빼고 최신순으로
                    let tags = source == .danbooru ? [tag] : [tag, "order:score"]
                    do {
                        return .success(try await BooruClient.posts(source, tags: tags, page: randomPage,
                                                                    rating: rating, limit: 30))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            if page == 1 {
                group.addTask {
                    do {
                        return .success(try await BooruClient.popular(source, period: .week, page: 1, rating: rating))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var all: [Result<[GalleryPost], Error>] = []
            for await result in group { all.append(result) }
            return all
        }

        let found = results.compactMap { try? $0.get() }
        if found.isEmpty, case .failure(let error)? = results.first { throw error }

        var seen = Set<String>()
        let merged = found.joined().filter { post in
            seen.insert(post.id).inserted && !taste.isFavorite(post)
        }
        return rank(merged)
    }

    private func rank(_ posts: [GalleryPost]) -> [GalleryPost] {
        posts
            .map { post in
                let popularity = log1p(Double(max(post.score, 0))) * 0.25
                return (post, taste.score(post) + popularity + Double.random(in: 0..<0.4))
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// 점수에 비례해서 겹치지 않게 몇 개 뽑기
    private static func weightedPicks(_ items: [(tag: String, weight: Double)], count: Int) -> [String] {
        var pool = items
        var picks: [String] = []
        while picks.count < count, !pool.isEmpty {
            let total = pool.reduce(0) { $0 + $1.weight }
            var roll = Double.random(in: 0..<max(total, 0.0001))
            var index = pool.count - 1
            for (i, item) in pool.enumerated() {
                roll -= item.weight
                if roll <= 0 { index = i; break }
            }
            picks.append(pool.remove(at: index).tag)
        }
        return picks
    }
}
