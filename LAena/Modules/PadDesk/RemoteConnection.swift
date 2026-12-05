import Foundation
import Network
import CryptoKit

/// iPad 쪽 네트워크 연결. 영상 프레임은 네트워크 큐에서 바로 넘기고(지연 최소화),
/// 나머지 이벤트는 메인 스레드로 전달한다.
final class RemoteConnection {
    enum CloseReason {
        case userInitiated
        case authenticationFailed
        case unreachable(String)
        case disconnected(String?)
    }

    enum Event {
        case connected(HostHello, remote: Bool)
        case displayInfo(HostHello)
        case cursorImage(CursorImage)
        case cursorPosition(x: Float, y: Float)
        case clipboard(String)
        case pong(UInt64)
        case error(String)
        case closed(CloseReason)
    }

    /// 메인 스레드에서 호출
    var onEvent: ((Event) -> Void)?
    /// 네트워크 큐에서 호출 (바로 디코더로)
    var onVideoFrame: ((VideoFrame) -> Void)?
    /// 네트워크 큐에서 호출 (바로 오디오 재생기로)
    var onAudio: ((AudioChunk) -> Void)?
    /// 밖(Tailscale·LTE)에서 접속하면 화질 상한을 자동 적용
    var autoRemoteQuality = true
    /// 이번 연결이 원격 경로인지 (TCP 연결 후 판정)
    private(set) var isRemote = false
    /// 이번 연결이 USB 케이블 유선인지
    private(set) var isWired = false

    /// 유선 대기 연결을 그대로 넘겨받으려고 PadDeskWiredLink와 같은 큐를 씀
    let queue = PadDeskNetwork.clientQueue
    private var connection: MessageConnection?
    private var generation = 0
    private var userClosed = false
    private var becameReady = false
    private var authFailed = false
    private var helloAcked = false
    private var lastProblem: NWError?
    private var password = ""
    private var pendingHello: ClientHello?

    /// 메인 스레드에서 호출
    func connect(endpoint: NWEndpoint, password: String, hello: ClientHello) {
        begin(NWConnection(to: endpoint, using: PadDeskNetwork.parameters()), wired: false, password: password, hello: hello)
    }

    /// USB 유선 대기 연결(이미 열린 연결)로 시작. 메인 스레드에서 호출
    func connect(wired connection: NWConnection, password: String, hello: ClientHello) {
        begin(connection, wired: true, password: password, hello: hello)
    }

