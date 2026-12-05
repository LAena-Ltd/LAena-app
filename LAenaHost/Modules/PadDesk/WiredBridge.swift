import Foundation
import Darwin
import os

/// USB 케이블로 연결된 iPad와 PadDesk를 잇습니다.
///
/// macOS의 usbmuxd(`/var/run/usbmuxd`)로 USB에 꽂힌 iPad를 지켜보다가, iPad 안 LAena의 루프백 포트
/// (`PadDeskWired.port`)로 들어가 대기 연결을 열어 둡니다. iPad가 그 연결로 시작 신호를 보내면
/// 이 Mac의 PadDesk 서버(루프백)에 접속해 양쪽 바이트를 그대로 이어 줍니다.
/// 인증·암호화는 Wi‑Fi와 똑같이 PadDesk 프로토콜이 하므로 여기서는 내용을 보지 않습니다.
final class WiredBridge: @unchecked Sendable {
    struct Summary: Equatable {
        /// USB로 꽂힌 iPad·iPhone 수
        var devices = 0
        /// iPad의 LAena와 이어져 기다리는 연결 수
        var waiting = 0
        /// 지금 유선으로 화면을 보내는 연결 수
        var active = 0
    }

    /// 상태가 바뀌면 메인 스레드에서 호출
    var onChange: ((Summary) -> Void)?

    private let name: String
    private let log = Logger(subsystem: "PadDesk", category: "Wired")
    private let lock = NSLock()

    private var running = false
    private var hostPort: UInt16 = 0
    /// usbmuxd DeviceID → 이 장치의 대기 연결 고리가 돌고 있는지
    private var devices: [Int: Bool] = [:]
    private var waiting: Set<Int> = []
    private var active = 0
    /// 멈출 때 막혀 있는 read를 풀려고 열린 소켓을 모아 둠
    private var openSockets: Set<Int32> = []
    private var lastSummary = Summary()

    /// 테스트용: usbmuxd 대신 이 포트(루프백)로 바로 접속 (시뮬레이터의 LAena)
    private let directPort: UInt16?

    init(name: String, directPort: UInt16? = nil) {
        self.name = name
        self.directPort = directPort
    }

