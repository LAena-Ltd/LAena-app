import Foundation
import Observation

/// 부계정 디스코드의 상태 전체 (로그인, 서버·채널·DM·친구·메시지·읽음·반응·입력 중).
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

    /// 채널별 읽음 위치
    struct ReadMark: Equatable {
        var lastRead: UInt64
        var mentions: Int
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

    /// 알고 있는 사용자 (READY·프로필·메시지에서 모음)
    private(set) var users: [String: DAUser] = [:]

    // 읽음·알림
    private(set) var readMarks: [String: ReadMark] = [:]
    private(set) var mutedGuilds: Set<String> = []
    private(set) var mutedChannels: Set<String> = []

    /// 채널 → (사용자 → 입력 중 표시가 끝나는 시각)
    private(set) var typing: [String: [String: Date]] = [:]

    /// 지금 화면에 띄운 채팅 (읽음 처리·알림 생략에 씀)
    var activeChannel: String?
    /// 앱이 앞에 있는지
    var appActive = true

    /// 알림을 눌러서 열어야 할 채팅
    var requestedChannel: String?

    /// 내 상태 (기기에 저장, 접속할 때마다 보냄)
    private(set) var myPresence: DAGateway.Presence

    private var gateway: DAGateway?
    private var profiles: [String: DAProfile] = [:]
    private var ackTasks: [String: Task<Void, Never>] = [:]
    private var lastTypingSent: [String: Date] = [:]

    private static let statusKey = "discordAlt.status"
    private static let customStatusKey = "discordAlt.customStatus"

    init() {
        session = DASession.load()
        let d = UserDefaults.standard
        myPresence = DAGateway.Presence(status: d.string(forKey: Self.statusKey) ?? "online",
                                        customStatus: d.string(forKey: Self.customStatusKey))
        DANotifier.shared.onOpen = { [weak self] channelId in self?.requestedChannel = channelId }
    }

    var rest: DARest? { session.map(DARest.init) }

    // MARK: 로그인

    func login(_ session: DASession) {
        self.session = session
        connect()
        DANotifier.shared.requestPermission()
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
        users = [:]
        readMarks = [:]
        mutedGuilds = []
        mutedChannels = []
        typing = [:]
        status = .loggedOut
    }

    // MARK: 연결

    func connect() {
        guard let session else { return }
        if let gateway {
            Task { await gateway.ensureConnected() }
            return
        }
        let gw = DAGateway(session: session, presence: myPresence) { [weak self] event in self?.handle(event) }
        gateway = gw
        Task { await gw.start() }
    }

    func disconnect() {
        guard let gateway else { return }
        self.gateway = nil
        Task { await gateway.stop() }
    }

    func setPresence(status: String, customStatus: String?) {
        let text = customStatus?.trimmingCharacters(in: .whitespacesAndNewlines)
        myPresence = DAGateway.Presence(status: status, customStatus: (text?.isEmpty ?? true) ? nil : text)
        UserDefaults.standard.set(myPresence.status, forKey: Self.statusKey)
        UserDefaults.standard.set(myPresence.customStatus, forKey: Self.customStatusKey)
        let p = myPresence
        Task { await gateway?.updatePresence(p) }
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

            readMarks = [:]
            for r in ready.readState?.items ?? [] {
                readMarks[r.id] = ReadMark(lastRead: UInt64(r.lastMessageId?.value ?? "") ?? 0, mentions: r.mentionCount ?? 0)
            }
            mutedGuilds = []
            mutedChannels = []
            for s in ready.userGuildSettings?.items ?? [] {
                if s.muted == true, let gid = s.guildId { mutedGuilds.insert(gid) }
                for o in s.channelOverrides ?? [] where o.muted == true { mutedChannels.insert(o.channelId) }
            }

        case .readySupplemental(let sup):
            for p in sup.mergedPresences?.friends ?? [] { if let id = p.id { presences[id] = p } }

        case .guildCreate(let guild):
            if let i = guilds.firstIndex(where: { $0.id == guild.id }) { guilds[i] = guild } else { guilds.append(guild) }
            if let ch = guild.channels { channelsByGuild[guild.id] = ch }

        case .messageCreate(let m):
            received(m)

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

        case .reactionAdd(let e):
            applyReaction(channel: e.channelId, message: e.messageId, emoji: e.emoji, isMe: e.userId == me?.id, add: true)

        case .reactionRemove(let e):
            applyReaction(channel: e.channelId, message: e.messageId, emoji: e.emoji, isMe: e.userId == me?.id, add: false)

        case .typing(let e):
            guard e.userId != me?.id else { return }
            if let u = e.member?.user { users[u.id] = u }
            typing[e.channelId, default: [:]][e.userId] = Date().addingTimeInterval(10)

        case .messageAck(let e):
            // 다른 기기(공식 앱)에서 읽은 것도 반영
            if let v = UInt64(e.messageId), v >= (readMarks[e.channelId]?.lastRead ?? 0) {
                readMarks[e.channelId] = ReadMark(lastRead: v, mentions: 0)
            }
        }
    }

    /// 새 메시지: 목록에 넣고, 안 읽음·멘션·알림·읽음 처리
    private func received(_ m: DAMessage) {
        if let a = m.author { users[a.id] = a; typing[m.channelId]?[a.id] = nil }

        if var list = messages[m.channelId] {
            // 내가 보낸 메시지는 nonce로 임시 메시지를 대체
            if let nonce = m.nonce?.stringValue, let i = list.firstIndex(where: { $0.nonce?.stringValue == nonce }) {
                list[i] = m
            } else if !list.contains(where: { $0.id == m.id }) {
                list.append(m)
            }
            messages[m.channelId] = list
        }
        setLastMessage(m.id, channel: m.channelId, guild: m.guildId)

        let mine = m.author?.id == me?.id
        if mine {
            markRead(channel: m.channelId, upTo: m.id)
            return
        }

        let viewing = appActive && activeChannel == m.channelId
        if viewing {
            ack(channel: m.channelId)
            return
        }

        if mentionsMe(m) {
            var mark = readMarks[m.channelId] ?? ReadMark(lastRead: 0, mentions: 0)
            mark.mentions += 1
            readMarks[m.channelId] = mark
            let ch = channel(m.channelId)
            DANotifier.shared.post(message: m, channelTitle: notificationTitle(ch), guildName: m.guildId.flatMap { guild($0)?.displayName })
        }
    }

    /// DM이거나 나를 불렀거나 @everyone (서버가 음소거면 @everyone은 제외)
    private func mentionsMe(_ m: DAMessage) -> Bool {
        guard let me else { return false }
        if m.guildId == nil { return !mutedChannels.contains(m.channelId) }
        if m.mentions?.contains(where: { $0.id == me.id }) == true { return true }
        if m.referencedMessage?.author?.id == me.id, m.mentions?.contains(where: { $0.id == me.id }) == true { return true }
        if m.mentionEveryone == true, let gid = m.guildId, !mutedGuilds.contains(gid), !mutedChannels.contains(m.channelId) { return true }
        return false
    }

    private func notificationTitle(_ ch: DAChannel?) -> String {
        guard let ch else { return "디스코드" }
        switch ch.kind {
        case .dm, .groupDM: return ch.title
        default: return "#" + ch.title
        }
    }

    private func setLastMessage(_ id: String, channel cid: String, guild gid: String?) {
        if let gid, let i = channelsByGuild[gid]?.firstIndex(where: { $0.id == cid }) {
            channelsByGuild[gid]?[i].lastMessageId = id
        } else if let i = privateChannels.firstIndex(where: { $0.id == cid }) {
            privateChannels[i].lastMessageId = id
            sortPrivateChannels()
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

    func onlineStatus(of userId: String) -> String {
        if userId == me?.id { return status == .connected ? (myPresence.status == "invisible" ? "offline" : myPresence.status) : "offline" }
        return presences[userId]?.status ?? "offline"
    }

    func activity(of userId: String) -> String? {
        if userId == me?.id { return myPresence.customStatus }
        return presences[userId]?.activities?.lazy.compactMap(\.summary).first
    }

    /// 서버별 커스텀 이모지 (이모지 고르기 화면)
    var customEmojiGroups: [(guild: DAGuild, emojis: [DAEmoji])] {
        guilds.compactMap { g in
            guard let e = g.emojis, !e.isEmpty else { return nil }
            return (g, e)
        }
    }

    // MARK: 안 읽음

    func isMuted(_ ch: DAChannel) -> Bool {
        mutedChannels.contains(ch.id) || (ch.guildId.map { mutedGuilds.contains($0) } ?? false)
    }

    /// 읽음 기록이 없는 채널은 읽은 것으로 봄 (큰 서버에서 전부 안 읽음으로 뜨지 않게)
    func isUnread(_ ch: DAChannel) -> Bool {
        guard ch.isTextLike, !isMuted(ch), let last = UInt64(ch.lastMessageId ?? ""), let mark = readMarks[ch.id] else { return false }
        return last > mark.lastRead
    }

    func mentionCount(_ channelId: String) -> Int { readMarks[channelId]?.mentions ?? 0 }

    func guildBadge(_ guildId: String) -> (unread: Bool, mentions: Int) {
        let list = channelsByGuild[guildId] ?? []
        let mentions = list.reduce(0) { $0 + mentionCount($1.id) }
        let unread = !mutedGuilds.contains(guildId) && list.contains(where: isUnread)
        return (unread, mentions)
    }

    var directMessageMentions: Int { privateChannels.reduce(0) { $0 + mentionCount($1.id) } }

    /// LAena 탭 배지
    var totalMentions: Int {
        readMarks.values.reduce(0) { $0 + $1.mentions }
    }

    /// 채팅을 열었거나 새 메시지가 왔을 때 읽음 처리 (잠깐 모았다 한 번에 보냄)
    func ack(channel id: String) {
        guard let ch = channel(id), let lastId = ch.lastMessageId ?? messages[id]?.last?.id else { return }
        let last = UInt64(lastId) ?? 0
        let mark = readMarks[id]
        guard mark == nil || last > mark!.lastRead || mark!.mentions > 0 else { return }
        markRead(channel: id, upTo: lastId)

        ackTasks[id]?.cancel()
        ackTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let rest = self?.rest else { return }
            try? await rest.call("POST", "/channels/\(id)/messages/\(lastId)/ack", body: ["token": NSNull()])
        }
    }

    private func markRead(channel id: String, upTo messageId: String) {
        let v = UInt64(messageId) ?? 0
        readMarks[id] = ReadMark(lastRead: max(v, readMarks[id]?.lastRead ?? 0), mentions: 0)
        DANotifier.shared.clear(channel: id)
    }

    // MARK: 입력 중

    func typingNames(in channelId: String, now: Date) -> [String] {
        (typing[channelId] ?? [:])
            .filter { $0.value > now }
            .compactMap { users[$0.key]?.displayName }
            .sorted()
    }

    /// 입력하는 동안 9초마다 한 번만 보냄 (공식 클라이언트와 같은 간격)
    func sendTyping(channel id: String) {
        let now = Date()
        if let last = lastTypingSent[id], now.timeIntervalSince(last) < 9 { return }
        lastTypingSent[id] = now
        Task { try? await rest?.call("POST", "/channels/\(id)/typing") }
    }

    // MARK: 메시지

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
        for m in page { if let a = m.author { users[a.id] = a } }
        let ascending = page.reversed()
        if page.count < 50 { reachedStart.insert(id) }
        if older {
            messages[id] = Array(ascending) + (messages[id] ?? [])
        } else {
            messages[id] = Array(ascending)
            if let last = page.first?.id, channel(id)?.lastMessageId == nil {
                setLastMessage(last, channel: id, guild: channel(id)?.guildId)
            }
        }
    }

    func send(_ text: String, channel id: String, files: [DAUpload] = [],
              replyTo reply: DAMessage? = nil, mentionReplied: Bool = true) async throws {
        guard let rest, let me else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty || !files.isEmpty else { return }
        let nonce = DASnowflake.now()

        var payload: [String: Any] = ["content": content, "nonce": nonce, "tts": false, "flags": 0]
        if let reply {
            var ref: [String: Any] = ["message_id": reply.id, "channel_id": id]
            if let g = channel(id)?.guildId { ref["guild_id"] = g }
            payload["message_reference"] = ref
            payload["allowed_mentions"] = ["parse": ["users", "roles", "everyone"], "replied_user": mentionReplied]
        }

        if !files.isEmpty {
            // 파일이 있으면 임시 메시지 없이 업로드가 끝난 뒤 표시
            payload["attachments"] = files.enumerated().map { ["id": $0.offset, "filename": $0.element.filename] as [String: Any] }
            let sent: DAMessage = try await rest.postMultipart("/channels/\(id)/messages", payload: payload, files: files)
            if messages[id] != nil, !(messages[id]?.contains { $0.id == sent.id } ?? false) {
                messages[id]?.append(sent)
            }
            return
        }

        // 보내는 동안 바로 보이도록 임시 메시지
        var pending = DAMessage(id: nonce, channelId: id, content: content, author: me, nonce: .string(nonce))
        if let reply {
            pending.type = 19
            pending.referencedMessage = DAReplyPreview(id: reply.id, content: reply.content, author: reply.author,
                                                       attachments: reply.attachments, mentions: reply.mentions)
        }
        messages[id, default: []].append(pending)

        do {
            let sent: DAMessage = try await rest.post("/channels/\(id)/messages", body: payload)
            if let i = messages[id]?.firstIndex(where: { $0.id == nonce || $0.id == sent.id }) {
                messages[id]?[i] = sent
            }
            messages[id] = dedupe(messages[id] ?? [])
        } catch {
            messages[id]?.removeAll { $0.id == nonce }
            throw error
        }
    }

    func edit(_ message: DAMessage, to text: String) async throws {
        guard let rest else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content != message.content else { return }
        let updated: DAMessage = try await rest.json("PATCH", "/channels/\(message.channelId)/messages/\(message.id)",
                                                     body: ["content": content])
        if let i = messages[message.channelId]?.firstIndex(where: { $0.id == message.id }) {
            messages[message.channelId]?[i] = updated
        }
    }

    func delete(_ message: DAMessage) async throws {
        try await rest?.call("DELETE", "/channels/\(message.channelId)/messages/\(message.id)")
        messages[message.channelId]?.removeAll { $0.id == message.id }
    }

    private func dedupe(_ list: [DAMessage]) -> [DAMessage] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    // MARK: 반응

    /// 내 반응을 달거나 뗌 (화면에 먼저 반영하고 실패하면 되돌림)
    func toggleReaction(_ emoji: DAEmoji, on message: DAMessage) async throws {
        guard let rest else { return }
        let mine = message.reactions?.first(where: { $0.emoji.key == emoji.key })?.me ?? false
        let path = "/channels/\(message.channelId)/messages/\(message.id)/reactions/\(emoji.apiValue)/@me"
        applyReaction(channel: message.channelId, message: message.id, emoji: emoji, isMe: true, add: !mine)
        do {
            if mine {
                try await rest.call("DELETE", path)
            } else {
                try await rest.call("PUT", path + "?location=Message&type=0")
            }
        } catch {
            applyReaction(channel: message.channelId, message: message.id, emoji: emoji, isMe: true, add: mine)
            throw error
        }
    }

    private func applyReaction(channel cid: String, message mid: String, emoji: DAEmoji, isMe: Bool, add: Bool) {
        guard let i = messages[cid]?.firstIndex(where: { $0.id == mid }) else { return }
        var list = messages[cid]![i].reactions ?? []
        if let r = list.firstIndex(where: { $0.emoji.key == emoji.key }) {
            if add {
                if isMe && list[r].me { return }   // 이미 반영됨 (내가 먼저 반영한 뒤 오는 이벤트)
                list[r].count += 1
                if isMe { list[r].me = true }
            } else {
                if isMe && !list[r].me { return }
                list[r].count -= 1
                if isMe { list[r].me = false }
                if list[r].count <= 0 { list.remove(at: r) }
            }
        } else if add {
            list.append(DAReaction(emoji: emoji, count: 1, me: isMe))
        }
        messages[cid]![i].reactions = list
    }

    // MARK: 사람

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
