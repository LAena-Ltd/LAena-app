import Foundation
import Observation

/// Mac(LAena Host)의 이미지 분석에 그림 설명을 부탁합니다.
/// 이미지는 보내지 않고 URL만 넘깁니다. Mac이 직접 받아서 로컬 조이캡션으로 영어 설명을 만들고,
/// 페르소나를 고르면 Gemini·Grok이 그 말투의 한국어로 다듬어 줍니다.
@MainActor
@Observable
final class GalleryCaptionClient {
    nonisolated static let geminiKeyAccount = "gallery.directAnalysis.gemini"

    enum HostState: Equatable {
        case searching
        case found(name: String, url: URL)
        case notFound
    }

    private(set) var host: HostState = .searching
    private(set) var personas: [PersonaInfo] = []

    /// 직접 넣은 주소 (Tailscale 등). 비우면 같은 Wi‑Fi에서 자동으로 찾음
    var manualAddress: String {
        didSet { UserDefaults.standard.set(manualAddress, forKey: Keys.address) }
    }
    var personaID: String {
        didSet { UserDefaults.standard.set(personaID, forKey: Keys.persona) }
    }

    var kind: GalleryCommentSelection.Kind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: Keys.kind) }
    }

    var selection: GalleryCommentSelection {
        get { GalleryCommentSelection(kind: kind, personaID: personaID, directPersonaID: directPersona.id) }
        set {
            if case .persona(let id) = newValue { personaID = id }
            if case .direct(let id?) = newValue, directPersonas.contains(where: { $0.id == id }) { directPersonaID = id }
            kind = newValue.kind
        }
    }

    private(set) var hasDirectAPIKey = KeychainStore.load(account: Keys.directAPIKey) != nil
    var directModel: GalleryDirectAnalysis.Model {
        didSet { UserDefaults.standard.set(directModel.rawValue, forKey: Keys.directModel) }
    }
    /// 직접 만든 페르소나 (기본 셋 뒤에 붙음). 여러 개 저장해 두고 골라 씀
    var directCustomPersonas: [GalleryDirectAnalysis.Persona] {
        didSet { saveDirectPersonas() }
    }
    /// 지금 고른 페르소나
    var directPersonaID: String {
        didSet { UserDefaults.standard.set(directPersonaID, forKey: Keys.directPersonaID) }
    }

    var directPersonas: [GalleryDirectAnalysis.Persona] {
        GalleryDirectAnalysis.Persona.builtIns + directCustomPersonas
    }

    var directPersona: GalleryDirectAnalysis.Persona {
        get { directPersonas.first { $0.id == directPersonaID } ?? .neutral }
        set { directPersonaID = newValue.id }
    }

    /// 새로 만들거나 고친 페르소나 저장 (기본 셋은 고치지 않음)
    func upsertDirectPersona(_ persona: GalleryDirectAnalysis.Persona) {
        guard !persona.isBuiltIn else { return }
        if let index = directCustomPersonas.firstIndex(where: { $0.id == persona.id }) {
            directCustomPersonas[index] = persona
        } else {
            directCustomPersonas.append(persona)
        }
    }

    func deleteDirectPersona(_ id: String) {
        directCustomPersonas.removeAll { $0.id == id }
        if directPersonaID == id { directPersonaID = GalleryDirectAnalysis.Persona.neutral.id }
    }

    private func saveDirectPersonas() {
        guard let data = try? JSONEncoder().encode(directCustomPersonas) else { return }
        UserDefaults.standard.set(data, forKey: Keys.directPersonas)
    }

    private enum Keys {
        static let address = "gallery.captionAddress"
        static let persona = "gallery.persona"
        static let kind = "gallery.commentKind"
        static let directAPIKey = GalleryCaptionClient.geminiKeyAccount
        static let directModel = "gallery.directAnalysis.model"
        /// 예전(1.4.10~1.4.11): 기본 셋 중 하나 또는 custom + 직접 입력 한 개
        static let directPersona = "gallery.directAnalysis.persona"
        static let directCustomPersona = "gallery.directAnalysis.customPersona"
        static let directPersonas = "gallery.directAnalysis.personas"
        static let directPersonaID = "gallery.directAnalysis.personaID"
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        // 모델을 켜는 데 20초쯤, 긴 설명과 AI 다듬기까지 더하면 1분 가까이 걸릴 수 있음
        config.timeoutIntervalForRequest = 180
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    init() {
        manualAddress = UserDefaults.standard.string(forKey: Keys.address) ?? ""
        personaID = UserDefaults.standard.string(forKey: Keys.persona) ?? "curator"
        kind = GalleryCommentSelection.Kind(rawValue: UserDefaults.standard.string(forKey: Keys.kind) ?? "") ?? .persona
        directModel = GalleryDirectAnalysis.Model(rawValue: UserDefaults.standard.string(forKey: Keys.directModel) ?? "") ?? .hydrogen
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Keys.directPersonas),
           let saved = try? JSONDecoder().decode([GalleryDirectAnalysis.Persona].self, from: data) {
            directCustomPersonas = saved
            directPersonaID = defaults.string(forKey: Keys.directPersonaID) ?? GalleryDirectAnalysis.Persona.neutral.id
        } else {
            // 예전 설정: '직접 입력' 한 개를 첫 내 페르소나로 옮김
            let oldText = (defaults.string(forKey: Keys.directCustomPersona) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let migrated = oldText.isEmpty ? [] : [GalleryDirectAnalysis.Persona.new(name: "내 페르소나", instruction: oldText)]
            directCustomPersonas = migrated
            let old = defaults.string(forKey: Keys.directPersona) ?? ""
            directPersonaID = old == "custom" ? (migrated.first?.id ?? GalleryDirectAnalysis.Persona.neutral.id)
                : (GalleryDirectAnalysis.Persona.builtIns.first { $0.id == old }?.id ?? GalleryDirectAnalysis.Persona.neutral.id)
            saveDirectPersonas()
            defaults.set(directPersonaID, forKey: Keys.directPersonaID)
        }
    }

    var baseURL: URL? {
        if case let .found(_, url) = host { return url }
        return nil
    }

    // MARK: Mac 찾기

    /// 직접 넣은 주소가 있으면 그걸, 없으면 Tiger가 Bonjour로 찾은 Mac에 이미지 분석 포트로 붙음
    func locate(using tiger: TigerHostBrowser) async {
        if let url = Self.url(fromAddress: manualAddress) {
            await connect(name: url.host() ?? manualAddress, url: url)
            return
        }
        let candidates = tiger.hosts.filter { $0.endpoint != nil }
        guard !candidates.isEmpty else {
            host = .notFound
            return
        }
        for candidate in candidates {
            guard let endpoint = candidate.endpoint,
                  let tigerURL = try? await TigerHostBrowser.resolve(endpoint),
                  var parts = URLComponents(url: tigerURL, resolvingAgainstBaseURL: false) else { continue }
            parts.port = Int(CaptionProtocol.defaultPort)
            guard let url = parts.url else { continue }
            if await connect(name: candidate.name, url: url) { return }
        }
        host = .notFound
    }

    @discardableResult
    private func connect(name: String, url: URL) async -> Bool {
        do {
            let info: CaptionHostInfo = try await get(url.appending(path: "info"))
            host = .found(name: info.name.isEmpty ? name : info.name, url: url)
            personas = (try? await get(url.appending(path: "personas"))) ?? []
            if !personas.isEmpty, !personas.contains(where: { $0.id == personaID }) {
                personaID = personas[0].id
            }
            return true
        } catch {
            host = .notFound
            return false
        }
    }

    // MARK: 요청

    func saveDirectAPIKey(_ value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: \.isWhitespace),
              KeychainStore.save(key, account: Keys.directAPIKey) else { return false }
        hasDirectAPIKey = true
        return true
    }

    func removeDirectAPIKey() {
        KeychainStore.delete(account: Keys.directAPIKey)
        hasDirectAPIKey = KeychainStore.load(account: Keys.directAPIKey) != nil
    }

    /// `onText`를 주면 답을 받는 대로 넘겨 줌 (스트리밍). 대기열처럼 화면이 없으면 nil
    func directAnalysis(for post: GalleryPost, localImage: URL?, options: GalleryDirectAnalysis.Options,
                        onText: GalleryDirectAnalysis.Partial? = nil) async throws -> PersonaResult {
        guard let key = KeychainStore.load(account: Keys.directAPIKey) else {
            throw GalleryDirectAnalysis.Failure.noKey
        }
        let started = Date()
        let text: String
        if let onText {
            text = try await GalleryDirectAnalysis.streamAnalyze(post, localImage: localImage, key: key,
                                                                 options: options, onText: onText).text
        } else {
            text = try await GalleryDirectAnalysis.analyze(post, localImage: localImage, key: key, options: options)
        }
        return PersonaResult(key: post.id, persona: GalleryCommentSelection.direct(options.persona.id).archiveKey,
                             text: text, caption: "",
                             provider: .gemini, refused: false, cached: false,
                             seconds: Date().timeIntervalSince(started),
                             analysisModel: options.model.title, analysisPersona: options.persona.name)
    }

    /// 분석에 이어 이 그림을 두고 대화. `history`는 첫 분석 답부터 마지막 질문까지
    func directChat(for post: GalleryPost, localImage: URL?, history: [GalleryDirectAnalysis.Turn],
                    options: GalleryDirectAnalysis.Options,
                    onText: GalleryDirectAnalysis.Partial? = nil) async throws -> GalleryDirectAnalysis.Reply {
        guard let key = KeychainStore.load(account: Keys.directAPIKey) else {
            throw GalleryDirectAnalysis.Failure.noKey
        }
        if let onText {
            return try await GalleryDirectAnalysis.streamChat(post, localImage: localImage, history: history, key: key,
                                                              options: options, onText: onText)
        }
        return try await GalleryDirectAnalysis.chat(post, localImage: localImage, history: history, key: key, options: options)
    }

    /// 페르소나 코멘트. `onlySaved`면 Mac에 저장된 것만 확인하고 없으면 nil (모델을 켜지 않음)
    func comment(for post: GalleryPost, persona: String? = nil, onlySaved: Bool = false) async throws -> PersonaResult? {
        guard let base = baseURL else { throw CaptionClientError.noHost }
        var url = base.appending(path: "persona")
        url.append(queryItems: common(post) + [
            URLQueryItem(name: "rating", value: post.rating.rawValue),
            URLQueryItem(name: "persona", value: persona ?? personaID),
        ] + (onlySaved ? [URLQueryItem(name: "cacheOnly", value: "1")] : []))
        do {
            return try await get(url)
        } catch CaptionClientError.notSaved {
            return nil
        }
    }

    /// 영어 설명만 (짧게·길게·태그). `onlySaved`면 Mac에 저장된 것만 확인하고 없으면 nil
    func caption(for post: GalleryPost, mode: CaptionMode, onlySaved: Bool = false) async throws -> CaptionResult? {
        guard let base = baseURL else { throw CaptionClientError.noHost }
        var url = base.appending(path: "caption")
        url.append(queryItems: common(post) + [URLQueryItem(name: "mode", value: mode.rawValue)]
                   + (onlySaved ? [URLQueryItem(name: "cacheOnly", value: "1")] : []))
        do {
            return try await get(url)
        } catch CaptionClientError.notSaved {
            return nil
        }
    }

    private func common(_ post: GalleryPost) -> [URLQueryItem] {
        [
            URLQueryItem(name: "url", value: post.sampleURL.absoluteString),
            URLQueryItem(name: "key", value: post.id),
            URLQueryItem(name: "tags", value: post.tags.joined(separator: " ")),
        ]
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let (data, response) = try await Self.session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let problem = try? JSONDecoder().decode(CaptionError.self, from: data)
            switch status {
            case 404 where url.query()?.contains("cacheOnly=1") == true:
                throw CaptionClientError.notSaved
            case 503:
                throw CaptionClientError.resting(problem?.retryAfter ?? 60)
            default:
                throw CaptionClientError.server(status, problem?.error)
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func url(fromAddress text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") { trimmed.removeFirst(7) }
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let hasPort = trimmed.split(separator: ":").count == 2
        return URL(string: "http://\(hasPort ? trimmed : "\(trimmed):\(CaptionProtocol.defaultPort)")/")
    }
}

enum CaptionClientError: LocalizedError {
    case noHost
    case notSaved
    case resting(Int)
    case server(Int, String?)

    var errorDescription: String? {
        switch self {
        case .noHost:
            return "이미지 분석을 켠 Mac을 찾지 못했습니다. Mac의 LAena Host에서 '이미지 분석'을 켜고 같은 Wi‑Fi에 연결하세요."
        case .notSaved:
            return "아직 만든 설명이 없습니다."
        case .resting(let seconds):
            return "Mac이 쉬는 중입니다 (원격 화면 연결 중이거나 메모리가 부족). \(seconds)초쯤 뒤에 다시 해 보세요."
        case .server(let status, let message):
            if status == 403 { return message ?? "이 그림은 분석할 수 없습니다." }
            return message.map { "Mac: \($0)" } ?? "Mac에서 오류가 났습니다. (\(status))"
        }
    }
}
