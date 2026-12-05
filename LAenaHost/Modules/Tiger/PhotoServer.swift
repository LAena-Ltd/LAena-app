import Foundation

/// HTTP 경로를 공유 폴더(SharedLibrary) 동작에 연결합니다.
final class PhotoServer: @unchecked Sendable {
    let serviceName: String
    private let http = HTTPServer()
    private let lock = NSLock()
    private var _library: SharedLibrary

    /// 공유 폴더를 바꿔도 서버(Bonjour)는 그대로 두고 내용만 바꿈
    var library: SharedLibrary {
        get { lock.withLock { _library } }
        set { lock.withLock { _library = newValue } }
    }

    var onStateChange: (@Sendable (HTTPServer.State) -> Void)? {
        get { http.onStateChange }
        set { http.onStateChange = newValue }
    }

    var onRequest: (@Sendable (String) -> Void)?

    init(roots: [URL], serviceName: String) {
        _library = SharedLibrary(roots: roots)
        self.serviceName = serviceName
        http.handler = { [unowned self] request in
            self.route(request)
        }
        http.onConnection = { [unowned self] client in
            self.onRequest?(client)
        }
    }

    func start() {
        http.start(serviceName: serviceName, preferredPort: TigerProtocol.defaultPort)
    }

    func stop() {
        http.stop()
    }

    private func route(_ request: HTTPRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard let endpoint = parts.first else { return .notFound }
        let token = parts.count > 1 ? parts[1] : ""
        guard let path = token.isEmpty ? "" : PathToken.decode(token) else {
            return .text("Bad path", status: 400)
        }

        let library = self.library
        switch endpoint {
        case "info", "":
            return .json(TigerHostInfo(name: serviceName, rootName: library.rootName,
                                       version: TigerProtocol.version, roots: library.rootEntries))

        case "list":
            guard let listing = try? library.listing(path) else { return .notFound }
            return .json(listing)

        case "thumb":
            let size = clamp(Int(request.query["s"] ?? "") ?? 512, 64, 1024)
            return jpeg(library.renderedJPEG(path, maxPixel: size, kind: "thumb"))

        case "preview":
            let requested = Int(request.query["s"] ?? "") ?? 2732
            let size = requested == 0 ? 0 : clamp(requested, 256, 6144)
            return jpeg(library.renderedJPEG(path, maxPixel: size, kind: "preview"))

        case "meta":
            guard let meta = library.metadata(path) else { return .notFound }
            return .json(meta)

        case "file":
            guard let file = library.original(path) else { return .notFound }
            return HTTPResponse(status: 200, contentType: file.mimeType, body: file.data)

        default:
            return .notFound
        }
    }

    private func jpeg(_ data: Data?) -> HTTPResponse {
        guard let data else { return .notFound }
        return HTTPResponse(status: 200, contentType: "image/jpeg", body: data, headers: ["Cache-Control": "max-age=86400"])
    }

    private func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(max(value, low), high)
    }
}
