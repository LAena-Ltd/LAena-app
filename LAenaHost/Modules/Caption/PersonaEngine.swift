import Foundation
import Security

/// 페르소나 한 명: 이름 + 말투 설명. 사용자가 창에서 편집합니다.
struct Persona: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    /// 말투·성격 설명 (한국어로 자유롭게)
    var style: String
    /// nil이면 등급에 따라 자동 (s → Gemini, q·e → Grok)
    var provider: PersonaProvider?

    static let defaults: [Persona] = [
        Persona(
            id: "curator",
            name: "큐레이터",
            style: "차분하고 우아한 미술관 큐레이터. 존댓말로, 그림의 분위기·색감·구도를 감상하듯 짚어 줍니다.",
            provider: nil),
    ]

    /// 저장 열쇠에 넣는 지문 (말투를 고치면 예전 결과를 쓰지 않도록)
    var fingerprint: String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (name + "\u{1F}" + style + "\u{1F}" + (provider?.rawValue ?? "auto")).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return String(hash, radix: 36)
    }
}

/// 영어 캡션을 페르소나 말투의 한국어로 다듬습니다 (Gemini · Grok).
final class PersonaEngine: @unchecked Sendable {
    struct Config: Sendable {
        var geminiModel: String
        /// 비우면 키의 모델 목록에서 빠른 모델을 자동으로 고름
        var grokModel: String
    }

    enum Outcome {
        case text(String, PersonaProvider)
        /// 모든 AI가 거부하거나 실패 (마지막 이유)
        case refused(String)
    }

    private let lock = NSLock()
    private var config: Config
    private var resolvedGrokModel: String?

    init(config: Config) {
        self.config = config
    }

    func update(config newValue: Config) {
        lock.lock()
        if newValue.grokModel != config.grokModel { resolvedGrokModel = nil }
        config = newValue
        lock.unlock()
    }

    // MARK: - 다듬기

    /// 오래 걸리는 동기 호출 (백그라운드 스레드에서만)
    func rewrite(caption: String, rating: ContentRating, persona: Persona) -> Outcome {
        let primary = persona.provider ?? (rating == .safe ? .gemini : .grok)
        let order = [primary] + PersonaProvider.allCases.filter { $0 != primary }
        var lastReason = "API 키가 없습니다"
        for provider in order where KeyStore.has(provider) {
            do {
                let text = try call(provider, system: Self.systemPrompt(persona), user: Self.userPrompt(caption, rating: rating))
                return .text(text, provider)
            } catch {
                // 거부 → 다른 AI로 한 번 (같은 AI에 다시 묻거나 우회하지 않음)
                lastReason = "\(provider.title): \(error.localizedDescription)"
            }
        }
        return .refused(lastReason)
    }

    /// 연결 확인: 짧은 문장 하나를 보내 봄
    func test(_ provider: PersonaProvider) -> Result<String, Error> {
        Result {
            let model = try model(for: provider)
            let reply = try call(provider, system: "한국어로 아주 짧게 답하세요.", user: "인사 한 마디만 해 주세요.")
            return "\(model) · \(reply.prefix(40))"
        }
    }

    private static func systemPrompt(_ persona: Persona) -> String {
        """
        당신은 '\(persona.name)'입니다. \(persona.style)
        사용자가 일러스트에 대한 영어 설명을 주면, 이 인물의 말투로 그림을 감상하는 한국어 코멘트를 2~4문장으로 씁니다.
        규칙:
        - 분위기, 색감, 의상, 포즈, 인상 위주로 씁니다. 노골적인 성행위나 신체 부위 묘사는 하지 않습니다 (15세 관람가 수준).
        - 설명에 없는 내용을 지어내지 않습니다. 캐릭터 이름을 추측하지 않습니다.
        - 코멘트만 출력합니다. 머리말, 따옴표, 이모지 없이.
        """
    }

    private static func userPrompt(_ caption: String, rating: ContentRating) -> String {
        "[등급: \(rating.rawValue)]\n\(caption)"
    }

    // MARK: - API

    private func call(_ provider: PersonaProvider, system: String, user: String) throws -> String {
        guard let key = KeyStore.get(provider) else { throw PersonaError.noKey }
        switch provider {
        case .gemini: return try gemini(key: key, model: try model(for: .gemini), system: system, user: user)
        case .grok: return try grok(key: key, model: try model(for: .grok), system: system, user: user)
        }
    }

    private func model(for provider: PersonaProvider) throws -> String {
        lock.lock()
        let config = self.config
        let resolved = resolvedGrokModel
        lock.unlock()
        switch provider {
        case .gemini:
            return config.geminiModel.isEmpty ? "gemini-flash-latest" : config.geminiModel
        case .grok:
            if !config.grokModel.isEmpty { return config.grokModel }
            if let resolved { return resolved }
            let picked = try pickGrokModel()
            lock.lock()
            resolvedGrokModel = picked
            lock.unlock()
            return picked
        }
    }

