import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 이미지 분석 HTTP 경로 (CaptionProtocol). iPad가 URL을 주면 Mac이 이미지를 받아와 모델에 넘깁니다.
final class CaptionServer: @unchecked Sendable {
    let engine: CaptionEngine
    let store: CaptionStore
    let persona: PersonaEngine
    let book: PersonaBook
    let serviceName: String
    private let http = HTTPServer()

    var onStateChange: (@Sendable (HTTPServer.State) -> Void)? {
        get { http.onStateChange }
        set { http.onStateChange = newValue }
    }
    var onConnection: (@Sendable (String) -> Void)? {
        get { http.onConnection }
        set { http.onConnection = newValue }
    }
    /// 분석 하나가 끝날 때 (저장된 결과로 답한 경우 포함)
    var onResult: (@Sendable (CaptionResult) -> Void)?
    var onPersonaResult: (@Sendable (PersonaResult) -> Void)?

    init(engine: CaptionEngine, store: CaptionStore, persona: PersonaEngine, book: PersonaBook, serviceName: String) {
        self.engine = engine
        self.store = store
        self.persona = persona
        self.book = book
        self.serviceName = serviceName
        // 밖에서 iPad로 갤러리를 볼 때도 쓰도록 Tailscale 주소도 받음
        http.acceptsTailscale = true
        http.handler = { [unowned self] request in
            self.route(request)
        }
    }

    func start() {
        http.start(serviceName: serviceName, serviceType: CaptionProtocol.serviceType, preferredPort: CaptionProtocol.defaultPort)
    }

    func stop() {
        http.stop()
    }

    // MARK: - 경로

    private func route(_ request: HTTPRequest) -> HTTPResponse {
        switch request.path {
        case "/", "/info":
            return .json(CaptionHostInfo(
                name: serviceName,
                version: CaptionProtocol.version,
                model: CaptionEngine.modelName,
                state: engine.pauseReason != nil ? "paused" : (engine.isLoaded ? "ready" : "unloaded"),
                modes: CaptionMode.allCases))
        case "/caption":
            return caption(request)
        case "/persona":
            return personaComment(request)
        case "/personas":
            return .json(book.all.map { PersonaInfo(id: $0.id, name: $0.name) })
        default:
            return .notFound
        }
    }

    private func caption(_ request: HTTPRequest) -> HTTPResponse {
        guard let raw = request.query["url"], let url = URL(string: raw), Self.isAllowed(url) else {
            return error("허용되지 않은 이미지 주소입니다", status: 403)
        }
        if CaptionProtocol.hasBlockedTag(request.query["tags"] ?? "") {
            return error("다루지 않는 태그가 있습니다", status: 403)
        }
        let mode = CaptionMode(rawValue: request.query["mode"] ?? "") ?? .short
        let key = Self.key(request, url)

        if request.query["cacheOnly"] == "1", store.get(key: key, mode: mode) == nil {
            return error("저장된 결과 없음", status: 404)
        }
        do {
            let result = try captionResult(url: url, key: key, mode: mode)
            onResult?(result)
            return .json(result)
        } catch {
            return failure(error)
        }
    }

    /// 저장된 캡션이 있으면 그것, 없으면 이미지를 받아 모델로 만듦
    private func captionResult(url: URL, key: String, mode: CaptionMode) throws -> CaptionResult {
        if let saved = store.get(key: key, mode: mode) {
            return CaptionResult(key: key, mode: mode, text: saved.text, model: saved.model, cached: true, seconds: saved.seconds)
        }
        let started = Date()
        let jpeg: Data
        do {
            jpeg = try Self.fetchImage(url)
        } catch {
            throw FetchFailure(message: error.localizedDescription)
        }
        let text = try engine.caption(jpeg: jpeg, mode: mode)
        let seconds = Date().timeIntervalSince(started)
        store.put(key: key, mode: mode, entry: .init(text: text, model: CaptionEngine.modelName, seconds: seconds))
        return CaptionResult(key: key, mode: mode, text: text, model: CaptionEngine.modelName, cached: false, seconds: seconds)
    }

    // MARK: - 페르소나

