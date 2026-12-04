import Foundation
import Network
import Combine
import UIKit

/// Bonjour로 같은 네트워크의 LAena Host(Mac)를 찾는다
final class PadDeskHostBrowser: ObservableObject {
    @Published private(set) var hosts: [ConnectTarget] = []
    @Published private(set) var problem: String?

    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: PadDeskProtocol.serviceType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var seen = Set<String>()
            var found: [ConnectTarget] = []
            for result in results {
                guard case let .service(name, _, _, _) = result.endpoint, !seen.contains(name) else { continue }
                seen.insert(name)
                found.append(ConnectTarget(name: name, endpoint: result.endpoint))
            }
            found.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { self?.hosts = found }
        }
        browser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .failed(let error):
                    self?.problem = "Mac을 찾을 수 없습니다: \(error.localizedDescription)"
                    self?.restart()
                case .waiting(let error):
                    if case .dns(let code) = error, code == -65570 {
                        // kDNSServiceErr_PolicyDenied: 로컬 네트워크 권한 거부
                        self?.problem = "설정 > 개인정보 보호 및 보안 > 로컬 네트워크에서 LAena를 허용하세요."
                    } else {
                        self?.problem = error.localizedDescription
                    }
                case .ready:
                    self?.problem = nil
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
    }

    /// "192.168.0.10" 또는 "192.168.0.10:50505" 형식
    static func manualTarget(_ address: String) -> ConnectTarget? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var host = trimmed
        var port = PadDeskProtocol.defaultPort
        if let colon = trimmed.lastIndex(of: ":"), !trimmed.contains("]"),
           trimmed.filter({ $0 == ":" }).count == 1,
           let p = UInt16(trimmed[trimmed.index(after: colon)...]) {
            host = String(trimmed[..<colon])
            port = p
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        return ConnectTarget(name: trimmed, endpoint: .hostPort(host: NWEndpoint.Host(host), port: nwPort))
    }
}

/// UIKit 세션 화면을 전체 화면으로 띄운다 (홈 인디케이터 숨김 등 UIKit 설정이 제대로 먹도록)
@MainActor
enum SessionPresenter {
    static func present(_ target: ConnectTarget, password: String) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scene?.windows.first?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let controller = RemoteSessionViewController(target: target, password: password)
        controller.modalPresentationStyle = .fullScreen
        top.present(controller, animated: true)
    }
}