    /// 키로 쓸 수 있는 모델 중 빠르고 싼 것: fast + non-reasoning > fast > 아무 grok
    private func pickGrokModel() throws -> String {
        guard let key = KeyStore.get(.grok) else { throw PersonaError.noKey }
        var request = URLRequest(url: URL(string: "https://api.x.ai/v1/models")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let (data, status) = try HTTP.send(request)
        guard status == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]]
        else { throw PersonaError.http(status, HTTP.snippet(data)) }
        let ids = list.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("grok") && !$0.contains("image") && !$0.contains("imagine") && !$0.contains("vision") }
        let ranked = ids.sorted { a, b in
            func score(_ id: String) -> Int {
                (id.contains("fast") ? 2 : 0) + (id.contains("non-reasoning") ? 1 : 0)
            }
            return score(a) != score(b) ? score(a) > score(b) : a > b   // 같은 점수면 버전이 높은 쪽
        }
        guard let best = ranked.first else { throw PersonaError.http(status, "쓸 수 있는 Grok 모델이 없습니다") }
        return best
    }

    private func gemini(key: String, model: String, system: String, user: String) throws -> String {
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 60
        // 최신 모델은 temperature 등 샘플링 옵션을 받지 않으므로 넣지 않음
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": user]]]],
            "safetySettings": [
                ["category": "HARM_CATEGORY_SEXUALLY_EXPLICIT", "threshold": "BLOCK_NONE"],
                ["category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_ONLY_HIGH"],
                ["category": "HARM_CATEGORY_HATE_SPEECH", "threshold": "BLOCK_ONLY_HIGH"],
                ["category": "HARM_CATEGORY_DANGEROUS_CONTENT", "threshold": "BLOCK_ONLY_HIGH"],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try HTTP.send(request)
        guard status == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PersonaError.http(status, HTTP.snippet(data))
        }
        if let feedback = json["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            throw PersonaError.refused("차단됨 (\(reason))")
        }
        let candidate = (json["candidates"] as? [[String: Any]])?.first
        let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            throw PersonaError.refused("빈 답 (\(candidate?["finishReason"] as? String ?? "이유 없음"))")
        }
        return text
    }

    private func grok(key: String, model: String, system: String, user: String) throws -> String {
        var request = URLRequest(url: URL(string: "https://api.x.ai/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "max_tokens": 400,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, status) = try HTTP.send(request)
        guard status == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any]
        else { throw PersonaError.http(status, HTTP.snippet(data)) }
        if let refusal = message["refusal"] as? String, !refusal.isEmpty {
            throw PersonaError.refused(refusal)
        }
        let text = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            throw PersonaError.refused("빈 답 (\(choice["finish_reason"] as? String ?? "이유 없음"))")
        }
        return text
    }
}

enum PersonaError: LocalizedError {
    case noKey
    case refused(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .noKey: "API 키가 없습니다"
        case .refused(let reason): "거부: \(reason)"
        case .http(let status, let detail): "HTTP \(status) \(detail)"
        }
    }
}

enum HTTP {
    /// 동기 요청 (백그라운드 스레드에서만)
    static func send(_ request: URLRequest) throws -> (Data, Int) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<(Data, Int), Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result = .failure(error)
            } else {
                result = .success((data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return try result.get()
    }

    static func snippet(_ data: Data) -> String {
        guard let text = String(data: data.prefix(300), encoding: .utf8) else { return "" }
        // 오류 JSON이면 message만
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = json["error"] as? String { return message }
        }
        return text
    }
}

/// API 키는 키체인에 저장 (UserDefaults·파일에 남기지 않음)
enum KeyStore {
    private static let service = "LAena Host AI"

    static func get(_ provider: PersonaProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static func has(_ provider: PersonaProvider) -> Bool { get(provider) != nil }

    static func set(_ key: String?, for provider: PersonaProvider) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// 페르소나 목록 (창에서 편집, HTTP 스레드에서 읽음)
final class PersonaBook: @unchecked Sendable {
    private let lock = NSLock()
    private var personas: [Persona]

    init(_ personas: [Persona]) {
        self.personas = personas
    }

    var all: [Persona] {
        lock.lock()
        defer { lock.unlock() }
        return personas
    }

    func replace(_ newValue: [Persona]) {
        lock.lock()
        personas = newValue
        lock.unlock()
    }

    /// id가 없거나 못 찾으면 첫 번째
    func find(_ id: String?) -> Persona? {
        let list = all
        return list.first { $0.id == id } ?? list.first
    }
}
