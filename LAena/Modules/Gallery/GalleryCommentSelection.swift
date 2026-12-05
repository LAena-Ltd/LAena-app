/// 분석 방식과 분석함에 저장된 결과의 열쇠를 함께 판별합니다.
enum GalleryCommentSelection: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case persona, translate, direct

        var id: String { rawValue }
        var title: String {
            switch self {
            case .persona: "페르소나"
            case .translate: "번역만"
            case .direct: "API 직접 분석"
            }
        }
    }

    case persona(String)
    case translate
    case direct

    static let translateID = "_translate"
    static let directID = "_direct_gemini"

    init(kind: Kind, personaID: String) {
        switch kind {
        case .persona: self = .persona(personaID)
        case .translate: self = .translate
        case .direct: self = .direct
        }
    }

    init(archiveKey: String) {
        switch archiveKey {
        case Self.translateID: self = .translate
        case Self.directID: self = .direct
        default: self = .persona(archiveKey)
        }
    }

    var kind: Kind {
        switch self {
        case .persona: .persona
        case .translate: .translate
        case .direct: .direct
        }
    }

    var archiveKey: String {
        switch self {
        case .persona(let id): id
        case .translate: Self.translateID
        case .direct: Self.directID
        }
    }

    /// 현재 선호 방식의 결과가 있으면 우선하고, 없으면 저장된 결과를 엽니다.
    func preferringSaved(_ keys: some Collection<String>) -> Self {
        if keys.contains(archiveKey) { return self }
        if let persona = keys.filter({ Self(archiveKey: $0).kind == .persona }).min() { return .persona(persona) }
        if keys.contains(Self.translateID) { return .translate }
        if keys.contains(Self.directID) { return .direct }
        return self
    }
}
