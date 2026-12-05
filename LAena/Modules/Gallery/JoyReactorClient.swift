import Foundation

/// JoyReactor(joyreactor.cc)에서 그림을 받아옵니다.
///
/// 사이트가 쓰는 GraphQL API(`api.joyreactor.cc/graphql`)를 로그인 없이 씁니다. 공식 공개 API가 아니라서 바뀔 수 있어요.
/// 글 하나에 그림이 여러 장 있어서 그림 한 장을 `GalleryPost` 하나로 다룹니다 (postID = 그림 번호, parentID = 글 번호).
/// 태그는 booru처럼 소문자·밑줄로 바꿔 둡니다 ("Spice and Wolf" → "spice_and_wolf"). 사이트에 물을 때 다시 띄어 씀.
/// 미성년 묘사 태그(영어·러시아어)가 붙은 글은 여기서 걸러서 화면에 아예 오지 않습니다.
enum JoyReactorClient {
    /// 태그를 고르지 않았을 때 보는 태그 (애니 그림 전체)
    static let baseTag = "Anime"
    /// 사이트가 한 번에 주는 글 수
    static let postsPerPage = 10
    /// 한 번 요청에 받는 쪽 수 (GraphQL 별칭으로 묶어 한 번에)
    static let pagesPerRequest = 3
    static var batchSize: Int { postsPerPage * pagesPerRequest }

    /// 막히면 차례로 시도
    static let endpoints = [
        URL(string: "https://api.joyreactor.cc/graphql")!,
        URL(string: "https://api.joyreactor.com/graphql")!,
    ]

    /// 동영상(mp4)은 이 Referer가 없으면 404
    static let referer = "https://joyreactor.cc/"

    enum Order {
        /// 최신순 (모든 글)
        case new
        /// 사이트의 베스트 (최근에 점수가 높았던 글)
        case best
    }

    struct Page {
        var posts: [GalleryPost]
        /// 다음에 이어서 받을 위치
        var nextOffset: Int
        /// 더 받을 게 없음
        var exhausted: Bool
    }

    // MARK: 목록

    /// 태그(없으면 Anime) 목록. 등급에 맞는 그림이 하나도 없으면 몇 번 더 넘겨 봄
    static func feed(tags: [String], order: Order, offset: Int, rating: GalleryRatingFilter) async throws -> Page {
        if tags.contains(where: isBlocked) { return Page(posts: [], nextOffset: offset, exhausted: true) }
        var offset = offset
        for _ in 0..<3 {
            let raw = try await fetchBatch(tags: tags, order: order, offset: offset, rating: rating)
            offset += batchSize
            // 사이트의 한 쪽이 10개보다 적을 때도 있어서(지워진 글) 아예 비었을 때만 끝
            let exhausted = raw.isEmpty
            let posts = pictures(from: raw).filter { rating.allows($0.rating) }
            if !posts.isEmpty || exhausted {
                return Page(posts: posts, nextOffset: offset, exhausted: exhausted)
            }
        }
        return Page(posts: [], nextOffset: offset, exhausted: false)
    }

    /// 추천: 취향 태그 몇 개의 좋은 글을 한 번에 받음 (태그마다 다른 쪽을 섞어서)
    static func recommend(tags: [String], page: Int, rating: GalleryRatingFilter) async throws -> [GalleryPost] {
        let picks = tags.filter { !isBlocked($0) }
        var fields: [String] = []
        var variables: [String: Any] = [:]
        for (index, tag) in picks.enumerated() {
            let offset = (Int.random(in: 0...2) + (page - 1) * 3) * postsPerPage
            fields.append("t\(index): tag(name: $t\(index)) { postPager(type: GOOD) { posts(offset: \(offset)) { ...P } } }")
            variables["t\(index)"] = siteTag(tag)
        }
        if page == 1 {
            fields.append("base: tag(name: \"\(baseTag)\") { postPager(type: BEST) { posts(offset: 0) { ...P } } }")
        }
        guard !fields.isEmpty else { return [] }
        let declarations = picks.indices.map { "$t\($0): String" }.joined(separator: ", ")
        let query = "query\(declarations.isEmpty ? "" : "(\(declarations))") { \(fields.joined(separator: " ")) } \(postFields)"
        let data = try await graphQL(query, variables: variables)
        let raw = data.values.flatMap { value -> [[String: Any]] in
            let pager = (value as? [String: Any])?["postPager"] as? [String: Any]
            return pager?["posts"] as? [[String: Any]] ?? []
        }
        return pictures(from: raw).filter { rating.allows($0.rating) }
    }

    /// 검색창 자동 완성 (많이 쓰인 순). 이름은 갤러리 태그 모양(소문자·밑줄)으로
    static func suggestTags(prefix: String) async -> [(name: String, count: Int)] {
        let text = siteTag(prefix.trimmingCharacters(in: .whitespaces))
        guard text.count >= 2, !isBlocked(text) else { return [] }
        let query = "query($m: String!) { tagAutocomplete(mask: $m) { name count } }"
        guard let data = try? await graphQL(query, variables: ["m": text]),
              let list = data["tagAutocomplete"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let name = item["name"] as? String, !isBlocked(name) else { return nil }
            return (galleryTag(name), item["count"] as? Int ?? 0)
        }
    }

