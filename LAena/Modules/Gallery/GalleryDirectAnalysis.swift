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
            self == .neon || self == .carbon ? "\(title) · 유료" : title
        }
    }

    enum Persona: String, CaseIterable, Sendable {
        case neutral, curator, artTeacher, custom

        var title: String {
            switch self {
            case .neutral: "기본 설명"
            case .curator: "전시 큐레이터"
            case .artTeacher: "미술 선생님"
            case .custom: "직접 입력"
            }
        }

        var instruction: String {
            switch self {
            case .neutral, .custom: ""
            case .curator: "전시 큐레이터처럼 작품의 분위기와 시선이 머무는 부분을 감상하는 말투로 설명해 주세요."
            case .artTeacher: "미술 선생님처럼 구도, 색 대비, 표현 기법을 쉬운 표현으로 짚어 주세요."
            }
        }
    }

    struct Options: Equatable, Sendable {
        var model: Model
        var persona: Persona
        var customPersona: String

        var personaInstruction: String {
            persona == .custom ? customPersona.trimmingCharacters(in: .whitespacesAndNewlines) : persona.instruction
        }
    }

    static func analyze(_ post: GalleryPost, localImage: URL?, key: String, options: Options) async throws -> String {
        let image: Data
        if let localImage, FileManager.default.fileExists(atPath: localImage.path) {
            image = try jpeg(at: localImage)
        } else {
            let (file, response) = try await BooruClient.session.download(from: post.sampleURL)
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure.image
            }
            image = try jpeg(at: file)
        }
        try Task.checkCancellation()
        let request = try makeRequest(image: image, key: key, options: options)
        let (data, response) = try await session.data(for: request)
        return try readResponse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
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

    static func makeRequest(image: Data, key: String, options: Options) throws -> URLRequest {
        let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(options.model.rawValue):generateContent")!
        let parts: [[String: Any]] = [
            ["inlineData": ["mimeType": "image/jpeg", "data": image.base64EncodedString()]],
            ["text": "그림에 보이는 대상, 구도, 색감과 분위기를 설명해 주세요."],
        ]
        let guide = #"""
            자연스러운 한국어로 설명하고 확실하지 않은 내용은 추측하지 마세요.
            핵심은 **굵게**, 목록과 제목은 Markdown으로 작성하세요.
            수식이 필요한 경우 문장 안은 \(...\), 독립된 수식은 \[...\] LaTeX로 표기하세요.
            """#
        let instruction = [guide, options.personaInstruction].filter { !$0.isEmpty }.joined(separator: "\n\n")
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "systemInstruction": ["parts": [["text": instruction]]],
            "contents": [["parts": parts]],
        ])
        return request
    }

    static func readResponse(_ data: Data, status: Int) throws -> String {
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
        let text = candidate?.content?.parts?.compactMap { $0.thought == true ? nil : $0.text }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { throw Failure.empty }
        return text
    }

    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable {
                    var text: String?
                    var thought: Bool?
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
        case noKey, invalidKey, unavailableModel, image, quota, refused, empty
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
            case .server(let status): "Gemini API 요청에 실패했습니다. (\(status))"
            }
        }
    }
}
