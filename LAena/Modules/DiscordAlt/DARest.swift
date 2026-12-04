import Foundation

enum DAError: LocalizedError {
    case unauthorized
    case http(Int, String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized: "로그인이 만료됐습니다. 다시 로그인해 주세요."
        case .http(let code, let message): message.map { "\($0) (\(code))" } ?? "요청 실패 (\(code))"
        case .badResponse: "응답을 읽을 수 없습니다."
        }
    }
}

/// Discord REST API (v9: 웹 클라이언트가 쓰는 버전)
struct DARest {
    let session: DASession
    static let base = "https://discord.com/api/v9"

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try decode(try await send("GET", path, query: query))
    }

    func post<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        try decode(try await send("POST", path, body: body))
    }

    /// 파일과 함께 보내기 (multipart/form-data: payload_json + files[n])
    func postMultipart<T: Decodable>(_ path: String, payload: [String: Any], files: [DAUpload]) async throws -> T {
        let boundary = "LAena-\(UUID().uuidString)"
        var body = Data()
        func append(_ s: String) { body.append(Data(s.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"payload_json\"\r\n")
        append("Content-Type: application/json\r\n\r\n")
        body.append(try JSONSerialization.data(withJSONObject: payload))
        append("\r\n")

        for (i, file) in files.enumerated() {
            let name = file.filename.replacingOccurrences(of: "\"", with: "")
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"files[\(i)]\"; filename=\"\(name)\"\r\n")
            append("Content-Type: \(file.mimeType)\r\n\r\n")
            body.append(file.data)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")

        return try decode(try await send("POST", path, rawBody: body,
                                         contentType: "multipart/form-data; boundary=\(boundary)"))
    }

    /// 아무 메서드로 JSON을 보내고 JSON을 받음 (PATCH 등)
    func json<T: Decodable>(_ method: String, _ path: String, body: [String: Any]) async throws -> T {
        try decode(try await send(method, path, body: body))
    }

    /// 본문이 없는 응답 (204)
    func call(_ method: String, _ path: String, body: [String: Any]? = nil) async throws {
        _ = try await send(method, path, body: body)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try DAJSON.decoder.decode(T.self, from: data) } catch { throw DAError.badResponse }
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
                      rawBody: Data? = nil, contentType: String? = nil) async throws -> Data {
        var comps = URLComponents(string: Self.base + path)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(session.token, forHTTPHeaderField: "Authorization")
        req.setValue(session.userAgent, forHTTPHeaderField: "User-Agent")
        if let props = session.superProperties { req.setValue(props, forHTTPHeaderField: "X-Super-Properties") }
        req.setValue("ko", forHTTPHeaderField: "X-Discord-Locale")
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Discord-Timezone")
        req.setValue("https://discord.com", forHTTPHeaderField: "Origin")
        req.setValue("https://discord.com/channels/@me", forHTTPHeaderField: "Referer")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let rawBody {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
            req.httpBody = rawBody
            req.timeoutInterval = 300
        }

        // 429(요청 과다)는 서버가 알려 준 시간만큼 기다렸다 다시 시도. 이걸 어기면 계정이 의심받기 쉬움
        for _ in 0..<3 {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw DAError.badResponse }
            switch http.statusCode {
            case 200..<300:
                return data
            case 401:
                throw DAError.unauthorized
            case 429:
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let wait = (obj?["retry_after"] as? Double) ?? 2
                try await Task.sleep(for: .seconds(min(wait, 30) + 0.25))
            default:
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                throw DAError.http(http.statusCode, obj?["message"] as? String)
            }
        }
        throw DAError.http(429, "요청이 너무 많습니다. 잠시 뒤 다시 시도해 주세요.")
    }
}
