import Foundation

/// 그림을 가져오는 사이트
enum GallerySource: String, Codable, CaseIterable, Identifiable, Sendable {
    case yandere
    case konachan
    case danbooru
    case joyreactor
    /// 내 사진 (사진 앱·Tiger에서 가져온 것). 사이트 목록에는 나오지 않음
    case mine

    var id: String { rawValue }

    /// 위쪽에서 고르는 사이트들
    static let sites: [GallerySource] = allCases.filter { $0 != .mine }

    var title: String {
        switch self {
        case .yandere: "yande.re"
        case .konachan: "Konachan"
        case .danbooru: "Danbooru"
        case .joyreactor: "JoyReactor"
        case .mine: "내 사진"
        }
    }

    var note: String {
        switch self {
        case .yandere: "고화질 일러스트 · 모든 등급"
        case .konachan: "배경화면 위주 · 안전 등급만 (konachan.net)"
        case .danbooru: "태그가 가장 자세함 · 네트워크에 따라 막힐 수 있음"
        case .joyreactor: "러시아 커뮤니티 · 움짤 포함 · 태그는 영어·러시아어"
        case .mine: "사진 앱·Tiger에서 가져온 사진 · Gemini 직접 분석만"
        }
    }

    var baseURL: URL {
        switch self {
        case .yandere: URL(string: "https://yande.re")!
        case .konachan: URL(string: "https://konachan.net")!
        case .danbooru: URL(string: "https://danbooru.donmai.us")!
        case .joyreactor: URL(string: "https://joyreactor.cc")!
        case .mine: URL(string: "\(GalleryMine.scheme):/")!
        }
    }

    /// Moebooru 계열(yande.re · Konachan)은 같은 API
    var isMoebooru: Bool { self == .yandere || self == .konachan }

    /// booru 사이트인지 (JoyReactor는 따로 받음)
    var isBooru: Bool { self != .joyreactor && self != .mine }

    /// 이 사이트가 안전 등급만 보여 주는지
    var safeOnly: Bool { self == .konachan }

    /// 인기 순위에서 기간(오늘·이번 주·이번 달)을 고를 수 있는지. JoyReactor는 사이트의 '베스트' 목록을 그대로 씀
    var hasPeriods: Bool { self != .joyreactor }

    func pageURL(postID: Int) -> URL {
        switch self {
        case .danbooru: baseURL.appending(path: "posts/\(postID)")
        case .joyreactor: baseURL.appending(path: "post/\(postID)")
        case .mine: baseURL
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
    case mine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forYou: "추천"
        case .popular: "인기"
        case .latest: "최신"
        case .favorites: "좋아요"
        case .analyzed: "분석함"
        case .mine: "내 사진"
        }
    }

    var symbol: String {
        switch self {
        case .forYou: "sparkles"
        case .popular: "flame"
        case .latest: "clock"
        case .favorites: "heart"
        case .analyzed: "text.viewfinder"
        case .mine: "photo.on.rectangle.angled"
        }
    }

    /// 사이트에서 받지 않고 iPad에 있는 목록
    var isLocal: Bool { self == .favorites || self == .analyzed || self == .mine }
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
    /// 글 번호 (JoyReactor는 글 하나에 그림이 여러 장이라 postID는 그림 번호, 이건 글 번호)
    var parentID: Int? = nil
    /// 움짤·동영상 (JoyReactor의 GIF·WEBM·MP4는 mp4로 받음). 있으면 sampleURL은 첫 장면 그림
    var videoURL: URL? = nil

    /// 사이트를 넘어 겹치지 않는 열쇠. Mac 캡션 저장 열쇠로도 씀
    var id: String { "\(source.rawValue):\(postID)" }

    var pageURL: URL { source.pageURL(postID: parentID ?? postID) }

    var isVideo: Bool { videoURL != nil }

    var aspect: Double { height > 0 ? Double(width) / Double(height) : 1 }

    var fileName: String {
        let ext = fileURL.pathExtension.isEmpty ? "jpg" : fileURL.pathExtension
        return "\(source.rawValue)-\(postID).\(ext)"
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