    private func personaComment(_ request: HTTPRequest) -> HTTPResponse {
        guard let raw = request.query["url"], let url = URL(string: raw), Self.isAllowed(url) else {
            return error("허용되지 않은 이미지 주소입니다", status: 403)
        }
        if CaptionProtocol.hasBlockedTag(request.query["tags"] ?? "") {
            return error("다루지 않는 태그가 있습니다", status: 403)
        }
        guard let persona = book.find(request.query["persona"]) else {
            return error("페르소나가 없습니다", status: 404)
        }
        let rating = ContentRating(booru: request.query["rating"] ?? "q")
        let key = Self.key(request, url)
        let kind = "persona:\(persona.id):\(persona.fingerprint)"

        if let saved = store.get(key: key, kind: kind),
           var result = try? JSONDecoder().decode(PersonaResult.self, from: Data(saved.text.utf8)) {
            result.cached = true
            onPersonaResult?(result)
            return .json(result)
        }
        if request.query["cacheOnly"] == "1" {
            return error("저장된 결과 없음", status: 404)
        }

        let started = Date()
        do {
            // 노골적인 그림은 짧은 캡션만 넘겨서 입력 수위부터 낮춤
            let caption = try captionResult(url: url, key: key, mode: rating == .explicit ? .short : .long)
            var result = PersonaResult(key: key, persona: persona.id, text: caption.text, caption: caption.text,
                                       provider: nil, refused: true, cached: false, seconds: 0)
            switch self.persona.rewrite(caption: caption.text, rating: rating, persona: persona) {
            case .text(let text, let provider):
                result.text = text
                result.provider = provider
                result.refused = false
            case .refused(let reason):
                NSLog("LAena Host: 페르소나 거부/실패 — \(reason)")
            }
            result.seconds = Date().timeIntervalSince(started)
            // 거부된 결과는 저장하지 않음 (키를 넣거나 말투를 바꾸면 다시 시도)
            if !result.refused, let json = try? JSONEncoder().encode(result), let text = String(data: json, encoding: .utf8) {
                store.put(key: key, kind: kind, entry: .init(text: text, model: result.provider?.rawValue ?? "", seconds: result.seconds))
            }
            onPersonaResult?(result)
            return .json(result)
        } catch {
            return failure(error)
        }
    }

    // MARK: - 공통

    private struct FetchFailure: Error { let message: String }

    private static func key(_ request: HTTPRequest, _ url: URL) -> String {
        request.query["key"].flatMap { $0.isEmpty ? nil : $0 } ?? url.absoluteString
    }

    private func failure(_ error: Error) -> HTTPResponse {
        switch error {
        case CaptionEngine.Failure.paused(let reason):
            return self.error(reason, status: 503, retryAfter: 60)
        case let fetch as FetchFailure:
            return self.error("이미지를 받지 못했습니다: \(fetch.message)", status: 502)
        default:
            return self.error(error.localizedDescription, status: 500)
        }
    }

    private func error(_ message: String, status: Int, retryAfter: Int? = nil) -> HTTPResponse {
        var response = HTTPResponse.json(CaptionError(error: message, retryAfter: retryAfter))
        response.status = status
        if let retryAfter { response.headers["Retry-After"] = String(retryAfter) }
        return response
    }

    // MARK: - 이미지 받기

    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme == "https" || url.scheme == "http", let host = url.host?.lowercased() else { return false }
        return CaptionProtocol.allowedImageHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// 사이트별 Referer (핫링크 차단 우회)
    private static func referer(for host: String) -> String {
        let root = CaptionProtocol.allowedImageHosts.first { host == $0 || host.hasSuffix("." + $0) } ?? host
        switch root {
        case "donmai.us": return "https://danbooru.donmai.us/"
        default: return "https://\(root)/"
        }
    }

    private static let maxDownload = 40 * 1024 * 1024

    /// 이미지를 받아서 긴 변 1024px JPEG로 줄입니다 (모델은 어차피 384px로 줄여 봄 → 전송·디코딩만 가볍게)
    static func fetchImage(_ url: URL) throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue(referer(for: url.host?.lowercased() ?? ""), forHTTPHeaderField: "Referer")

        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error {
                result = .failure(error)
            } else if status != 200 {
                result = .failure(NSError(domain: "Caption", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"]))
            } else if let data, data.count <= maxDownload {
                result = .success(data)
            } else {
                result = .failure(URLError(.dataLengthExceedsMaximum))
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        let data = try result.get()

        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary)
        else {
            throw NSError(domain: "Caption", code: 0, userInfo: [NSLocalizedDescriptionKey: "이미지 형식을 읽지 못했습니다"])
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw URLError(.cannotDecodeContentData)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw URLError(.cannotDecodeContentData) }
        return output as Data
    }
}