    // MARK: 시작·멈춤

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        if directPort != nil {
            attach(0)
        } else {
            Thread.detachNewThread { [weak self] in self?.watchDevices() }
        }
    }

    func stop() {
        lock.lock()
        running = false
        let sockets = openSockets
        devices = [:]
        waiting = []
        lock.unlock()
        for fd in sockets { Darwin.shutdown(fd, SHUT_RDWR) }
        publish()
    }

    /// PadDesk 서버가 듣는 포트 (리스너가 준비되면 알려 줌)
    func setHostPort(_ port: UInt16) {
        lock.lock()
        hostPort = port
        lock.unlock()
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    // MARK: USB 장치 지켜보기

    /// usbmuxd에 Listen을 보내고 꽂힘·빠짐 알림을 받음. usbmuxd가 다시 시작되면 다시 붙음
    private func watchDevices() {
        while isRunning {
            guard let fd = Usbmux.open() else {
                Thread.sleep(forTimeInterval: 3)
                continue
            }
            track(fd)
            defer { untrack(fd); close(fd) }
            guard Usbmux.send(["MessageType": "Listen"], to: fd),
                  let first = Usbmux.receive(from: fd), (first["Number"] as? Int) == 0 else {
                Thread.sleep(forTimeInterval: 3)
                continue
            }
            while isRunning, let message = Usbmux.receive(from: fd) {
                let id = message["DeviceID"] as? Int ?? -1
                switch message["MessageType"] as? String {
                case "Attached":
                    let props = message["Properties"] as? [String: Any]
                    // Wi‑Fi 동기화로 보이는 장치(Network)는 빼고 케이블(USB)만
                    if (props?["ConnectionType"] as? String) == "USB" { attach(id) }
                case "Detached":
                    detach(id)
                default:
                    break
                }
            }
            lock.lock()
            devices = [:]
            waiting = []
            lock.unlock()
            publish()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private func attach(_ id: Int) {
        lock.lock()
        let isNew = devices[id] == nil
        if isNew { devices[id] = true }
        lock.unlock()
        publish()
        guard isNew else { return }
        log.info("USB device \(id) attached")
        Thread.detachNewThread { [weak self] in self?.standbyLoop(device: id) }
    }

    private func detach(_ id: Int) {
        lock.lock()
        devices[id] = nil
        waiting.remove(id)
        lock.unlock()
        log.info("USB device \(id) detached")
        publish()
    }

    private func isAttached(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && devices[id] != nil
    }

    // MARK: 대기 연결

    /// 장치가 꽂혀 있는 동안 iPad의 LAena와 대기 연결 하나를 늘 열어 둠.
    /// LAena가 꺼져 있으면 2초마다 다시 시도
    private func standbyLoop(device id: Int) {
        while isAttached(id) {
            lock.lock()
            let port = hostPort
            lock.unlock()
            guard port > 0, let fd = openToDevice(id) else {
                Thread.sleep(forTimeInterval: 2)
                continue
            }
            track(fd)
            guard Socket.writeAll(fd, PadDeskWired.hello(name: name)) else {
                untrack(fd); close(fd)
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            setWaiting(id, true)

            // iPad가 이 Mac에 연결할 때까지 기다림 (앱이 꺼지거나 케이블을 빼면 끊김)
            var signal: UInt8 = 0
            let n = read(fd, &signal, 1)
            setWaiting(id, false)
            guard n == 1, signal == PadDeskWired.go else {
                untrack(fd); close(fd)
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }
            guard let server = Socket.connectLoopback(port: port) else {
                log.error("wired: PadDesk server unreachable on \(port)")
                untrack(fd); close(fd)
                continue
            }
            track(server)
            log.info("wired session started on device \(id)")
            // 이어 주는 동안 바로 다음 대기 연결을 엶 (세션이 끝난 뒤에도 곧바로 다시 쓸 수 있게)
            pipe(fd, server)
        }
    }

    private func openToDevice(_ id: Int) -> Int32? {
        if let directPort { return Socket.connectLoopback(port: directPort) }
        return Usbmux.connect(device: id, port: PadDeskWired.port)
    }

    /// 양쪽을 그대로 이어 줌. 한쪽이 끝나면 다른 쪽도 닫음
    private func pipe(_ a: Int32, _ b: Int32) {
        lock.lock()
        active += 1
        lock.unlock()
        publish()

        let group = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            group.enter()
            Thread.detachNewThread {
                Socket.copy(from: from, to: to)
                Darwin.shutdown(from, SHUT_RDWR)
                Darwin.shutdown(to, SHUT_RDWR)
                group.leave()
            }
        }
        group.notify(queue: .global()) { [weak self] in
            guard let self else { return }
            self.untrack(a); self.untrack(b)
            close(a); close(b)
            self.lock.lock()
            self.active -= 1
            self.lock.unlock()
            self.log.info("wired session ended")
            self.publish()
        }
    }

    // MARK: 상태

    private func setWaiting(_ id: Int, _ on: Bool) {
        lock.lock()
        if on { waiting.insert(id) } else { waiting.remove(id) }
        lock.unlock()
        publish()
    }

    private func track(_ fd: Int32) {
        lock.lock(); openSockets.insert(fd); lock.unlock()
    }

    private func untrack(_ fd: Int32) {
        lock.lock(); openSockets.remove(fd); lock.unlock()
    }

    private func publish() {
        lock.lock()
        let summary = Summary(devices: directPort == nil ? devices.count : (devices.isEmpty ? 0 : 1),
                              waiting: waiting.count, active: active)
        let changed = summary != lastSummary
        lastSummary = summary
        lock.unlock()
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in self?.onChange?(summary) }
    }
}

// MARK: - usbmuxd

/// usbmuxd 규약 (버전 1, plist 메시지): [길이 u32][버전 1][종류 8 = plist][태그] + XML plist. 모두 little-endian
enum Usbmux {
    static let socketPath = "/var/run/usbmuxd"

    static func open() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        Socket.noSigPipe(fd)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, c) in path.prefix(raw.count - 1).enumerated() { raw[i] = UInt8(bitPattern: c) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok else { close(fd); return nil }
        return fd
    }

    static func send(_ message: [String: Any], to fd: Int32) -> Bool {
        var plist = message
        plist["ClientVersionString"] = "LAena Host"
        plist["ProgName"] = "LAena Host"
        guard let body = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return false }
        var header = Data()
        for value in [UInt32(16 + body.count), 1, 8, 1] {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        return Socket.writeAll(fd, header + body)
    }

    static func receive(from fd: Int32) -> [String: Any]? {
        guard let header = Socket.readExactly(fd, 16) else { return nil }
        let length = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        guard length >= 16, length < 1 << 20 else { return nil }
        guard let body = Socket.readExactly(fd, Int(length) - 16) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: body, format: nil)) as? [String: Any]
    }

    /// iPad 안의 포트로 접속. 성공하면 그대로 그 포트와 이어진 소켓이 됨
    static func connect(device: Int, port: UInt16) -> Int32? {
        guard let fd = open() else { return nil }
        // 포트는 네트워크 바이트 순서로 넣음
        let ok = send(["MessageType": "Connect", "DeviceID": device, "PortNumber": Int(port.byteSwapped)], to: fd)
        guard ok, let result = receive(from: fd), (result["Number"] as? Int) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }
}

// MARK: - 소켓 도우미

enum Socket {
    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func connectLoopback(port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        noSigPipe(fd)
        var on: Int32 = 1
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard ok else { close(fd); return nil }
        return fd
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                p += n
                left -= n
            }
            return true
        }
    }

    static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            while got < count {
                let n = read(fd, base + got, count - got)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    /// 끝날 때까지 from → to로 복사
    static func copy(from: Int32, to: Int32) {
        let size = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let n = read(from, buffer, size)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return }
            var p = buffer
            var left = n
            while left > 0 {
                let w = write(to, p, left)
                if w < 0, errno == EINTR { continue }
                guard w > 0 else { return }
                p += w
                left -= w
            }
        }
    }
}
