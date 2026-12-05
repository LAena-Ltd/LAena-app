import Foundation
import Network
import Combine
import os

/// Bonjour로 광고하며 iPad 연결을 받는 서버. 동시에 한 대만 연결(새 연결이 인증되면 이전 연결 종료)
@MainActor
final class HostServer: ObservableObject, ClientSessionDelegate {
    enum ListenerState: Equatable {
        case stopped
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    @Published private(set) var listenerState: ListenerState = .stopped
    @Published private(set) var connectedDevice: String?
    @Published private(set) var status: SessionStatus?
    @Published var password: String {
        didSet {
            guard password != oldValue, !password.isEmpty else { return }
            KeychainStore.save(password, account: Self.passwordAccount)
            activeSession?.stop()   // 새 비밀번호로 다시 접속하도록
        }
    }
    @Published var syncClipboard: Bool {
        didSet { UserDefaults.standard.set(syncClipboard, forKey: "syncClipboard") }
    }
    /// 원격 접속을 받을 수 있도록 Mac이 잠들지 않게 함 (화면은 꺼져도 됨)
    @Published var keepAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: "keepAwake")
            updateSleepGuard()
        }
    }
    private let sleepGuard = SleepGuard()

    /// USB 케이블 유선 연결 상태
    @Published private(set) var wired = WiredBridge.Summary()
    /// 지금 연결된 iPad가 USB 케이블로 들어왔는지
    @Published private(set) var connectedViaWire = false
    private let wiredBridge = WiredBridge(name: HostInfo.computerName)
    /// 유선 다리를 거쳐 들어온(루프백) 세션
    private var wiredSessions: Set<ObjectIdentifier> = []

    private static let passwordAccount = "host-password"
    private let log = Logger(subsystem: "PadDesk", category: "Server")
    private let listenerQueue = DispatchQueue(label: "paddesk.listener")
    private let virtualDisplay = VirtualDisplayManager()
    private var listener: NWListener?
    private var activeSession: ClientSession?
    private var pendingSessions: [ClientSession] = []
    private var retryTask: Task<Void, Never>?
    /// iPad 앱이 잠깐 백그라운드로 갔다 오는 경우 창 배치가 흐트러지지 않도록 가상 디스플레이를 잠시 유지
    private var displayTeardownTask: Task<Void, Never>?

    init() {
        if let saved = KeychainStore.load(account: Self.passwordAccount), !saved.isEmpty {
            password = saved
        } else {
            let generated = Self.randomPassword()
            password = generated
            KeychainStore.save(generated, account: Self.passwordAccount)
        }
        syncClipboard = UserDefaults.standard.object(forKey: "syncClipboard") as? Bool ?? true
        keepAwake = UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true
        updateSleepGuard()
    }

    /// 연결 중에는 화면도 꺼지지 않게 (꺼지면 캡처가 멈출 수 있음)
    private func updateSleepGuard() {
        let connected = activeSession != nil
        sleepGuard.update(preventSystemSleep: keepAwake || connected, preventDisplaySleep: connected)
    }

    static func randomPassword() -> String {
        String(Int.random(in: 100_000...999_999))
    }

    // MARK: - 리스너

    func start() {
        guard listener == nil else { return }
        listenerState = .starting
        startListener(port: PadDeskProtocol.defaultPort)
        wiredBridge.onChange = { [weak self] summary in self?.wired = summary }
        wiredBridge.start()
    }

    func restart() {
        retryTask?.cancel()
        listener?.cancel()
        listener = nil
        activeSession?.stop()
        pendingSessions.forEach { $0.stop() }
        start()
    }

    func disconnectClient() {
        activeSession?.stop()
    }

    /// 앱 종료 시 디스플레이 원상 복구
    func shutdown() {
        wiredBridge.stop()
        displayTeardownTask?.cancel()
        listener?.cancel()
        listener = nil
        activeSession?.stop()
        virtualDisplay.teardown()
    }

    private func startListener(port: UInt16?) {
        let params = PadDeskNetwork.parameters()
        do {
            let newListener: NWListener
            if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
                newListener = try NWListener(using: params, on: nwPort)
            } else {
                newListener = try NWListener(using: params)
            }
            newListener.service = NWListener.Service(name: HostInfo.computerName, type: PadDeskProtocol.serviceType)
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                Task { @MainActor in
                    guard let self, let newListener else { return }
                    self.handleListenerState(newListener, state: state, triedPort: port)
                }
            }
            listener = newListener
            newListener.start(queue: listenerQueue)
        } catch {
            if port != nil {
                startListener(port: nil)
            } else {
                listenerState = .failed(error.localizedDescription)
                scheduleRetry()
            }
        }
    }

    private func handleListenerState(_ l: NWListener, state: NWListener.State, triedPort: UInt16?) {
        guard l === listener else { return }
        switch state {
        case .ready:
            listenerState = .listening(port: l.port?.rawValue ?? 0)
            wiredBridge.setHostPort(l.port?.rawValue ?? 0)
            log.info("listening on \(l.port?.rawValue ?? 0)")
        case .failed(let error):
            l.cancel()
            listener = nil
            if triedPort != nil, case .posix(let code) = error, code == .EADDRINUSE {
                startListener(port: nil)   // 50505가 사용 중이면 임의 포트 (Bonjour로 자동 발견됨)
            } else {
                listenerState = .failed(error.localizedDescription)
                scheduleRetry()
            }
        case .waiting(let error):
            listenerState = .failed(error.localizedDescription)
        default:
            break
        }
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.listener == nil else { return }
            self.start()
        }
    }

    private func accept(_ connection: NWConnection) {
        // 인증(TLS) 전에는 기존 세션을 건드리지 않음 → 잘못된 비밀번호로 접속 시도해도 현재 연결 유지
        let session = ClientSession(connection: connection, virtualDisplay: virtualDisplay,
                                    syncClipboard: syncClipboard, password: password)
        session.delegate = self
        if Self.isLoopback(connection.endpoint) { wiredSessions.insert(ObjectIdentifier(session)) }
        pendingSessions.append(session)
        if pendingSessions.count > 4 {
            pendingSessions.removeFirst().stop()
        }
        session.start()
    }

    // MARK: - ClientSessionDelegate

    func sessionDidAuthenticate(_ session: ClientSession, deviceName: String) {
        pendingSessions.removeAll { $0 === session }
        displayTeardownTask?.cancel()
        displayTeardownTask = nil
        if let old = activeSession, old !== session {
            old.stop()
        }
        activeSession = session
        connectedDevice = deviceName
        connectedViaWire = wiredSessions.contains(ObjectIdentifier(session))
        updateSleepGuard()
    }

    /// 유선 다리는 이 Mac 안(루프백)에서 접속함
    private static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback || address.asIPv4?.isLoopback == true
        default: return false
        }
    }

    func session(_ session: ClientSession, didUpdate status: SessionStatus) {
        guard session === activeSession else { return }
        if self.status != status { self.status = status }
    }

    func sessionDidEnd(_ session: ClientSession) {
        pendingSessions.removeAll { $0 === session }
        wiredSessions.remove(ObjectIdentifier(session))
        guard session === activeSession else { return }
        activeSession = nil
        connectedDevice = nil
        connectedViaWire = false
        status = nil
        updateSleepGuard()
        displayTeardownTask?.cancel()
        displayTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled, self.activeSession == nil else { return }
            self.virtualDisplay.teardown()
        }
    }
}
