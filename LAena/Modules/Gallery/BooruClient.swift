import Foundation

/// booru 사이트(yande.re · Konachan · Danbooru)에서 그림 목록을 받아옵니다.
/// 로그인 없이 공개 API만 씁니다. 미성년 태그가 붙은 그림은 여기서 걸러서 화면에 아예 오지 않습니다.
enum BooruClient {
    static let pageSize = 40

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept": "application/json"]
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 0)
        return URLSession(configuration: config)
    }()

    static var userAgent: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        return "LAena/\(version) (iPadOS; gallery)"
    }

    // MARK: 목록

    /// 태그 검색 (최신순, `order:score` 같은 메타 태그도 그대로 씀)
    static func posts(_ source: GallerySource, tags: [String], page: Int, rating: GalleryRatingFilter,
                      limit: Int = pageSize) async throws -> [GalleryPost] {
        var query = tags
        if let tag = ratingTag(source, rating) { query.append(tag) }
        let path = source.isMoebooru ? "post.json" : "posts.json"
        var url = source.baseURL.appending(path: path)
        url.append(queryItems: [
            URLQueryItem(name: "tags", value: query.joined(separator: " ")),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(limit)),
        ])
        return filter(try await fetch(url, source: source), rating: rating)
    }

    /// 인기 순위
    static func popular(_ source: GallerySource, period: GalleryPeriod, page: Int,
                        rating: GalleryRatingFilter) async throws -> [GalleryPost] {
        if source.isMoebooru {
            // popular_recent는 등급을 못 고르고 쪽도 없어서(주간 인기가 전부 성인 등급인 때도 있음)
            // 기간 안의 그림을 점수순으로 검색
            let days = switch period { case .day: 1; case .week: 7; case .month: 30 }
            let since = Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now
            let date = since.formatted(.iso8601.year().month().day())
            return try await posts(source, tags: ["order:score", "date:>=\(date)"], page: page, rating: rating)
        }
        var url = source.baseURL.appending(path: "explore/posts/popular.json")
        url.append(queryItems: [
            URLQueryItem(name: "scale", value: period.rawValue),
            URLQueryItem(name: "page", value: String(page)),
        ])
        return filter(try await fetch(url, source: source), rating: rating)
    }

    /// 검색창 자동 완성 (많이 쓰인 순)
    static func suggestTags(_ source: GallerySource, prefix: String) async -> [(name: String, count: Int)] {
        let text = prefix.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
        guard text.count >= 2 else { return [] }
        var url: URL
        if source.isMoebooru {
            url = source.baseURL.appending(path: "tag.json")
            url.append(queryItems: [
                URLQueryItem(name: "name", value: text),
                URLQueryItem(name: "order", value: "count"),
                URLQueryItem(name: "limit", value: "8"),
            ])
        } else {
            url = source.baseURL.appending(path: "autocomplete.json")
            url.append(queryItems: [
                URLQueryItem(name: "search[query]", value: text),
                URLQueryItem(name: "search[type]", value: "tag_query"),
                URLQueryItem(name: "limit", value: "8"),
            ])
        }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            let name = (item["name"] as? String) ?? (item["value"] as? String)
            guard let name, !CaptionProtocol.blockedTags.contains(name) else { return nil }
            let count = (item["count"] as? Int) ?? (item["post_count"] as? Int) ?? 0
            return (name, count)
        }
    }

    // MARK: 내부

    /// 고른 등급 조합을 검색 태그 하나로. 전부 고르면 태그 없음
    private static func ratingTag(_ source: GallerySource, _ rating: GalleryRatingFilter) -> String? {
        if source.safeOnly || rating.isAll { return nil }
        if source.isMoebooru {
            // Moebooru는 하나만 → rating:x, 둘이면 빠진 하나를 -rating:x
            if rating.ratings.count == 1, let only = rating.ratings.first { return "rating:\(only.rawValue)" }
            let missing = ContentRating.allCases.first { !rating.ratings.contains($0) }!
            return "-rating:\(missing.rawValue)"
        }
        // Danbooru 등급 g·s·q·e → Safe=g, Questionable=s·q, Explicit=e (쉼표로 여러 개)
        let codes = rating.ratings.sorted { $0.rawValue < $1.rawValue }.flatMap { rating -> [String] in
            switch rating {
            case .safe: ["g"]
            case .questionable: ["s", "q"]
            case .explicit: ["e"]
            }
        }
        return "rating:" + codes.joined(separator: ",")
    }

    private static func filter(_ posts: [GalleryPost], rating: GalleryRatingFilter) -> [GalleryPost] {
        posts.filter { !$0.isBlocked && rating.allows($0.rating) }
    }

    private static func fetch(_ url: URL, source: GallerySource) async throws -> [GalleryPost] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch let error as URLError where error.code != .cancelled {
            throw GalleryError.network(source, error)
        }
        guard let http = response as? HTTPURLResponse else { throw GalleryError.badResponse(source, 0, nil) }
        guard http.statusCode == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GalleryError.badResponse(source, http.statusCode, message)
        }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw GalleryError.badResponse(source, http.statusCode, nil)
        }
        return list.compactMap { source.isMoebooru ? moebooru($0, source) : danbooru($0) }
    }

    private static func moebooru(_ json: [String: Any], _ source: GallerySource) -> GalleryPost? {
        guard let id = json["id"] as? Int,
              let preview = url(json["preview_url"]),
              let file = url(json["file_url"]) ?? url(json["jpeg_url"]) else { return nil }
        let sample = url(json["sample_url"]) ?? url(json["jpeg_url"]) ?? file
        return GalleryPost(
            source: source,
            postID: id,
            tags: (json["tags"] as? String ?? "").split(separator: " ").map(String.init),
            artists: [],
            rating: ContentRating(booru: json["rating"] as? String ?? "q"),
            score: json["score"] as? Int ?? 0,
            width: json["width"] as? Int ?? 0,
            height: json["height"] as? Int ?? 0,
            previewURL: preview,
            sampleURL: sample,
            fileURL: file,
            created: (json["created_at"] as? Double).map { Date(timeIntervalSince1970: $0) })
    }

    private static func danbooru(_ json: [String: Any]) -> GalleryPost? {
        guard let id = json["id"] as? Int, let file = url(json["file_url"]) else { return nil }
        // 동영상·플래시는 빼고 그림만
        let ext = (json["file_ext"] as? String ?? "").lowercased()
        guard ["jpg", "jpeg", "png", "gif", "webp", "avif"].contains(ext) else { return nil }

        let variants = ((json["media_asset"] as? [String: Any])?["variants"] as? [[String: Any]]) ?? []
        func variant(_ type: String) -> URL? { url(variants.first { $0["type"] as? String == type }?["url"]) }

        let rating: ContentRating = switch json["rating"] as? String ?? "q" {
        case "g": .safe
        case "e": .explicit
        default: .questionable   // s(sensitive)·q
        }
        let created = (json["created_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return GalleryPost(
            source: .danbooru,
            postID: id,
            tags: (json["tag_string"] as? String ?? "").split(separator: " ").map(String.init),
            artists: (json["tag_string_artist"] as? String ?? "").split(separator: " ").map(String.init),
            rating: rating,
            score: json["score"] as? Int ?? 0,
            width: json["image_width"] as? Int ?? 0,
            height: json["image_height"] as? Int ?? 0,
            previewURL: variant("360x360") ?? url(json["preview_file_url"]) ?? file,
            sampleURL: url(json["large_file_url"]) ?? file,
            fileURL: file,
            created: created)
    }

    private static func url(_ value: Any?) -> URL? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return URL(string: text.hasPrefix("//") ? "https:" + text : text)
    }
}

