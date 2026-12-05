import Foundation

/// 이미지 분석(Caption): Mac(Host)이 로컬 조이캡션 모델로 이미지 설명을 만들어 iPad에 돌려주는 규약.
///
/// Host는 `_laenacaption._tcp` Bonjour 서비스로 자신을 알리고 아래 HTTP 경로로 응답합니다.
/// 이미지는 iPad가 보내지 않고 URL만 넘기면 Mac이 직접 받아옵니다 (허용된 이미지 사이트만).
/// 모델은 요청이 올 때만 켜지고, 한동안 요청이 없으면 꺼져서 메모리를 돌려줍니다.
///
///   GET /info                                       → CaptionHostInfo
///   GET /caption?url=<이미지 URL>&mode=short|long|tags[&key=yandere:123][&cacheOnly=1]
///                                                   → CaptionResult
///       · key: 같은 그림을 알아보는 열쇠 (없으면 URL). 결과는 Mac에 저장돼서 다음엔 바로 나옴
///       · cacheOnly=1: 저장된 결과만 확인 (없으면 404, 모델을 켜지 않음)
///   GET /persona?url=<이미지 URL>&rating=s|q|e&persona=<id>[&key=yandere:123][&tags=a b c][&cacheOnly=1]
///                                                   → PersonaResult
///       · 로컬 캡션(영어)을 만든 뒤 Gemini(s 등급) / Grok(q·e 등급)이 페르소나 말투의 한국어로 다듬음
///       · 한쪽이 거부하면 다른 쪽으로 한 번, 둘 다 거부하면 refused=true와 영어 캡션을 돌려줌
///   GET /personas                                   → [PersonaInfo]
///   tags에 미성년 태그가 있으면 /caption·/persona 모두 403
///   오류는 CaptionError JSON. 503이면 Mac이 쉬는 중(원격 화면 연결 중·메모리 부족) → retryAfter초 뒤 다시
enum CaptionProtocol {
    static let serviceType = "_laenacaption._tcp"
    static let defaultPort: UInt16 = 52791
    static let version = 1

    /// 이미지를 받아올 수 있는 사이트 (도메인 끝 일치)
    static let allowedImageHosts = [
        "yande.re", "konachan.com", "konachan.net",
        "donmai.us", "safebooru.org", "gelbooru.com",
        "joyreactor.cc", "joyreactor.com", "reactor.cc",
    ]

    /// 이 태그가 하나라도 있으면 분석도 페르소나도 하지 않음 (미성년 묘사)
    static let blockedTags: Set<String> = [
        "loli", "lolicon", "shota", "shotacon", "child", "children", "toddler",
        "kindergarten_uniform", "elementary_school_student", "aged_down",
        "gay",
    ]

    static func hasBlockedTag(_ tags: String) -> Bool {
        tags.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "+" })
            .contains { blockedTags.contains(String($0)) }
    }
}

/// booru 등급. s = 안전, q = 애매(수영복·속옷 등), e = 노골적
enum ContentRating: String, Codable, CaseIterable, Sendable {
    case safe = "s"
    case questionable = "q"
    case explicit = "e"

    init(booru value: String) {
        switch value.lowercased().prefix(1) {
        case "s", "g": self = .safe          // Danbooru의 general·sensitive도 s로
        case "q": self = .questionable
        case "e": self = .explicit
        default: self = .questionable
        }
    }
}

enum PersonaProvider: String, Codable, CaseIterable, Sendable {
    case gemini
    case grok

    var title: String {
        switch self {
        case .gemini: "Gemini"
        case .grok: "Grok"
        }
    }
}

struct PersonaInfo: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
}

struct PersonaResult: Codable, Sendable {
    var key: String
    var persona: String
    /// 페르소나 말투의 한국어 문장 (거부되면 영어 캡션)
    var text: String
    /// 바탕이 된 영어 캡션
    var caption: String
    /// 실제로 답한 AI (거부되면 nil)
    var provider: PersonaProvider?
    var refused: Bool
    var cached: Bool
    var seconds: Double
}

enum CaptionMode: String, Codable, CaseIterable, Sendable {
    /// 짧은 설명 (한두 문장)
    case short
    /// 긴 설명
    case long
    /// 태그 목록 (자유 단어 — booru 공식 태그와는 다름)
    case tags

    var prompt: String {
        switch self {
        case .short: "Write a short descriptive caption for this image in a casual tone."
        case .long: "Write a long descriptive caption for this image in a formal tone."
        case .tags: "Write a list of Booru-like tags for this image."
        }
    }

    var maxTokens: Int {
        switch self {
        case .short: 160
        case .long: 512
        case .tags: 256
        }
    }

    var title: String {
        switch self {
        case .short: "짧은 설명"
        case .long: "긴 설명"
        case .tags: "태그"
        }
    }
}

struct CaptionHostInfo: Codable, Sendable {
    var name: String
    var version: Int
    var model: String
    /// unloaded · loading · ready · working · paused
    var state: String
    var modes: [CaptionMode]
}

struct CaptionResult: Codable, Sendable {
    var key: String
    var mode: CaptionMode
    /// 영어 설명
    var text: String
    var model: String
    /// 저장돼 있던 결과인지
    var cached: Bool
    /// 분석에 걸린 시간 (초, 모델 켜는 시간 포함)
    var seconds: Double
}

struct CaptionError: Codable, Sendable {
    var error: String
    var retryAfter: Int?
}
