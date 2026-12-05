import Foundation

/// 그림을 가져오는 사이트
enum GallerySource: String, Codable, CaseIterable, Identifiable, Sendable {
    case yandere
    case konachan
    case danbooru

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yandere: "yande.re"
        case .konachan: "Konachan"
        case .danbooru: "Danbooru"
        }
    }

    var note: String {
        switch self {
        case .yandere: "고화질 일러스트 · 모든 등급"
        case .konachan: "배경화면 위주 · 안전 등급만 (konachan.net)"
        case .danbooru: "태그가 가장 자세함 · 네트워크에 따라 막힐 수 있음"
        }
    }

    var baseURL: URL {
        switch self {
        case .yandere: URL(string: "https://yande.re")!
        case .konachan: URL(string: "https://konachan.net")!
        case .danbooru: URL(string: "https://danbooru.donmai.us")!
        }
    }

    /// Moebooru 계열(yande.re · Konachan)은 같은 API
    var isMoebooru: Bool { self != .danbooru }

    /// 이 사이트가 안전 등급만 보여 주는지
    var safeOnly: Bool { self == .konachan }

    func pageURL(postID: Int) -> URL {
        switch self {
        case .danbooru: baseURL.appending(path: "posts/\(postID)")
        default: baseURL.appending(path: "post/show/\(postID)")
        }
    }
}

/// 보여 줄 등급 (각각 켜고 끔). 적어도 하나는 켜져 있음
struct GalleryRatingFilter: Hashable, Sendable {
    private(set) var ratings: Set<ContentRating>

    static let safeOnly = GalleryRatingFilter(ratings: [.safe])
    static let all = GalleryRatingFilter(ratings: Set(ContentRating.allCases))

    init(ratings: Set<ContentRating>) {
        self.ratings = ratings.isEmpty ? [.safe] : ratings
    }

    /// 저장 값: "s", "qe", "sqe" … (예전 값 safe·questionable·all도 읽음)
    init(stored: String?) {
        switch stored {
        case "safe": self = .safeOnly
        case "questionable": self.init(ratings: [.safe, .questionable])
        case "all": self = .all
        default:
            let set = Set((stored ?? "").compactMap { ContentRating(rawValue: String($0)) })
            self.init(ratings: set)
        }
    }

    var stored: String {
        ContentRating.allCases.filter(ratings.contains).map(\.rawValue).joined()
    }

    func allows(_ rating: ContentRating) -> Bool { ratings.contains(rating) }

    var isAll: Bool { ratings.count == ContentRating.allCases.count }

    /// 하나를 켜고 끔. 마지막 하나는 끌 수 없음
    mutating func toggle(_ rating: ContentRating) {
        if ratings.contains(rating) {
            if ratings.count > 1 { ratings.remove(rating) }
        } else {
            ratings.insert(rating)
        }
    }
}

extension ContentRating {
    /// yande.re 표기 그대로
    var title: String {
        switch self {
        case .safe: "Safe"
        case .questionable: "Questionable"
        case .explicit: "Explicit"
        }
    }

    var shortTitle: String {
        switch self {
        case .safe: "S"
        case .questionable: "Q"
        case .explicit: "E"
        }
    }
}

/// 화면 위쪽 목록 종류
enum GalleryFeed: String, CaseIterable, Identifiable, Sendable {
    case forYou
    case popular
    case latest
    case favorites
    case analyzed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forYou: "추천"
        case .popular: "인기"
        case .latest: "최신"
        case .favorites: "좋아요"
        case .analyzed: "분석함"
        }
    }

    var symbol: String {
        switch self {
        case .forYou: "sparkles"
        case .popular: "flame"
        case .latest: "clock"
        case .favorites: "heart"
        case .analyzed: "text.viewfinder"
        }
    }

    /// 사이트에서 받지 않고 iPad에 있는 목록
    var isLocal: Bool { self == .favorites || self == .analyzed }
}

/// 인기 순위 기간
enum GalleryPeriod: String, CaseIterable, Identifiable, Sendable {
    case day, week, month

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: "오늘"
        case .week: "이번 주"
        case .month: "이번 달"
        }
    }
}

/// 그림 한 장
struct GalleryPost: Codable, Hashable, Identifiable, Sendable {
    var source: GallerySource
    var postID: Int
    var tags: [String]
    /// 작가 태그 (Danbooru만 따로 옴)
    var artists: [String]
    var rating: ContentRating
    var score: Int
    var width: Int
    var height: Int
    /// 목록용 작은 그림
    var previewURL: URL
    /// 크게 볼 그림 (원본보다 가벼움)
    var sampleURL: URL
    /// 원본
    var fileURL: URL
    var created: Date?

    /// 사이트를 넘어 겹치지 않는 열쇠. Mac 캡션 저장 열쇠로도 씀
    var id: String { "\(source.rawValue):\(postID)" }

    var pageURL: URL { source.pageURL(postID: postID) }

    var aspect: Double { height > 0 ? Double(width) / Double(height) : 1 }

    var fileName: String {
        let ext = fileURL.pathExtension.isEmpty ? "jpg" : fileURL.pathExtension
        return "\(source.rawValue)-\(postID).\(ext)"
    }

    var isBlocked: Bool {
        tags.contains { CaptionProtocol.blockedTags.contains($0) }
    }
}

/// 추천 점수에 쓰지 않는 태그 (그림 내용과 상관없음)
enum GalleryTagFilter {
    static let ignored: Set<String> = [
        "highres", "absurdres", "incredibly_absurdres", "lowres", "tagme", "translated",
        "translation_request", "commentary", "commentary_request", "english_commentary",
        "artist_request", "character_request", "copyright_request", "bad_id", "bad_pixiv_id",
        "bad_twitter_id", "jpeg_artifacts", "md5_mismatch", "resized", "upscaled", "watermark",
        "signature", "web_address", "twitter_username", "dated", "official_art", "scan",
        "duplicate", "third-party_edit", "photoshop_(medium)", "variant_set", "image_sample",
        "pixiv_sample", "check_translation", "partially_translated", "non-web_source",
        "fixme", "wallpaper", "game_cg",
    ]

    static func counts(_ tag: String) -> Bool {
        !ignored.contains(tag) && !tag.hasPrefix("rating:")
    }
}