    private func begin(_ nw: NWConnection, wired: Bool, password: String, hello: ClientHello) {
        connection?.onClose = nil
        connection?.cancel()
        generation += 1
        let gen = generation
        userClosed = false
        becameReady = false
        authFailed = false
        helloAcked = false
        lastProblem = nil
        self.password = password
        pendingHello = hello
        isWired = wired

        let conn = MessageConnection(connection: nw, queue: queue)
        conn.onReady = { [weak self, weak conn] in
            self?.becameReady = true
            // 유선은 이 iPad 안(루프백)으로 들어오므로 경로로 판단하지 않음
            self?.isRemote = wired ? false : RemoteConnection.isRemotePath(conn?.connection.currentPath)
        }
        conn.onMessage = { [weak self, weak conn] message in
            guard let self, let conn else { return }
            self.handle(message, on: conn)
        }
        conn.onStateChange = { [weak self, weak conn] state in
            guard let self else { return }
            if case .waiting(let error) = state {
                // 연결 불가(호스트 꺼짐, 주소 오류, 방화벽) → 대기하지 않고 바로 종료
                self.lastProblem = error
                conn?.cancel()
            }
        }
        conn.onClose = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.finish(error)
            }
        }
        connection = conn
        if wired { conn.adopt() } else { conn.start() }

        // 연결 시간 제한
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, gen == self.generation, self.connection != nil, !self.helloAcked else { return }
            self.lastProblem = NWError.posix(.ETIMEDOUT)
            self.connection?.cancel()
        }
    }

    /// 어느 스레드에서든 호출 가능
    func send(_ message: Message) {
        connection?.send(message)
    }

    func disconnect() {
        userClosed = true
        connection?.cancel()
    }

    private func finish(_ error: NWError?) {
        connection = nil
        let problem = error ?? lastProblem
        let reason: CloseReason
        if userClosed {
            reason = .userInitiated
        } else if authFailed {
            reason = .authenticationFailed
        } else if !becameReady && isWired {
            reason = .unreachable("USB 케이블 연결이 끊겼습니다.")
        } else if !becameReady {
            reason = .unreachable("Mac에 닿지 않습니다. 같은 Wi-Fi인지, Mac 방화벽이 LAena Host를 막고 있지 않은지 확인하세요. ("
                                  + (problem.map { $0.localizedDescription } ?? "응답 없음") + ")")
        } else if !helloAcked {
            reason = .unreachable("Mac에 연결은 됐지만 응답이 없습니다. Mac과 iPad 앱이 같은 버전인지 확인하세요.")
        } else {
            reason = .disconnected(problem?.localizedDescription)
        }
        onEvent?(.closed(reason))
    }

    private func handle(_ message: Message, on conn: MessageConnection) {
        switch message {
        case .authChallenge(let serverNonce):
            let clientNonce = PadDeskAuth.randomNonce()
            let proof = PadDeskAuth.proof(password: password, serverNonce: serverNonce, clientNonce: clientNonce)
            conn.send(.authResponse(clientNonce: clientNonce, proof: proof))
            let keys = PadDeskAuth.sessionKeys(password: password, serverNonce: serverNonce, clientNonce: clientNonce)
            pendingKeys = (keys.c2s, keys.s2c)
        case .authResult(let ok):
            guard ok, let keys = pendingKeys, let hello = pendingHello else {
                authFailed = true
                conn.cancel()
                return
            }
            conn.enableEncryption(sendKey: keys.send, receiveKey: keys.receive)
            var adjusted = hello
            if isRemote && autoRemoteQuality {
                adjusted.settings = hello.settings.remoteAdjusted()
            }
            conn.send(.hello(adjusted))
        case .videoFrame(let frame):
            // 받는 즉시 ACK → Mac이 네트워크 적체를 감지해 프레임을 조절
            conn.send(.frameAck(frame.frameID))
            onVideoFrame?(frame)
        case .helloAck(let info):
            helloAcked = true
            emit(.connected(info, remote: isRemote))
        case .displayInfo(let info):
            emit(.displayInfo(info))
        case .audio(let chunk):
            onAudio?(chunk)
        case .cursorImage(let image):
            emit(.cursorImage(image))
        case .cursorPosition(let x, let y):
            emit(.cursorPosition(x: x, y: y))
        case .clipboard(let text, _):
            emit(.clipboard(text))
        case .pong(let t):
            emit(.pong(t))
        case .sessionError(let text):
            emit(.error(text))
        default:
            break
        }
    }

    private var pendingKeys: (send: SymmetricKey, receive: SymmetricKey)?

    /// Tailscale(100.64.0.0/10, fd7a:115c:a1e0::/48), 셀룰러, VPN 터널이면 원격으로 판단
    static func isRemotePath(_ path: NWPath?) -> Bool {
        guard let path else { return false }
        if path.usesInterfaceType(.cellular) { return true }
        if let endpoint = path.remoteEndpoint, case .hostPort(let host, _) = endpoint {
            switch host {
            case .ipv4(let address):
                let b = [UInt8](address.rawValue)
                if b.count == 4, b[0] == 100, b[1] & 0xC0 == 64 { return true }
            case .ipv6(let address):
                let b = [UInt8](address.rawValue)
                if b.count >= 6, b[0] == 0xfd, b[1] == 0x7a, b[2] == 0x11, b[3] == 0x5c,
                   b[4] == 0xa1, b[5] == 0xe0 { return true }
            default:
                break
            }
        }
        // Wi-Fi/유선이 아닌 경로(VPN 터널 등)
        return !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }
}
