import Foundation
import ImageIO
import UniformTypeIdentifiers

/// iPad에서 Gemini에 그림을 직접 보내 한국어 설명을 받습니다.
enum GalleryDirectAnalysis {
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    enum Model: String, CaseIterable, Sendable {
        case hydrogen = "gemini-4-hydrogen"
        case neon = "gemini-4-neon"
        case carbon = "gemini-4-carbon"
        case flash = "gemini-3.8-flash"
        case flashLite = "gemini-3.5-flash-lite"
        case latestFlash = "gemini-flash-latest"

        var title: String {
            switch self {
            case .hydrogen: "Gemini 4 Hydrogen"
            case .neon: "Gemini 4 Neon"
            case .carbon: "Gemini 4 Carbon"
            case .flash: "Gemini 3.8 Flash"
            case .flashLite: "Gemini 3.5 Flash-Lite"
            case .latestFlash: "Gemini Flash (자동 최신)"
            }
        }

        var pickerTitle: String {
            self == .neon || self == .carbon ? "\(title) · 유료 요금제 전용" : title
        }
    }

    /// 말투와 역할. 기본 셋은 고칠 수 없고, 직접 만든 것은 여러 개 저장해 두고 돌려 씁니다.
    struct Persona: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var name: String
        var instruction: String

        static let neutral = Persona(id: "neutral", name: "기본 설명", instruction: "")
        static let curator = Persona(id: "curator", name: "전시 큐레이터",
                                     instruction: "전시 큐레이터처럼 작품의 분위기와 시선이 머무는 부분을 감상하는 말투로 설명해 주세요.")
        static let artTeacher = Persona(id: "artTeacher", name: "미술 선생님",
                                        instruction: "미술 선생님처럼 구도, 색 대비, 표현 기법을 쉬운 표현으로 짚어 주세요.")
        static let builtIns = [neutral, curator, artTeacher]

