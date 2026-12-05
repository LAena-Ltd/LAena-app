import Foundation
import Network
import Combine
import UIKit

/// USB 케이블로 Mac에 꽂았을 때 쓰는 유선 통로.
///
/// Mac의 LAena Host가 usbmuxd를 거쳐 이 iPad의 루프백 포트(`PadDeskWired.port`)로 들어와
/// 대기 연결을 열어 두고 자기 이름을 알립니다. PadDesk가 그 Mac에 연결할 때는 Wi‑Fi보다 이 연결을 먼저 씁니다.
/// 루프백만 듣기 때문에 같은 Wi‑Fi의 다른 기기는 이 포트에 들어올 수 없습니다.
final class PadDeskWiredLink: ObservableObject {
    static let shared = PadDeskWiredLink()

    /// 지금 USB로 이어진 Mac 이름 (대기 연결이 있을 때만)
    @Published private(set) var hostName: String?

    private let queue = PadDeskNetwork.clientQueue
    private var listener: NWListener?
    private var standby: NWConnection?
    private var started = false
    private var restartTask: Task<Void, Never>?

    /// 메인 스레드에서 호출 (앱이 켜질 때 한 번)
    func start() {
        guard !started else { return }
        started = true
        startListener()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.restartListenerIfNeeded()
        }
    }

    /// 이 이름의 Mac과 USB로 이어져 있으면 그 연결을 넘겨받음 (Mac에 시작 신호를 보냄). 메인 스레드에서 호출
    func take(for name: String) -> NWConnection? {
        guard let connection = standby, hostName == name, case .ready = connection.state else { return nil }
        standby = nil
        hostName = nil
        connection.send(content: Data([PadDeskWired.go]), completion: .idempotent)
        return connection
    }

    // MARK: 듣기

    private func startListener() {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: PadDeskWired.port),
              let listener = try? NWListener(using: params, on: port) else {
            scheduleRestart()
            return
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .failed, .cancelled:
                DispatchQueue.main.async {
                    guard let self, let listener, self.listener === listener else { return }
                    self.listener = nil
                    self.scheduleRestart()
                }
            default:
                break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    /// 백그라운드에 오래 있으면 시스템이 듣기를 끊을 수 있어서 앞으로 올 때 확인
    private func restartListenerIfNeeded() {
        guard let listener else {
            if restartTask == nil { startListener() }
            return
        }
        if case .ready = listener.state { return }
        listener.cancel()
        self.listener = nil
        startListener()
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.restartTask = nil
            if self.listener == nil { self.startListener() }
        }
    }

    // MARK: 대기 연결 (Mac → iPad)

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .ready:
                self?.readHello(connection)
            case .failed, .cancelled:
                DispatchQueue.main.async { self?.dropped(connection) }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// Mac의 인사말: [LAWR][버전][이름 길이][이름]
    private func readHello(_ connection: NWConnection) {
        let size = PadDeskWired.helloHeaderSize
        connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] header, _, _, error in
            guard error == nil, let header, let length = PadDeskWired.nameLength(fromHeader: header),
                  (1...1024).contains(length) else {
                connection.cancel()
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard error == nil, let body, body.count == length,
                      let name = String(data: body, encoding: .utf8), !name.isEmpty else {
                    connection.cancel()
                    return
                }
                DispatchQueue.main.async { self?.adopt(connection, name: name) }
            }
        }
    }

    private func adopt(_ connection: NWConnection, name: String) {
        if let old = standby, old !== connection { old.cancel() }
        standby = connection
        hostName = name
    }

    private func dropped(_ connection: NWConnection) {
        guard standby === connection else { return }
        standby = nil
        hostName = nil
    }
}
