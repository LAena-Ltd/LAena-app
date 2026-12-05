import Foundation

/// 연결된 Mac 한 대와 통신합니다.
struct HostClient: Hashable, Sendable {
    let baseURL: URL
    let name: String
    /// 폴더를 하나만 공유하던 때의 공유 폴더 이름. 그때 가져온 사진도 '가져옴'으로 보이게 함
    var legacyRoot: String? = nil

    /// 예전(폴더 하나 공유) 경로: 맨 앞의 공유 폴더 이름을 뗀 것
    func legacyPath(_ path: String) -> String? {
        guard let legacyRoot, path.hasPrefix(legacyRoot + "/") else { return nil }
        return String(path.dropFirst(legacyRoot.count + 1))
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 600
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: URL

    func listURL(_ path: String) -> URL { url("list", path) }
    func thumbURL(_ path: String, size: Int) -> URL { url("thumb", path, size: size) }
    func previewURL(_ path: String, size: Int = 2732) -> URL { url("preview", path, size: size) }
    func metaURL(_ path: String) -> URL { url("meta", path) }
    func fileURL(_ path: String) -> URL { url("file", path) }

    private func url(_ endpoint: String, _ path: String, size: Int? = nil) -> URL {
        var url = baseURL.appending(path: "\(endpoint)/\(PathToken.encode(path))")
        if let size { url.append(queryItems: [URLQueryItem(name: "s", value: String(size))]) }
        return url
    }

    // MARK: 요청

    func info() async throws -> TigerHostInfo {
        try await decode(baseURL.appending(path: "info"))
    }

    func list(_ path: String) async throws -> FolderListing {
        try await decode(listURL(path))
    }

    func meta(_ path: String) async throws -> PhotoMeta {
        try await decode(metaURL(path))
    }

    func data(from url: URL) async throws -> Data {
        let (data, response) = try await Self.session.data(from: url)
        try Self.check(response)
        return data
    }

    /// 원본을 `directory`에 내려받고 최종 파일 URL을 돌려줍니다. 같은 이름이 있으면 " 2"를 붙입니다.
    func downloadOriginal(_ photo: PhotoEntry, into directory: URL) async throws -> URL {
        let (temp, response) = try await Self.session.download(from: fileURL(photo.path))
        try Self.check(response)
        let destination = FileManager.default.uniqueURL(in: directory, fileName: photo.name)
        try FileManager.default.moveItem(at: temp, to: destination)
        return destination
    }

    /// 원본 해상도 JPEG로 변환된 버전을 받습니다 (사진 앱이 RAW를 못 받을 때 사용).
    func downloadRenderedJPEG(_ photo: PhotoEntry, into directory: URL) async throws -> URL {
        let data = try await data(from: previewURL(photo.path, size: 0))
        let name = ((photo.name as NSString).deletingPathExtension) + ".jpg"
        let destination = FileManager.default.uniqueURL(in: directory, fileName: name)
        try data.write(to: destination)
        return destination
    }

    private func decode<T: Decodable>(_ url: URL) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(from: url))
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw URLError(http.statusCode == 404 ? .fileDoesNotExist : .badServerResponse)
        }
    }
}

extension FileManager {
    func uniqueURL(in directory: URL, fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(fileName)
        var index = 2
        while fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }
}