enum GalleryError: LocalizedError {
    case network(GallerySource, URLError)
    case badResponse(GallerySource, Int, String?)

    var errorDescription: String? {
        switch self {
        case .network(let source, let error):
            switch error.code {
            case .notConnectedToInternet:
                return "인터넷에 연결돼 있지 않습니다."
            case .timedOut:
                return "\(source.title)이(가) 응답하지 않습니다. 잠시 뒤 다시 해 보세요."
            case .networkConnectionLost, .secureConnectionFailed, .cannotConnectToHost, .cannotFindHost:
                return "\(source.title)에 연결할 수 없습니다. 이 네트워크(통신사)에서 막힌 사이트일 수 있어요. 다른 사이트를 골라 보세요."
            default:
                return "\(source.title)에 연결하지 못했습니다. (\(error.localizedDescription))"
            }
        case .badResponse(let source, let status, let message):
            if let message, !message.isEmpty { return "\(source.title): \(message)" }
            switch status {
            case 403: return "\(source.title)이(가) 앱 접속을 막았습니다. 다른 사이트를 골라 보세요."
            case 422: return "검색어가 너무 많습니다. Danbooru는 태그를 2개까지 쓸 수 있어요."
            case 429: return "\(source.title)에 요청이 너무 많았습니다. 잠시 뒤 다시 해 보세요."
            default: return "\(source.title)에서 목록을 받지 못했습니다. (\(status))"
            }
        }
    }
}
