import Foundation
import Network
import CryptoKit

/// NWConnection 위에 [길이][타입][페이로드] 프레이밍을 얹은 래퍼.
/// 인증 후 enableEncryption을 부르면 이후 모든 페이로드를 ChaCha20-Poly1305로 암호화한다.
/// 모든 콜백은 생성 시 넘긴 queue에서 호출된다.
final class MessageConnection {
    let connection: NWConnection
    let queue: DispatchQueue

    var onReady: (() -> Void)?
    var onMessage: ((Message) -> Void)?
    /// 연결 종료 (오류가 있으면 전달). 한 번만 호출됨
    var onClose: ((NWError?) -> Void)?
    /// .waiting 등 중간 상태 알림
    var onStateChange: ((NWConnection.State) -> Void)?

    private var closed = false

    // 암호화 상태. 송신은 여러 스레드에서 오므로 lock으로 (카운터 증가 + 전송) 순서를 보장
    private let sendLock = NSLock()
    private var sendKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveKey: SymmetricKey?      // queue에서만 접근
    private var receiveCounter: UInt64 = 0

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            self.onStateChange?(state)
            switch state {
            case .ready:
                self.onReady?()
                self.receiveHeader()
            case .failed(let error):
                self.close(error)
            case .cancelled:
                self.close(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// 이미 열려 있는(ready) 연결을 넘겨받아 바로 주고받기 시작 (USB 유선 대기 연결).
    /// 연결은 같은 queue에서 시작된 것이어야 함
    func adopt() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            self.onStateChange?(state)
            switch state {
            case .failed(let error):
                self.close(error)
            case .cancelled:
                self.close(nil)
            default:
                break
            }
        }
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            guard case .ready = self.connection.state else {
                self.close(nil)
                return
            }
            self.onReady?()
            self.receiveHeader()
        }
    }

    /// 이후 송수신을 암호화. 수신 쪽은 반드시 queue(onMessage 처리 중)에서 호출할 것
    func enableEncryption(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        sendLock.lock()
        self.sendKey = sendKey
        self.sendCounter = 0
        sendLock.unlock()
        self.receiveKey = receiveKey
        self.receiveCounter = 0
    }

    /// 어느 스레드에서 호출해도 됨
    func send(_ message: Message, completion: ((NWError?) -> Void)? = nil) {
        let (kind, payload) = message.encodedPayload()
        sendLock.lock()
        defer { sendLock.unlock() }
        var body = payload
        if let key = sendKey, !message.isAuthMessage {
            guard let sealed = try? ChaChaPoly.seal(payload, using: key, nonce: Self.nonce(sendCounter)) else { return }
            sendCounter &+= 1
            body = sealed.ciphertext + sealed.tag
        }
        connection.send(content: Message.frame(kind: kind.rawValue, payload: body),
                        completion: .contentProcessed { error in completion?(error) })
    }

    func cancel() {
        connection.cancel()
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { raw in
            for i in 0..<8 { bytes[4 + i] = raw[i] }
        }
        // 12바이트 nonce는 항상 유효
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    // MARK: - 수신 루프

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: PadDeskProtocol.headerSize,
                           maximumLength: PadDeskProtocol.headerSize) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let error { self.close(error); return }
            guard let data, data.count == PadDeskProtocol.headerSize else {
                if isComplete { self.close(nil) } else { self.receiveHeader() }
                return
            }
            var reader = ByteReader(data)
            let length = Int((try? reader.u32()) ?? 0)
            let type = (try? reader.u8()) ?? 0
            guard length <= PadDeskProtocol.maxPayloadSize else {
                self.close(NWError.posix(.EMSGSIZE))
                return
            }
            if length == 0 {
                self.deliver(type: type, payload: Data())
                self.receiveHeader()
            } else {
                self.receivePayload(type: type, length: length)
            }
        }
    }

    private func receivePayload(type: UInt8, length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let error { self.close(error); return }
            guard let data, data.count == length else {
                self.close(isComplete ? nil : NWError.posix(.EBADMSG))
                return
            }
            self.deliver(type: type, payload: data)
            if !self.closed { self.receiveHeader() }
        }
    }

    private static let authTypes: Set<UInt8> = [Message.Kind.authChallenge.rawValue,
                                                Message.Kind.authResponse.rawValue,
                                                Message.Kind.authResult.rawValue]

    private func deliver(type: UInt8, payload: Data) {
        var plain = payload
        if let key = receiveKey, !Self.authTypes.contains(type) {
            guard payload.count >= 16 else { close(NWError.posix(.EBADMSG)); return }
            let cipher = payload.prefix(payload.count - 16)
            let tag = payload.suffix(16)
            guard let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter), ciphertext: cipher, tag: tag),
                  let opened = try? ChaChaPoly.open(box, using: key) else {
                close(NWError.posix(.EBADMSG))   // 변조되었거나 키 불일치
                return
            }
            receiveCounter &+= 1
            plain = opened
        } else if receiveKey == nil, !Self.authTypes.contains(type), requireEncryption {
            return   // 인증 전 일반 메시지는 무시
        }
        do {
            let message = try Message.decode(type: type, payload: plain)
            onMessage?(message)
        } catch {
            // 알 수 없는 메시지는 무시 (상위 버전 호환)
        }
    }

    /// true면 암호화 활성화 전의 일반 메시지를 버린다 (호스트 쪽 보안용)
    var requireEncryption = false

    private func close(_ error: NWError?) {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let handler = onClose
        onClose = nil
        handler?(error)
    }
}
