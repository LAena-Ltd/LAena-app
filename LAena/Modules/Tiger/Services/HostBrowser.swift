import Foundation
import Network
import Observation
import os

private let browserLogger = Logger(subsystem: "com.mclusky0626.tigerconnect", category: "browser")

struct DiscoveredHost: Identifiable, Hashable {
    let name: String
    let endpoint: NWEndpoint?
    let manualURL: URL?

    var id: String { manualURL?.absoluteString ?? name }

    static func manual(_ url: URL) -> DiscoveredHost {
        DiscoveredHost(name: url.host() ?? url.absoluteString, endpoint: nil, manualURL: url)
    }
}

/// 같은 네트워크의 Tiger connect Host(Mac)를 Bonjour로 찾습니다.
@MainActor
@Observable
final class HostBrowser {
    private(set) var hosts: [DiscoveredHost] = []
    private(set) var isPermissionDenied = false
    private var browser: NWBrowser?
    private var retryTask: Task<Void, Never>?
    private var generation = 0
    private var retryCount = 0

    func start() {
        guard browser == nil else { return }
        generation += 1
        let current = generation

        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: TigerProtocol.serviceType, domain: "local."), using: parameters)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> DiscoveredHost? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredHost(name: name, endpoint: result.endpoint, manualURL: nil)
            }
            browserLogger.info("Browse results: \(found.map(\.name), privacy: .public)")
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.hosts = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                if !found.isEmpty { self.isPermissionDenied = false }
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            browserLogger.info("Browser state: \(String(describing: state), privacy: .public)")
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                switch state {
                case .waiting(let error), .failed(let error):
                    if case let .dns(code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        self.isPermissionDenied = true
                    }
                    // 권한 팝업에서 '허용'을 눌러도 기존 브라우저는 다시 살아나지 않는 경우가 있어서 새로 시작
                    self.scheduleRetry()
                case .ready:
                    self.isPermissionDenied = false
                    self.retryCount = 0
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func restart() {
        retryTask?.cancel()
        retryTask = nil
        browser?.cancel()
        browser = nil
        start()
    }

    /// 앱이 다시 앞으로 왔을 때(설정에서 권한을 켜고 돌아온 경우 등) 호출
    func refreshIfNeeded() {
        if hosts.isEmpty { restart() }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryCount += 1
        let delay = min(2 * retryCount, 10)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            self?.restart()
        }
    }

    /// Bonjour 서비스 → http://IP:port/ 로 바꿉니다. IPv4를 먼저 시도합니다.
    nonisolated static func resolve(_ endpoint: NWEndpoint) async throws -> URL {
        do {
            return try await resolve(endpoint, ipv4Only: true)
        } catch {
            return try await resolve(endpoint, ipv4Only: false)
        }
    }

    private nonisolated static func resolve(_ endpoint: NWEndpoint, ipv4Only: Bool) async throws -> URL {
        let params = NWParameters.tcp
        if ipv4Only, let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: params)
        let gate = ResumeGate()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                @Sendable func finish(_ result: Result<URL, Error>) {
                    guard gate.claim() else { return }
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(with: result)
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if case let .hostPort(host, port) = connection.currentPath?.remoteEndpoint,
                           let url = makeURL(host: host, port: port.rawValue) {
                            finish(.success(url))
                        } else {
                            finish(.failure(URLError(.cannotFindHost)))
                        }
                    case .failed(let error), .waiting(let error):
                        finish(.failure(error))
                    case .cancelled:
                        finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                connection.start(queue: .global(qos: .userInitiated))
                DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                    finish(.failure(URLError(.timedOut)))
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    nonisolated static func makeURL(host: NWEndpoint.Host, port: UInt16) -> URL? {
        let hostText: String
        switch host {
        case .ipv4(let address):
            // "192.168.0.10%en0"처럼 인터페이스가 붙어 나올 수 있어서 잘라냅니다
            hostText = String("\(address)".split(separator: "%").first ?? "")
        case .ipv6(let address):
            hostText = "[\("\(address)".replacingOccurrences(of: "%", with: "%25"))]"
        case .name(let name, _):
            hostText = name
        @unknown default:
            return nil
        }
        return URL(string: "http://\(hostText):\(port)/")
    }

    /// "192.168.0.10" 또는 "192.168.0.10:52790" 형태를 URL로 바꿉니다.
    nonisolated static func manualURL(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") { trimmed.removeFirst(7) }
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let hasPort = trimmed.split(separator: ":").count == 2
        let address = hasPort ? trimmed : "\(trimmed):\(TigerProtocol.defaultPort)"
        return URL(string: "http://\(address)/")
    }
}

private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
