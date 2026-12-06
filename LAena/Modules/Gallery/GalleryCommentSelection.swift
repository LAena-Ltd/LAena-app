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
    /// nil은 페르소나 id가 없던 버전의 분석입니다.
    case direct(String?)

    static let translateID = "_translate"
    private static let legacyDirectID = "_direct_gemini"
    private static let directPrefix = legacyDirectID + ":"

    init(kind: Kind, personaID: String, directPersonaID: String) {
        switch kind {
        case .persona: self = .persona(personaID)
        case .translate: self = .translate
        case .direct: self = .direct(directPersonaID)
        }
    }

    init(archiveKey: String) {
        switch archiveKey {
        case Self.translateID: self = .translate
        case Self.legacyDirectID: self = .direct(nil)
        default:
            if archiveKey.hasPrefix(Self.directPrefix) {
                self = .direct(String(archiveKey.dropFirst(Self.directPrefix.count)))
            } else {
                self = .persona(archiveKey)
            }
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
        case .direct(let id): id.map { Self.directPrefix + $0 } ?? Self.legacyDirectID
        }
    }

    /// 현재 선호 방식의 결과가 있으면 우선하고, 없으면 저장된 결과를 엽니다.
    func preferringSaved(_ keys: some Collection<String>) -> Self {
        if keys.contains(archiveKey) { return self }
        let savedDirect = keys.filter { Self(archiveKey: $0).kind == .direct }.min()
        if kind == .direct, let savedDirect { return Self(archiveKey: savedDirect) }
        if let persona = keys.filter({ Self(archiveKey: $0).kind == .persona }).min() { return .persona(persona) }
        if keys.contains(Self.translateID) { return .translate }
        if let savedDirect { return Self(archiveKey: savedDirect) }
        return self
    }
}
