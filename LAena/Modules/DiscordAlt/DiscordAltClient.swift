import Foundation
import Observation

/// 부계정 디스코드의 상태 전체 (로그인, 서버·채널·DM·친구·메시지).
@MainActor
@Observable
final class DiscordAltClient {
    enum Status: Equatable {
        case loggedOut
        case connecting
        case connected
        case waiting(Int)
        case failed(String)
    }

    private(set) var session: DASession?
    private(set) var status: Status = .loggedOut

    private(set) var me: DAUser?
    private(set) var guilds: [DAGuild] = []
    private(set) var channelsByGuild: [String: [DAChannel]] = [:]
    private(set) var privateChannels: [DAChannel] = []
    private(set) var relationships: [DARelationship] = []
    private(set) var presences: [String: DAPresence] = [:]
    /// 채널별 메시지 (오래된 것 → 최신)
    private(set) var messages: [String: [DAMessage]] = [:]
    /// 더 이전 메시지가 없는 채널
    private(set) var reachedStart: Set<String> = []

    /// 알고 있는 사용자 (READY·프로필에서 모음)
    private(set) var users: [String: DAUser] = [:]

    private var gateway: DAGateway?
    private var profiles: [String: DAProfile] = [:]

    init() {
        session = DASession.load()
    }

    var rest: DARest? { session.map(DARest.init) }

    // MARK: 로그인

    func login(_ session: DASession) {
        self.session = session
        connect()
    }

    func logout() {
        disconnect()
        DASession.clear()
        session = nil
        me = nil
        guilds = []
        channelsByGuild = [:]
        privateChannels = []
        relationships = []
        presences = [:]
        messages = [:]
        reachedStart = []
        profiles = [:]
        status = .loggedOut
    }

    // MARK: 연결

    func connect() {
        guard let session else { return }
        if let gateway {
            Task { await gateway.ensureConnected() }
            return
        }
        let gw = DAGateway(session: session) { [weak self] event in self?.handle(event) }
        gateway = gw
        Task { await gw.start() }
    }

    func disconnect() {
        guard let gateway else { return }
        self.gateway = nil
        Task { await gateway.stop() }
    }

    private func handle(_ event: DAGateway.Event) {
        switch event {
        case .state(let s):
            switch s {
            case .connecting: if status != .connected { status = .connecting }
            case .connected: status = .connected
            case .waiting(let sec): status = .waiting(sec)
            case .failed(let message):
                status = .failed(message)
                gateway = nil
            }

        case .ready(let ready):
            me = ready.user
            for u in ready.users ?? [] { users[u.id] = u }
            for r in ready.relationships ?? [] { if let u = r.user { users[u.id] = u } }
            for c in ready.privateChannels ?? [] { for u in c.recipients ?? [] { users[u.id] = u } }
            guilds = (ready.guilds ?? []).filter { $0.unavailable != true }
            channelsByGuild = [:]
            for g in guilds { if let ch = g.channels { channelsByGuild[g.id] = ch } }
            privateChannels = (ready.privateChannels ?? []).map(filled)
            sortPrivateChannels()
            relationships = (ready.relationships ?? []).map(filled)
            for p in ready.presences ?? [] { if let id = p.id { presences[id] = p } }

        case .readySupplemental(let sup):
            for p in sup.mergedPresences?.friends ?? [] { if let id = p.id { presences[id] = p } }

        case .guildCreate(let guild):
            if let i = guilds.firstIndex(where: { $0.id == guild.id }) { guilds[i] = guild } else { guilds.append(guild) }
            if let ch = guild.channels { channelsByGuild[guild.id] = ch }

        case .messageCreate(let m):
            if var list = messages[m.channelId] {
                // 내가 보낸 메시지는 nonce로 임시 메시지를 대체
                if let nonce = m.nonce?.stringValue, let i = list.firstIndex(where: { $0.nonce?.stringValue == nonce }) {
                    list[i] = m
                } else if !list.contains(where: { $0.id == m.id }) {
                    list.append(m)
                }
                messages[m.channelId] = list
            }
            if let i = privateChannels.firstIndex(where: { $0.id == m.channelId }) {
                privateChannels[i].lastMessageId = m.id
                sortPrivateChannels()
            }

        case .messageUpdate(let m):
            if let i = messages[m.channelId]?.firstIndex(where: { $0.id == m.id }) {
                messages[m.channelId]?[i] = m
            }

        case .messageDelete(let d):
            messages[d.channelId]?.removeAll { $0.id == d.id }

        case .presence(let p):
            if let id = p.id { presences[id] = p }

        case .relationshipAdd(let incoming):
            let r = filled(incoming)
            if let u = r.user { users[u.id] = u }
            if let i = relationships.firstIndex(where: { $0.id == r.id }) {
                // 업데이트 이벤트에는 user가 빠져 있을 수 있음
                var merged = r
                if merged.user == nil { merged.user = relationships[i].user }
                relationships[i] = merged
            } else {
                relationships.append(r)
            }

        case .relationshipRemove(let id):
            relationships.removeAll { $0.id == id }

        case .channelCreate(let incoming):
            let ch = filled(incoming)
            if ch.guildId == nil {
                if !privateChannels.contains(where: { $0.id == ch.id }) { privateChannels.insert(ch, at: 0) }
            } else if let gid = ch.guildId {
                channelsByGuild[gid, default: []].append(ch)
            }
        }
    }

