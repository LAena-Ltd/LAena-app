import Foundation

/// Discord 게이트웨이(실시간 이벤트) 연결.
/// Hello → 하트비트 → Identify(또는 Resume) → 이벤트 수신. 끊기면 Resume을 먼저 시도하고, 안 되면 새로 접속합니다.
actor DAGateway {
    enum State: Equatable {
        case connecting
        case connected
        case waiting(retryIn: Int)
        case failed(String)
    }

    enum Event {
        case state(State)
        case ready(DAReady)
        case readySupplemental(DAReadySupplemental)
        case guildCreate(DAGuild)
        case messageCreate(DAMessage)
        case messageUpdate(DAMessage)
        case messageDelete(DAMessageDelete)
        case presence(DAPresence)
        case relationshipAdd(DARelationship)
        case relationshipRemove(String)
        case channelCreate(DAChannel)
        case channelUpdate(DAChannel)
        case channelDelete(DAChannelDelete)
        case memberUpdate(DAMemberUpdate)
        case roleUpdate(DARoleEvent)
        case roleDelete(DARoleDelete)
        case reactionAdd(DAReactionEvent)
        case reactionRemove(DAReactionEvent)
        case typing(DATypingEvent)
        case messageAck(DAMessageAck)
    }

    /// 내 상태 (Identify와 상태 변경 때 보냄)
    struct Presence: Equatable {
        var status: String = "online"
        var customStatus: String?

        var payload: [String: Any] {
            var activities: [[String: Any]] = []
            if let customStatus, !customStatus.isEmpty {
                activities.append(["name": "Custom Status", "type": 4, "state": customStatus])
            }
            return ["status": status, "since": 0, "activities": activities, "afk": false]
        }
    }

    private let session: DASession
    private var presence: Presence
    private let onEvent: @MainActor (Event) -> Void

    private var task: URLSessionWebSocketTask?
    private var heartbeat: Task<Void, Never>?
    private var heartbeatInterval: Duration = .seconds(41)
    private var ackReceived = true
    private var seq: Int?
    private var sessionId: String?
    private var resumeURL: String?
    private var stopped = true
    private var attempt = 0

    private let urlSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    init(session: DASession, presence: Presence, onEvent: @escaping @MainActor (Event) -> Void) {
        self.session = session
        self.presence = presence
        self.onEvent = onEvent
    }

    func start() {
        guard stopped else { return }
        stopped = false
        attempt = 0
        open(resume: sessionId != nil)
    }

    func stop() {
        stopped = true
        heartbeat?.cancel()
        heartbeat = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    /// 앱이 다시 앞으로 왔을 때: 연결이 죽었으면 다시 붙음
    func ensureConnected() {
        guard !stopped else { return start() }
        if task == nil || task?.state != .running { reconnect(resume: true) }
    }

    // MARK: 연결

    private func open(resume: Bool) {
        let base = (resume ? resumeURL : nil) ?? "wss://gateway.discord.gg"
        var comps = URLComponents(string: base)!
        comps.path = "/"
        comps.queryItems = [URLQueryItem(name: "encoding", value: "json"), URLQueryItem(name: "v", value: "9")]
        var req = URLRequest(url: comps.url!)
        req.setValue(session.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://discord.com", forHTTPHeaderField: "Origin")

        let t = urlSession.webSocketTask(with: req)
        // 사용자 계정의 READY는 수 MB가 될 수 있음 (기본 한도 1MB)
        t.maximumMessageSize = 64 << 20
        task = t
        ackReceived = true
        if !resume { seq = nil; sessionId = nil }
        emit(.state(.connecting))
        t.resume()
        Task { await self.receiveLoop(t) }
    }

    private func reconnect(resume: Bool) {
        heartbeat?.cancel()
        heartbeat = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        guard !stopped else { return }
        open(resume: resume && sessionId != nil)
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask) async {
        while !stopped, task === t {
            do {
                let message = try await t.receive()
                let data: Data
                switch message {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                handle(data)
            } catch {
                guard task === t else { return }
                connectionLost(closeCode: t.closeCode.rawValue)
                return
            }
        }
    }

    private func connectionLost(closeCode: Int) {
        heartbeat?.cancel()
        heartbeat = nil
        task = nil
        guard !stopped else { return }

        switch closeCode {
        case 4004:
            stopped = true
            emit(.state(.failed("로그인이 만료됐습니다. 다시 로그인해 주세요.")))
            return
        case 4010, 4011, 4012, 4013, 4014:
            stopped = true
            emit(.state(.failed("게이트웨이가 연결을 거부했습니다 (\(closeCode)).")))
            return
        case 4007, 4009:
            sessionId = nil   // 이어받기 불가 → 새로 접속
        default:
            break
        }

        // 지수 백오프 (1, 2, 4 … 최대 60초) + 흔들기
        attempt += 1
        let delay = min(60, 1 << min(attempt - 1, 6)) + Int.random(in: 0...2)
        emit(.state(.waiting(retryIn: delay)))
        Task {
            try? await Task.sleep(for: .seconds(delay))
            await self.retryAfterWait()
        }
    }

    private func retryAfterWait() {
        guard !stopped, task == nil else { return }
        open(resume: sessionId != nil)
    }

    // MARK: 수신 처리

    private struct Frame: Decodable {
        let op: Int
        let t: String?
        let s: Int?
    }

    private struct Envelope<T: Decodable>: Decodable {
        let d: T
    }

    private struct Hello: Decodable {
        let heartbeatInterval: Int
    }

    private func handle(_ data: Data) {
        guard let frame = try? DAJSON.decoder.decode(Frame.self, from: data) else { return }
        if let s = frame.s { seq = s }

        switch frame.op {
        case 10: // Hello
            if let hello = try? DAJSON.decoder.decode(Envelope<Hello>.self, from: data).d {
                heartbeatInterval = .milliseconds(hello.heartbeatInterval)
            }
            startHeartbeat()
            if sessionId != nil { sendResume() } else { sendIdentify() }
        case 11: // 하트비트 응답
            ackReceived = true
        case 1: // 서버가 하트비트를 요청
            sendHeartbeat()
        case 7: // 다시 접속하라
            reconnect(resume: true)
        case 9: // 세션 무효
            let resumable = (try? DAJSON.decoder.decode(Envelope<Bool>.self, from: data).d) ?? false
            if !resumable { sessionId = nil; seq = nil }
            Task {
                try? await Task.sleep(for: .seconds(Double.random(in: 1...5)))
                await self.afterInvalidSession(resumable: resumable)
            }
        case 0:
            dispatch(frame.t ?? "", data)
        default:
            break
        }
    }

    private func afterInvalidSession(resumable: Bool) {
        guard !stopped else { return }
        if resumable { sendResume() } else { sendIdentify() }
    }

    private func dispatch(_ type: String, _ data: Data) {
        func body<T: Decodable>(_: T.Type) -> T? {
            try? DAJSON.decoder.decode(Envelope<T>.self, from: data).d
        }

        switch type {
        case "READY":
            guard let ready = body(DAReady.self) else { return }
            sessionId = ready.sessionId
            resumeURL = ready.resumeGatewayUrl
            attempt = 0
            emit(.ready(ready))
            emit(.state(.connected))
        case "RESUMED":
            attempt = 0
            emit(.state(.connected))
        case "READY_SUPPLEMENTAL":
            if let v = body(DAReadySupplemental.self) { emit(.readySupplemental(v)) }
        case "GUILD_CREATE":
            if let v = body(DAGuild.self) { emit(.guildCreate(v)) }
        case "MESSAGE_CREATE":
            if let v = body(DAMessage.self) { emit(.messageCreate(v)) }
        case "MESSAGE_UPDATE":
            // 수정 이벤트는 일부 필드만 올 수 있음 → 읽을 수 있을 때만 반영
            if let v = body(DAMessage.self) { emit(.messageUpdate(v)) }
        case "MESSAGE_DELETE":
            if let v = body(DAMessageDelete.self) { emit(.messageDelete(v)) }
        case "PRESENCE_UPDATE":
            if let v = body(DAPresence.self) { emit(.presence(v)) }
        case "RELATIONSHIP_ADD", "RELATIONSHIP_UPDATE":
            if let v = body(DARelationship.self) { emit(.relationshipAdd(v)) }
        case "RELATIONSHIP_REMOVE":
            if let v = body(DARelationshipRemove.self) { emit(.relationshipRemove(v.id)) }
        case "CHANNEL_CREATE":
            if let v = body(DAChannel.self) { emit(.channelCreate(v)) }
        case "CHANNEL_UPDATE":
            if let v = body(DAChannel.self) { emit(.channelUpdate(v)) }
        case "CHANNEL_DELETE":
            if let v = body(DAChannelDelete.self) { emit(.channelDelete(v)) }
        case "GUILD_MEMBER_UPDATE":
            if let v = body(DAMemberUpdate.self) { emit(.memberUpdate(v)) }
        case "GUILD_ROLE_CREATE", "GUILD_ROLE_UPDATE":
            if let v = body(DARoleEvent.self) { emit(.roleUpdate(v)) }
        case "GUILD_ROLE_DELETE":
            if let v = body(DARoleDelete.self) { emit(.roleDelete(v)) }
        case "MESSAGE_REACTION_ADD":
            if let v = body(DAReactionEvent.self) { emit(.reactionAdd(v)) }
        case "MESSAGE_REACTION_REMOVE":
            if let v = body(DAReactionEvent.self) { emit(.reactionRemove(v)) }
        case "TYPING_START":
            if let v = body(DATypingEvent.self) { emit(.typing(v)) }
        case "MESSAGE_ACK":
            if let v = body(DAMessageAck.self) { emit(.messageAck(v)) }
        default:
            break
        }
    }

    // MARK: 보내기

    private func startHeartbeat() {
        heartbeat?.cancel()
        let interval = heartbeatInterval
        heartbeat = Task {
            // 첫 하트비트는 간격 × 0~1 사이 무작위 시점 (공식 규칙)
            try? await Task.sleep(for: interval * Double.random(in: 0...1))
            while !Task.isCancelled {
                guard await self.beat() else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// 이전 하트비트 응답이 없으면 연결이 죽은 것으로 보고 다시 접속
    private func beat() -> Bool {
        guard !stopped, task != nil else { return false }
        if !ackReceived {
            reconnect(resume: true)
            return false
        }
        ackReceived = false
        sendHeartbeat()
        return true
    }

    private func sendHeartbeat() {
        send(["op": 1, "d": seq.map { $0 as Any } ?? NSNull()])
    }

    private func sendIdentify() {
        send([
            "op": 2,
            "d": [
                "token": session.token,
                "capabilities": 0,
                "properties": session.properties,
                "presence": presence.payload,
                "compress": false,
                "client_state": ["guild_versions": [String: Any]()],
            ] as [String: Any],
        ])
    }

    /// 내 상태 바꾸기 (op 3)
    func updatePresence(_ presence: Presence) {
        self.presence = presence
        send(["op": 3, "d": presence.payload])
    }

    private func sendResume() {
        guard let sessionId else { return sendIdentify() }
        send(["op": 6, "d": ["token": session.token, "session_id": sessionId, "seq": seq ?? 0] as [String: Any]])
    }

    private func send(_ object: [String: Any]) {
        guard let task,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func emit(_ event: Event) {
        // 순서를 지키도록 메인 큐에 차례로 넣음
        let handler = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { handler(event) } }
    }
}