        var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }

        /// 새로 만드는 빈 페르소나
        static func new(name: String = "", instruction: String = "") -> Persona {
            Persona(id: UUID().uuidString, name: name, instruction: instruction)
        }
    }

    struct Options: Equatable, Sendable {
        var model: Model
        var persona: Persona

        var personaInstruction: String {
            persona.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 처음 분석할 때의 질문. 대화를 이어 갈 때도 첫 차례로 그림과 함께 다시 보냄
    static let analysisPrompt = "그림에 보이는 대상, 구도, 색감과 분위기를 설명해 주세요."

    /// 대화의 한 차례 (그림과 첫 질문 뒤에 이어 붙음)
    struct Turn: Sendable {
        enum Role: String, Sendable { case user, model }
        var role: Role
        var text: String
        /// Gemini가 답에 붙여 준 생각 서명. 다음 요청에 그대로 돌려줌
        var signature: String?
    }

    struct Reply: Sendable {
        var text: String
        var signature: String?
    }

    static func analyze(_ post: GalleryPost, localImage: URL?, key: String, options: Options) async throws -> String {
        let image = try await imageData(post, localImage: localImage)
        try Task.checkCancellation()
        let request = try makeRequest(image: image, key: key, options: options)
        let (data, response) = try await session.data(for: request)
        return try readResponse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// 분석 뒤 이어지는 대화. `history`는 첫 분석 답부터 마지막 질문까지 (user·model이 번갈아, 마지막은 user)
    static func chat(_ post: GalleryPost, localImage: URL?, history: [Turn], key: String,
                     options: Options) async throws -> Reply {
        guard history.last?.role == .user else { throw Failure.empty }
        let image = try await imageData(post, localImage: localImage)
        try Task.checkCancellation()
        let request = try makeRequest(image: image, history: history, key: key, options: options)
        let (data, response) = try await session.data(for: request)
        return try readReply(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: 스트리밍 (답을 받는 대로 조금씩 보여 줌)

    /// 받은 데까지의 답 전체를 넘겨 받는 곳 (메인 스레드)
    typealias Partial = @MainActor @Sendable (String) -> Void

    /// 분석을 스트리밍으로. 끝나면 전체 답
    static func streamAnalyze(_ post: GalleryPost, localImage: URL?, key: String, options: Options,
                              onText: @escaping Partial) async throws -> Reply {
        guard !GalleryContentGuard.isBlocked(post) else { throw Failure.blocked }
        let image = try await imageData(post, localImage: localImage)
        try Task.checkCancellation()
        return try await stream(try makeRequest(image: image, key: key, options: options, stream: true), onText: onText)
    }

    /// 이어지는 대화를 스트리밍으로
    static func streamChat(_ post: GalleryPost, localImage: URL?, history: [Turn], key: String,
                           options: Options, onText: @escaping Partial) async throws -> Reply {
        guard !GalleryContentGuard.isBlocked(post) else { throw Failure.blocked }
        guard history.last?.role == .user else { throw Failure.empty }
        let image = try await imageData(post, localImage: localImage)
        try Task.checkCancellation()
        let request = try makeRequest(image: image, history: history, key: key, options: options, stream: true)
        return try await stream(request, onText: onText)
    }

    /// `streamGenerateContent?alt=sse`: 한 줄에 `data: {응답 조각}`이 하나씩 옴
    private static func stream(_ request: URLRequest, onText: @escaping Partial) async throws -> Reply {
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            // 오류는 보통 JSON 한 덩어리로 옴 → 다 읽어서 기존 해석에 맡김
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > 256 * 1024 { break }
            }
            _ = try readReply(body, status: status)
            throw Failure.server(status)
        }
        var text = ""
        var signature: String?
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let chunk = try? JSONDecoder().decode(Response.self, from: Data(payload.utf8)) else { continue }
            if chunk.promptFeedback?.blockReason != nil { throw Failure.refused }
            let candidate = chunk.candidates?.first
            if refusalReasons.contains(candidate?.finishReason ?? "") { throw Failure.refused }
            var changed = false
            for part in candidate?.content?.parts ?? [] where part.thought != true {
                if let piece = part.text, !piece.isEmpty {
                    text += piece
                    changed = true
                }
                if let mark = part.thoughtSignature { signature = mark }
            }
            if changed {
                let soFar = text
                await onText(soFar)
            }
        }
        try Task.checkCancellation()
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw Failure.empty }
        return Reply(text: answer, signature: signature)
    }

    private static let refusalReasons: Set<String> = [
        "SAFETY", "IMAGE_SAFETY", "PROHIBITED_CONTENT", "IMAGE_PROHIBITED_CONTENT", "BLOCKLIST",
    ]

    /// 분석함에 있으면 그 파일, 내 사진이면 이 iPad의 파일, 아니면 사이트의 큰 미리보기
    private static func imageData(_ post: GalleryPost, localImage: URL?) async throws -> Data {
        if let localImage, FileManager.default.fileExists(atPath: localImage.path) {
            return try jpeg(at: localImage)
        }
        if let mine = GalleryMine.fileURL(for: post.sampleURL) {
            return try jpeg(at: mine)
        }
        let (file, response) = try await BooruClient.session.download(from: post.sampleURL)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure.image
        }
        return try jpeg(at: file)
    }

    /// 미리보기에서 방향을 보정한 JPEG를 만들어 크기를 제한하고 원본 메타데이터를 제외합니다.
    static func jpeg(at url: URL) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = CFDataCreateMutable(nil, 0),
              let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.image }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw Failure.image }
        return data as Data
    }

    /// Gemini 주소. 테스트에서만 바꿈
    nonisolated(unsafe) static var baseURL = URL(string: "https://generativelanguage.googleapis.com")!

    /// 첫 분석 답과 최근 대화를 유지하고, 보낼 대화 길이를 제한합니다.
    private static func recentHistory(_ history: [Turn]) -> [Turn] {
        let maxTurns = 41
        guard history.count > maxTurns, let opening = history.first else { return history }
        // 첫 답 다음에는 질문부터 이어집니다.
        let tail = history.suffix(maxTurns - 1).drop(while: { $0.role == .model })
        return [opening] + tail
    }

    static func makeRequest(image: Data, history: [Turn] = [], key: String, options: Options,
                            stream: Bool = false) throws -> URLRequest {
        var endpoint = baseURL.appending(path: "v1beta/models/\(options.model.rawValue):\(stream ? "streamGenerateContent" : "generateContent")")
        if stream { endpoint.append(queryItems: [URLQueryItem(name: "alt", value: "sse")]) }
        // 첫 차례: 그림과 분석 요청. 대화를 이어 갈 때도 매번 맨 앞에 다시 보냄 (Gemini는 지난 요청을 기억하지 않음)
        var contents: [[String: Any]] = [[
            "role": "user",
            "parts": [
                ["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]],
                ["text": analysisPrompt],
            ],
        ]]
        for turn in recentHistory(history) {
            var part: [String: Any] = ["text": turn.text]
            if let signature = turn.signature { part["thoughtSignature"] = signature }
            contents.append(["role": turn.role.rawValue, "parts": [part]])
        }
        let guide = #"""
            자연스러운 한국어로 설명하고 확실하지 않은 내용은 추측하지 마세요.
            핵심은 **굵게**, 목록과 제목은 Markdown으로 작성하세요.
            수식이 필요한 경우 문장 안은 \(...\), 독립된 수식은 \[...\] LaTeX로 표기하세요.
            """#
        let conversation = history.isEmpty ? "" : """
            지금은 이 그림을 두고 사용자와 이어서 대화하는 중입니다. 앞선 대화를 기억하고 그 흐름에 맞게 답하세요.
            그림 전체를 처음부터 다시 설명하지 말고, 마지막 질문에 답하세요. 그림에서 확인할 수 없는 것은 모른다고 말하세요.
            """
        let instruction = [guide, conversation, options.personaInstruction].filter { !$0.isEmpty }.joined(separator: "\n\n")
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "systemInstruction": ["parts": [["text": instruction]]],
            "contents": contents,
        ])
        return request
    }

    static func readResponse(_ data: Data, status: Int) throws -> String {
        try readReply(data, status: status).text
    }

    static func readReply(_ data: Data, status: Int) throws -> Reply {
        let response = try? JSONDecoder().decode(Response.self, from: data)
        switch status {
        case 200: break
        case 401, 403: throw Failure.invalidKey
        case 400 where response?.error?.details?.contains(where: { $0.reason == "API_KEY_INVALID" }) == true:
            throw Failure.invalidKey
        case 404: throw Failure.unavailableModel
        case 429: throw Failure.quota
        default: throw Failure.server(status)
        }
        let candidate = response?.candidates?.first
        if response?.promptFeedback?.blockReason != nil ||
            ["SAFETY", "IMAGE_SAFETY", "PROHIBITED_CONTENT", "IMAGE_PROHIBITED_CONTENT", "BLOCKLIST"]
            .contains(candidate?.finishReason ?? "") {
            throw Failure.refused
        }
        let answer = candidate?.content?.parts?.filter { $0.thought != true } ?? []
        let text = answer.compactMap(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return Reply(text: text, signature: answer.compactMap(\.thoughtSignature).last)
    }

    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable {
                    var text: String?
                    var thought: Bool?
                    var thoughtSignature: String?
                }
                var parts: [Part]?
            }
            var content: Content?
            var finishReason: String?
        }
        struct Feedback: Decodable { var blockReason: String? }
        struct Problem: Decodable {
            struct Detail: Decodable { var reason: String? }
            var details: [Detail]?
        }
        var candidates: [Candidate]?
        var promptFeedback: Feedback?
        var error: Problem?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    enum Failure: LocalizedError {
        case noKey, invalidKey, unavailableModel, image, quota, refused, empty, blocked
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .noKey: "갤러리 설정 › API 직접 분석에 Gemini API 키를 저장해 주세요."
            case .invalidKey: "Gemini API 키가 잘못됐거나 이 모델을 사용할 권한이 없습니다."
            case .unavailableModel: "선택한 Gemini 모델을 사용할 수 없습니다. 갤러리 설정에서 다른 모델을 선택해 주세요."
            case .image: "분석할 그림을 열지 못했습니다."
            case .quota: "Gemini API 요청 한도에 도달했습니다. 잠시 뒤 다시 시도하거나 API 할당량을 확인하세요."
            case .refused: "Gemini가 이 이미지에 대한 분석을 반환하지 않았습니다."
            case .empty: "Gemini 응답에 설명이 없습니다."
            case .blocked: "미성년 묘사 태그가 있는 그림이라 Gemini로 보내지 않았습니다."
            case .server(let status): "Gemini API 요청에 실패했습니다. (\(status))"
            }
        }
    }
}
