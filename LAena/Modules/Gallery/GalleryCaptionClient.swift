import Foundation
import Observation

/// Mac(LAena Host)의 이미지 분석에 그림 설명을 부탁합니다.
/// 이미지는 보내지 않고 URL만 넘깁니다. Mac이 직접 받아서 로컬 조이캡션으로 영어 설명을 만들고,
/// 페르소나를 고르면 Gemini·Grok이 그 말투의 한국어로 다듬어 줍니다.
@MainActor
@Observable
final class GalleryCaptionClient {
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

    /// 코멘트 종류: Mac 분석 후 페르소나·번역 또는 iPad에서 Gemini 직접 분석
    enum CommentKind: String, CaseIterable, Identifiable {
        case persona
        case translate
        case direct

        var id: String { rawValue }
        var title: String {
            switch self {
            case .persona: "페르소나"
            case .translate: "번역만"
            case .direct: "API 직접 분석"
            }
        }
    }

    var kind: CommentKind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: Keys.kind) }
    }

    /// 분석함에 번역을 보관할 때 쓰는 이름 (페르소나 id 자리)
    static let translateID = "_translate"
    static let directID = "_direct_gemini"

    /// 지금 보여 줄 코멘트의 열쇠
    var activeID: String {
        switch kind {
        case .persona: personaID
        case .translate: Self.translateID
        case .direct: Self.directID
        }
    }

    private(set) var hasDirectAPIKey = KeychainStore.load(account: Keys.directAPIKey) != nil
    var directModel: GalleryDirectAnalysis.Model {
        didSet { UserDefaults.standard.set(directModel.rawValue, forKey: Keys.directModel) }
    }
    var directPersona: GalleryDirectAnalysis.Persona {
        didSet { UserDefaults.standard.set(directPersona.rawValue, forKey: Keys.directPersona) }
    }
    var directCustomPersona: String {
        didSet { UserDefaults.standard.set(directCustomPersona, forKey: Keys.directCustomPersona) }
    }

    var directOptions: GalleryDirectAnalysis.Options {
        .init(model: directModel, persona: directPersona, customPersona: directCustomPersona)
    }

    private enum Keys {
        static let address = "gallery.captionAddress"
        static let persona = "gallery.persona"
        static let kind = "gallery.commentKind"
        static let directAPIKey = "gallery.directAnalysis.gemini"
        static let directModel = "gallery.directAnalysis.model"
        static let directPersona = "gallery.directAnalysis.persona"
        static let directCustomPersona = "gallery.directAnalysis.customPersona"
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
        kind = CommentKind(rawValue: UserDefaults.standard.string(forKey: Keys.kind) ?? "") ?? .persona
        directModel = GalleryDirectAnalysis.Model(rawValue: UserDefaults.standard.string(forKey: Keys.directModel) ?? "") ?? .hydrogen
        directPersona = GalleryDirectAnalysis.Persona(rawValue: UserDefaults.standard.string(forKey: Keys.directPersona) ?? "") ?? .neutral
        directCustomPersona = UserDefaults.standard.string(forKey: Keys.directCustomPersona) ?? ""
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

    func directAnalysis(for post: GalleryPost, localImage: URL?, options: GalleryDirectAnalysis.Options) async throws -> PersonaResult {
        guard let key = KeychainStore.load(account: Keys.directAPIKey) else {
            throw GalleryDirectAnalysis.Failure.noKey
        }
        let started = Date()
        let text = try await GalleryDirectAnalysis.analyze(post, localImage: localImage, key: key, options: options)
        return PersonaResult(key: post.id, persona: Self.directID, text: text, caption: "",
                             provider: .gemini, refused: false, cached: false,
                             seconds: Date().timeIntervalSince(started),
                             analysisModel: options.model.title, analysisPersona: options.persona.title)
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
