import Foundation
import Network

struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
}

struct HTTPResponse: Sendable {
    var status: Int
    var contentType: String
    var body: Data
    var headers: [String: String] = [:]

    static func json<T: Encodable>(_ value: T) -> HTTPResponse {
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return HTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)
    }

    static func text(_ text: String, status: Int) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8))
    }

    static let notFound = text("Not found", status: 404)
}

/// Network.framework 위에 올린 아주 작은 HTTP/1.1 서버.
/// 같은 네트워크(사설 IP / 링크 로컬)에서 온 연결만 받습니다.
final class HTTPServer: @unchecked Sendable {
    enum State: Sendable {
        case ready(port: UInt16)
        case failed(String)
        case stopped
    }

    var handler: (@Sendable (HTTPRequest) -> HTTPResponse)?
    var onStateChange: (@Sendable (State) -> Void)?
    var onConnection: (@Sendable (String) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tigerconnect.http.listener")

    func start(serviceName: String, preferredPort: UInt16) {
        startListener(serviceName: serviceName, port: NWEndpoint.Port(rawValue: preferredPort) ?? .any, allowFallback: true)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func startListener(serviceName: String, port: NWEndpoint.Port, allowFallback: Bool) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = false

        let listener: NWListener
        do {
            listener = try NWListener(using: params, on: port)
        } catch {
            if allowFallback {
                startListener(serviceName: serviceName, port: .any, allowFallback: false)
            } else {
                onStateChange?(.failed(error.localizedDescription))
            }
            return
        }

        listener.service = NWListener.Service(name: serviceName, type: TigerProtocol.serviceType)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onStateChange?(.ready(port: listener?.port?.rawValue ?? 0))
            case .failed(let error):
                listener?.cancel()
                if allowFallback, port != .any {
                    // 기본 포트를 다른 프로그램이 쓰고 있으면 아무 포트로 다시 시도
                    self.startListener(serviceName: serviceName, port: .any, allowFallback: false)
                } else {
                    self.onStateChange?(.failed(error.localizedDescription))
                }
            case .cancelled:
                if self.listener === listener { self.onStateChange?(.stopped) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        guard NetworkInfo.isLocalNetwork(connection.endpoint) else {
            connection.cancel()
            return
        }
        guard let handler else { connection.cancel(); return }
        if case let .hostPort(host, _) = connection.endpoint {
            onConnection?("\(host)")
        }
        HTTPSession(connection: connection, handler: handler).start()
    }
}

/// 연결 하나를 담당. keep-alive를 지원해서 썸네일 여러 장을 한 연결로 받을 수 있습니다.
private final class HTTPSession: @unchecked Sendable {
    private let connection: NWConnection
    private let handler: @Sendable (HTTPRequest) -> HTTPResponse
    private let queue = DispatchQueue(label: "tigerconnect.http.session")
    private var buffer = Data()
    private static let headerTerminator = Data("\r\n\r\n".utf8)
    private static let maxHeaderSize = 32 * 1024

    init(connection: NWConnection, handler: @escaping @Sendable (HTTPRequest) -> HTTPResponse) {
        self.connection = connection
        self.handler = handler
    }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .waiting:
                connection.cancel()
            case .cancelled:
                connection.stateUpdateHandler = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        next()
    }

    private func next() {
        if let range = buffer.range(of: Self.headerTerminator) {
            let head = Data(buffer[buffer.startIndex..<range.lowerBound])
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            handle(head)
        } else {
            receive()
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty { buffer.append(data) }
            if buffer.range(of: Self.headerTerminator) != nil {
                next()
            } else if isComplete || error != nil || buffer.count > Self.maxHeaderSize {
                connection.cancel()
            } else {
                receive()
            }
        }
    }

    private func handle(_ head: Data) {
        guard let text = String(data: head, encoding: .utf8) else { connection.cancel(); return }
        let lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ") ?? []
        guard requestLine.count >= 2 else { connection.cancel(); return }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])
        let isHTTP11 = requestLine.count >= 3 && requestLine[2] == "HTTP/1.1"
        let keepAlive = isHTTP11 && headers["connection"]?.lowercased() != "close"

        let components = URLComponents(string: "http://host" + target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }

        let response: HTTPResponse
        if method == "GET" || method == "HEAD" {
            response = handler(HTTPRequest(method: method, path: components?.path ?? target, query: query))
        } else {
            response = .text("Method not allowed", status: 405)
        }

        var header = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"
        for (key, value) in response.headers { header += "\(key): \(value)\r\n" }
        header += "\r\n"

        let body = method == "HEAD" ? Data() : response.body
        connection.send(content: Data(header.utf8), completion: .idempotent)
        if keepAlive {
            connection.send(content: body, completion: .contentProcessed { [self] error in
                if error != nil { connection.cancel() } else { next() }
            })
        } else {
            connection.send(content: body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in
                connection.cancel()
            })
        }
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        default: "Error"
        }
    }
}