    /// ID만 온 친구 정보를 사용자 목록에서 채움
    private func filled(_ r: DARelationship) -> DARelationship {
        var r = r
        if r.user == nil { r.user = users[r.userId ?? r.id] }
        return r
    }

    /// ID만 온 DM 상대 정보를 사용자 목록에서 채움
    private func filled(_ c: DAChannel) -> DAChannel {
        var c = c
        if (c.recipients ?? []).isEmpty, let ids = c.recipientIds {
            c.recipients = ids.compactMap { users[$0] }
        }
        return c
    }

    private func sortPrivateChannels() {
        privateChannels.sort { (UInt64($0.lastMessageId ?? "") ?? 0) > (UInt64($1.lastMessageId ?? "") ?? 0) }
    }

    // MARK: 조회

    func guild(_ id: String) -> DAGuild? { guilds.first { $0.id == id } }

    func channel(_ id: String) -> DAChannel? {
        if let c = privateChannels.first(where: { $0.id == id }) { return c }
        for list in channelsByGuild.values { if let c = list.first(where: { $0.id == id }) { return c } }
        return nil
    }

    func onlineStatus(of userId: String) -> String { presences[userId]?.status ?? "offline" }

    func activity(of userId: String) -> String? {
        presences[userId]?.activities?.lazy.compactMap(\.summary).first
    }

    /// READY에 채널이 안 들어 있으면 REST로 가져옴
    func loadChannelsIfNeeded(guild id: String) async {
        guard channelsByGuild[id] == nil, let rest else { return }
        if let list: [DAChannel] = try? await rest.get("/guilds/\(id)/channels") {
            channelsByGuild[id] = list
        }
    }

    /// 처음 열 때는 최신 50개, `older`면 그 이전 50개
    func loadMessages(channel id: String, older: Bool = false) async throws {
        guard let rest else { return }
        var query = [URLQueryItem(name: "limit", value: "50")]
        if older {
            guard !reachedStart.contains(id), let first = messages[id]?.first else { return }
            query.append(URLQueryItem(name: "before", value: first.id))
        }
        let page: [DAMessage] = try await rest.get("/channels/\(id)/messages", query: query)
        let ascending = page.reversed()
        if page.count < 50 { reachedStart.insert(id) }
        if older {
            messages[id] = Array(ascending) + (messages[id] ?? [])
        } else {
            messages[id] = Array(ascending)
        }
    }

    func send(_ text: String, channel id: String, files: [DAUpload] = []) async throws {
        guard let rest, let me else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty || !files.isEmpty else { return }
        let nonce = DASnowflake.now()

        if !files.isEmpty {
            // 파일이 있으면 임시 메시지 없이 업로드가 끝난 뒤 표시
            let sent: DAMessage = try await rest.postMultipart("/channels/\(id)/messages", payload: [
                "content": content, "nonce": nonce, "tts": false, "flags": 0,
                "attachments": files.enumerated().map { ["id": $0.offset, "filename": $0.element.filename] as [String: Any] },
            ], files: files)
            if messages[id] != nil, !(messages[id]?.contains { $0.id == sent.id } ?? false) {
                messages[id]?.append(sent)
            }
            return
        }

        // 보내는 동안 바로 보이도록 임시 메시지
        let pending = DAMessage(id: nonce, channelId: id, content: content, author: me, nonce: .string(nonce))
        messages[id, default: []].append(pending)

        do {
            let sent: DAMessage = try await rest.post("/channels/\(id)/messages", body: [
                "content": content, "nonce": nonce, "tts": false, "flags": 0,
            ])
            if let i = messages[id]?.firstIndex(where: { $0.id == nonce || $0.id == sent.id }) {
                messages[id]?[i] = sent
            }
            messages[id] = dedupe(messages[id] ?? [])
        } catch {
            messages[id]?.removeAll { $0.id == nonce }
            throw error
        }
    }

    private func dedupe(_ list: [DAMessage]) -> [DAMessage] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    func profile(_ userId: String) async throws -> DAProfile {
        if let cached = profiles[userId] { return cached }
        guard let rest else { throw DAError.unauthorized }
        let p: DAProfile = try await rest.get("/users/\(userId)/profile", query: [
            URLQueryItem(name: "with_mutual_guilds", value: "true"),
        ])
        profiles[userId] = p
        users[userId] = p.user
        return p
    }

    /// 친구와의 DM 채널을 열거나 만듦
    func openDM(with userId: String) async throws -> DAChannel {
        if let existing = privateChannels.first(where: { $0.kind == .dm && $0.recipients?.first?.id == userId }) {
            return existing
        }
        guard let rest else { throw DAError.unauthorized }
        let ch: DAChannel = try await rest.post("/users/@me/channels", body: ["recipients": [userId]])
        if !privateChannels.contains(where: { $0.id == ch.id }) { privateChannels.insert(ch, at: 0) }
        return ch
    }

    func acceptFriend(_ userId: String) async throws {
        try await rest?.call("PUT", "/users/@me/relationships/\(userId)", body: [:])
    }

    func removeRelationship(_ userId: String) async throws {
        try await rest?.call("DELETE", "/users/@me/relationships/\(userId)")
        relationships.removeAll { $0.id == userId }
    }
}