    // MARK: 태그 이름

    /// 사이트 이름 → 갤러리 태그 ("Spice and Wolf" → "spice_and_wolf")
    static func galleryTag(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
    }

    /// 갤러리 태그 → 사이트에 물을 이름 (사이트는 대소문자를 가리지 않음)
    static func siteTag(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: 미성년 태그 차단

    /// 이 낱말이 이름에 들어간 태그 ("Lolicon хентай", "Shota Admiral (Kantai Collection)" 등)
    static let blockedWords: Set<String> = [
        "loli", "lolicon", "shota", "shotacon", "toddlercon",
        "лоли", "лоликон", "шота", "шотакон",
    ]

    /// 이름 전체가 이것인 태그
    static let blockedNames: Set<String> = [
        "child", "children", "kids", "toddler", "kindergarten uniform", "elementary school student", "aged down",
        "lolita", "лолита",
        "дети", "ребенок", "ребёнок", "детский сад", "детсад", "детишки", "малыш", "малыши",
    ]

    /// 미성년 묘사 태그인지 (사이트 이름이든 갤러리 태그든)
    static func isBlocked(_ tag: String) -> Bool {
        let name = siteTag(tag).lowercased().trimmingCharacters(in: .whitespaces)
        if blockedNames.contains(name) { return true }
        return name.split(whereSeparator: { !$0.isLetter }).contains { blockedWords.contains(String($0)) }
    }

    // MARK: 내부

    private static let postFields = """
        fragment P on Post { id nsfw unsafe rating createdAt \
        postTags { tag { name category { name } } } \
        attributes { id type ... on PostAttributePicture { image { width height type hasVideo } } } }
        """

    /// 글 30개 (10개씩 세 쪽을 한 번에)
    private static func fetchBatch(tags: [String], order: Order, offset: Int,
                                   rating: GalleryRatingFilter) async throws -> [[String: Any]] {
        let pages = (0..<pagesPerRequest)
            .map { "p\($0): posts(offset: \(offset + $0 * postsPerPage)) { ...P }" }
            .joined(separator: " ")
        let data: [String: Any]
        let pager: [String: Any]?
        if tags.count <= 1 {
            // 태그 하나는 태그 목록이 가장 빠르고 최신 (검색은 색인이 반나절쯤 늦음)
            let type = order == .new ? "ALL" : "BEST"
            let query = "query($t: String) { tag(name: $t) { postPager(type: \(type)) { \(pages) } } } \(postFields)"
            data = try await graphQL(query, variables: ["t": tags.first.map(siteTag) ?? baseTag])
            // 없는 태그면 tag가 null
            pager = (data["tag"] as? [String: Any])?["postPager"] as? [String: Any]
        } else {
            // 여러 태그는 검색 (등급도 사이트에서 먼저 거름)
            let sort = order == .new ? "sortByDate: true" : "sortByRating: true"
            let query = """
                query($tags: [String!], $nsfw: Boolean, $unsafe: Boolean, $onlyNsfw: Boolean) { \
                search(query: "", tagNames: $tags, showNsfw: $nsfw, showUnsafe: $unsafe, showOnlyNsfw: $onlyNsfw, \(sort)) \
                { postPager { \(pages) } } } \(postFields)
                """
            data = try await graphQL(query, variables: [
                "tags": tags.map(siteTag),
                "nsfw": rating.allows(.questionable) || rating.allows(.explicit),
                "unsafe": rating.allows(.explicit),
                "onlyNsfw": !rating.allows(.safe),
            ])
            pager = (data["search"] as? [String: Any])?["postPager"] as? [String: Any]
        }
        guard let pager else { return [] }
        return (0..<pagesPerRequest).flatMap { pager["p\($0)"] as? [[String: Any]] ?? [] }
    }

    /// 글 → 그림 한 장씩. 미성년 태그가 있는 글은 통째로 뺌
    static func pictures(from posts: [[String: Any]]) -> [GalleryPost] {
        posts.flatMap { post -> [GalleryPost] in
            guard let postID = numericID(post["id"]) else { return [] }
            let tagObjects = (post["postTags"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? [String: Any] }
            let names = tagObjects.compactMap { $0["name"] as? String }
            guard !names.contains(where: isBlocked) else { return [] }

            let tags = names.filter { !metaTags.contains($0.lowercased()) }.map(galleryTag)
            let artists = tagObjects.compactMap { tag -> String? in
                guard let name = tag["name"] as? String, !metaTags.contains(name.lowercased()),
                      let category = (tag["category"] as? [String: Any])?["name"] as? String,
                      category.lowercased().contains("artist") else { return nil }
                return galleryTag(name)
            }
            // nsfw = 에로(Anime Ero 등), unsafe = 노골적(Anime Porn·r34 등 '비밀 구역')
            let rating: ContentRating = (post["unsafe"] as? Bool ?? false) ? .explicit
                : (post["nsfw"] as? Bool ?? false) ? .questionable : .safe
            let score = Int(((post["rating"] as? Double) ?? 0).rounded())
            let created = (post["createdAt"] as? String).flatMap { dateParser.date(from: $0) }
            let slug = slug(names)

            return (post["attributes"] as? [[String: Any]] ?? []).compactMap { attribute in
                guard attribute["type"] as? String == "PICTURE",
                      let id = numericID(attribute["id"]),
                      let image = attribute["image"] as? [String: Any] else { return nil }
                let type = (image["type"] as? String ?? "JPEG").uppercased()
                let isVideo = (image["hasVideo"] as? Bool ?? false) || ["GIF", "MP4", "WEBM"].contains(type)
                let base = "https://img\(id % 2 == 1 ? 1 : 2).joyreactor.cc/pics/post/"
                func url(_ path: String) -> URL? { URL(string: base + path) }

                let preview: URL?
                let full: URL?
                var video: URL?
                if isVideo {
                    // 첫 장면 그림을 보여 주고 Mac 분석에도 이걸 넘김. 영상은 mp4 (iPad는 webm을 못 틂)
                    preview = url("static/\(slug)-\(id).jpeg")
                    full = preview
                    video = url("mp4/\(slug)-\(id).mp4")
                } else {
                    let ext = fileExtension[type] ?? "jpeg"
                    preview = url("\(slug)-\(id).\(ext)")
                    full = url("full/\(slug)-\(id).\(ext)")
                }
                guard let preview, let full else { return nil }
                return GalleryPost(
                    source: .joyreactor,
                    postID: id,
                    tags: tags,
                    artists: artists,
                    rating: rating,
                    score: score,
                    width: image["width"] as? Int ?? 0,
                    height: image["height"] as? Int ?? 0,
                    previewURL: preview,
                    sampleURL: preview,
                    fileURL: full,
                    created: created,
                    parentID: postID,
                    videoURL: video)
            }
        }
    }

    /// 분류용이라 그림 내용과 상관없는 태그
    private static let metaTags: Set<String> = [
        "фэндомы", "разное", "секретные разделы", "artist", "anime artist", "anime", "r34",
    ]

    private static let fileExtension = [
        "JPEG": "jpeg", "PNG": "png", "GIF": "gif", "BMP": "bmp", "TIFF": "tiff", "WEBP": "webp",
    ]

    /// 사이트처럼 앞의 태그 셋으로 파일 이름을 만듦 (사이트는 번호만 보지만 맞춰 둠)
    private static func slug(_ names: [String]) -> String {
        let joined = names.prefix(3).joined(separator: "-")
        let cleaned = joined.map { " ./?#%&\\+".contains($0) ? "-" : $0 }
        let text = String(cleaned).isEmpty ? "picture" : String(cleaned)
        return text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "picture"
    }

    /// "UG9zdDo2NDI2NDIz" (base64 "Post:6426423") → 6426423
    private static func numericID(_ value: Any?) -> Int? {
        guard let text = value as? String else { return nil }
        let decoded = Data(base64Encoded: text).flatMap { String(data: $0, encoding: .utf8) } ?? text
        return decoded.split(separator: ":").last.flatMap { Int($0) }
    }

    nonisolated(unsafe) private static let dateParser: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        return parser
    }()

    // MARK: 요청

    /// 요청 사이 간격 (사이트에 부담을 주지 않도록)
    private actor Pacer {
        private var last: ContinuousClock.Instant?
        private let gap = Duration.milliseconds(400)

        func wait() async {
            let now = ContinuousClock.now
            if let last, now - last < gap {
                let next = last + gap
                self.last = next
                try? await Task.sleep(until: next, clock: .continuous)
            } else {
                last = now
            }
        }
    }

    private static let pacer = Pacer()

    private static func graphQL(_ query: String, variables: [String: Any]) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        var lastError: Error = GalleryError.badResponse(.joyreactor, 0, nil)
        for endpoint in endpoints {
            await pacer.wait()
            try Task.checkCancellation()
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await BooruClient.session.data(for: request)
            } catch let error as URLError where error.code != .cancelled {
                // 이 주소가 막혔으면 다음 미러로
                lastError = GalleryError.network(.joyreactor, error)
                continue
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                lastError = GalleryError.badResponse(.joyreactor, status, nil)
                if status == 403 || status >= 500 { continue }
                throw lastError
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GalleryError.badResponse(.joyreactor, status, nil)
            }
            if let result = json["data"] as? [String: Any] { return result }
            let message = (json["errors"] as? [[String: Any]])?.first?["message"] as? String
            throw GalleryError.badResponse(.joyreactor, status, message)
        }
        throw lastError
    }
}
