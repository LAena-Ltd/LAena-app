/// Gemini로 보내기 전에 거르는 그림 (미성년 묘사 태그, 영어·러시아어).
/// 태그가 없는 내 사진은 해당하지 않습니다.
enum GalleryContentGuard {
    /// 이 낱말이 태그에 들어 있으면 보내지 않음
    static let blockedWords: Set<String> = [
        "loli", "lolicon", "shota", "shotacon", "toddlercon",
        "лоли", "лоликон", "шота", "шотакон",
    ]

    /// 태그 전체가 이것이면 보내지 않음
    static let blockedTags: Set<String> = [
        "child", "children", "kids", "toddler", "kindergarten_uniform", "elementary_school_student", "aged_down",
        "lolita", "лолита", "дети", "ребенок", "ребёнок", "детский_сад", "детсад", "детишки", "малыш", "малыши",
    ]

    static func isBlocked(_ post: GalleryPost) -> Bool {
        (post.tags + post.artists).contains { tag in
            let name = tag.lowercased()
            if blockedTags.contains(name) { return true }
            return name.split(whereSeparator: { !$0.isLetter }).contains { blockedWords.contains(String($0)) }
        }
    }
}
