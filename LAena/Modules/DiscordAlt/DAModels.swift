import Foundation

// Discord API 데이터 모델 (필요한 필드만).
// JSON은 snake_case → camelCase 변환으로 디코딩합니다 (`DAJSON.decoder`).
// 서버 응답 형식이 바뀌어도 깨지지 않도록 거의 모든 필드를 옵셔널로 둡니다.

enum DAJSON {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
}

/// 배열에서 읽을 수 없는 항목은 건너뜀 (메시지 하나의 형식 때문에 대화 전체가 안 보이지 않게)
struct DALossyArray<Element: Decodable>: Decodable {
    var elements: [Element]
    /// 서버가 보낸 원래 개수 (건너뛴 것 포함)
    var total: Int

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [Element] = []
        var count = 0
        while !c.isAtEnd {
            count += 1
            if let e = try? c.decode(Element.self) {
                out.append(e)
            } else {
                _ = try? c.decode(DASkip.self)
            }
        }
        elements = out
        total = count
    }

    private struct DASkip: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

enum DACDN {
    static let base = "https://cdn.discordapp.com"

    /// 해시가 `a_`로 시작하면 움직이는 이미지
    static func url(_ path: String, hash: String, size: Int) -> URL? {
        let ext = hash.hasPrefix("a_") ? "gif" : "png"
        return URL(string: "\(base)/\(path)/\(hash).\(ext)?size=\(validSize(size))")
    }

    /// CDN은 정해진 크기만 받음 (120 같은 값은 400 오류) → 2의 거듭제곱으로 올림
    static func validSize(_ size: Int) -> Int {
        var s = 16
        while s < size && s < 4096 { s *= 2 }
        return s
    }
}

/// Discord ID(snowflake)에서 만든 시각
enum DASnowflake {
    static let epoch: UInt64 = 1_420_070_400_000

    static func date(_ id: String) -> Date {
        guard let v = UInt64(id) else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval((v >> 22) + epoch) / 1000)
    }

    /// 메시지 전송용 nonce
    static func now() -> String {
        let ms = UInt64(Date().timeIntervalSince1970 * 1000)
        return String((ms - epoch) << 22)
    }
}

// MARK: - 사용자

struct DAUser: Codable, Identifiable, Hashable {
    let id: String
    var username: String
    var globalName: String?
    var avatar: String?
    var discriminator: String?
    var banner: String?
    var accentColor: Int?
    var bot: Bool?

    var displayName: String { globalName?.isEmpty == false ? globalName! : username }

    func avatarURL(size: Int = 128) -> URL? {
        if let avatar { return DACDN.url("avatars/\(id)", hash: avatar, size: size) }
        let index = ((UInt64(id) ?? 0) >> 22) % 6
        return URL(string: "\(DACDN.base)/embed/avatars/\(index).png")
    }

    func bannerURL(size: Int = 600) -> URL? {
        banner.flatMap { DACDN.url("banners/\(id)", hash: $0, size: size) }
    }
}

// MARK: - 서버

struct DAGuild: Codable, Identifiable, Hashable {
    let id: String
    var name: String?
    var icon: String?
    var banner: String?
    var splash: String?
    var description: String?
    var premiumTier: Int?
    var channels: [DAChannel]?
    var emojis: [DAEmoji]?
    var unavailable: Bool?
    var ownerId: String?
    /// 역할과 권한 (보기 권한이 없는 채널을 거르는 데 씀)
    var roles: [DARole]?
    /// READY·GUILD_CREATE에 들어 있는 멤버 (내 역할만 꺼내고 비움)
    var members: [DAGuildMember]?

    var displayName: String { name ?? "알 수 없는 서버" }

    func iconURL(size: Int = 128) -> URL? {
        icon.flatMap { DACDN.url("icons/\(id)", hash: $0, size: size) }
    }

    /// 배너가 없으면 초대 화면 배경(splash)
    func bannerURL(size: Int = 600) -> URL? {
        if let banner { return DACDN.url("banners/\(id)", hash: banner, size: size) }
        if let splash { return URL(string: "\(DACDN.base)/splashes/\(id)/\(splash).png?size=\(DACDN.validSize(size))") }
        return nil
    }

    /// 아이콘이 없을 때 쓰는 머리글자
    var initials: String {
        displayName.split(separator: " ").prefix(3).compactMap(\.first).map(String.init).joined()
    }
}

// MARK: - 채널

struct DAChannel: Codable, Identifiable, Hashable {
    let id: String
    var type: Int
    var name: String?
    var position: Int?
    var parentId: String?
    var guildId: String?
    var topic: String?
    var recipients: [DAUser]?
    /// 새 형식의 READY에서는 사용자 대신 ID만 옴 (`DAReady.users`에서 찾음)
    var recipientIds: [String]?
    var lastMessageId: String?
    var icon: String?
    /// 채널별 권한 덮어쓰기 (역할·멤버별 허용/거부)
    var permissionOverwrites: [DAOverwrite]?

    enum Kind {
        case text, dm, voice, groupDM, category, announcement, stage, forum, thread, other
    }

    var kind: Kind {
        switch type {
        case 0: .text
        case 1: .dm
        case 2: .voice
        case 3: .groupDM
        case 4: .category
        case 5: .announcement
        case 10, 11, 12: .thread
        case 13: .stage
        case 15, 16: .forum
        default: .other
        }
    }

    /// 채팅 화면을 열 수 있는 채널
    var isTextLike: Bool { [.text, .dm, .groupDM, .announcement, .thread].contains(kind) }

    var symbol: String {
        switch kind {
        case .text: "number"
        case .announcement: "megaphone"
        case .voice: "speaker.wave.2"
        case .stage: "dot.radiowaves.left.and.right"
        case .forum: "bubble.left.and.text.bubble.right"
        case .thread: "text.bubble"
        case .dm: "at"
        case .groupDM: "person.2"
        case .category: "folder"
        case .other: "questionmark"
        }
    }

    /// DM이면 상대 이름, 그룹 DM이면 이름이나 참가자 목록
    var title: String {
        if let name, !name.isEmpty { return name }
        let names = (recipients ?? []).map(\.displayName)
        return names.isEmpty ? "이름 없음" : names.joined(separator: ", ")
    }
}

// MARK: - 권한 (보기 권한이 없는 채널 거르기)

/// 권한 비트. 큰 수라 문자열로 옴 (예전 형식은 숫자). 64비트를 넘는 자리는 버림
struct DAPermissionBits: Codable, Hashable {
    var value: UInt64

    init(_ value: UInt64) { self.value = value }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            var v: UInt64 = 0
            for ch in s.utf8 where (48...57).contains(ch) { v = v &* 10 &+ UInt64(ch - 48) }
            value = v
        } else {
            value = (try? c.decode(UInt64.self)) ?? 0
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(String(value))
    }
}

struct DARole: Codable, Hashable, Identifiable {
    let id: String
    var permissions: DAPermissionBits?
}

/// 채널 권한 덮어쓰기. type은 0 = 역할, 1 = 멤버 (예전 형식은 "role"/"member")
struct DAOverwrite: Codable, Hashable {
    var id: String
    var isMember: Bool
    var allow: UInt64
    var deny: UInt64

    private enum CodingKeys: String, CodingKey { case id, type, allow, deny }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(DAFlexibleID.self, forKey: .id).value
        if let n = try? c.decode(Int.self, forKey: .type) {
            isMember = n == 1
        } else {
            isMember = (try? c.decode(String.self, forKey: .type)) == "member"
        }
        allow = (try? c.decode(DAPermissionBits.self, forKey: .allow))?.value ?? 0
        deny = (try? c.decode(DAPermissionBits.self, forKey: .deny))?.value ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(isMember ? 1 : 0, forKey: .type)
        try c.encode(String(allow), forKey: .allow)
        try c.encode(String(deny), forKey: .deny)
    }
}

/// 서버 멤버 중 권한 계산에 필요한 부분 (READY의 merged_members는 user 대신 user_id)
struct DAGuildMember: Codable, Hashable {
    var user: DAUser?
    var userId: String?
    var roles: [String]?

    var id: String? { user?.id ?? userId }

    private enum CodingKeys: String, CodingKey { case user, userId, roles }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try? c.decode(DAUser.self, forKey: .user)
        userId = try? c.decode(String.self, forKey: .userId)
        roles = try? c.decode([String].self, forKey: .roles)
    }
}

/// 공식 앱처럼 볼 권한(VIEW_CHANNEL)이 없는 채널은 목록에 넣지 않음
enum DAPermissions {
    static let administrator: UInt64 = 1 << 3
    static let viewChannel: UInt64 = 1 << 10

    /// 역할 정보가 없으면 거르지 않고 그대로 돌려줌
    static func visible(_ channels: [DAChannel], in guild: DAGuild, userId: String, roles: [String]) -> [DAChannel] {
        guard guild.ownerId != userId, let guildRoles = guild.roles,
              let everyone = guildRoles.first(where: { $0.id == guild.id }) else { return channels }
        let mine = Set(roles)
        var base = everyone.permissions?.value ?? 0
        for role in guildRoles where mine.contains(role.id) { base |= role.permissions?.value ?? 0 }
        if base & administrator != 0 { return channels }

        func canView(_ ch: DAChannel) -> Bool {
            permissions(of: ch, base: base, guildId: guild.id, userId: userId, roles: mine) & viewChannel != 0
        }

        var shown = Set<String>()
        for ch in channels where ch.kind != .category && ch.kind != .thread && canView(ch) {
            shown.insert(ch.id)
        }
        // 스레드는 부모 채널을 따름
        let known = Set(channels.map(\.id))
        for ch in channels where ch.kind == .thread {
            if let parent = ch.parentId, known.contains(parent) {
                if shown.contains(parent) { shown.insert(ch.id) }
            } else {
                shown.insert(ch.id)
            }
        }
        // 카테고리는 볼 수 있는 채널이 하나라도 들어 있거나 그 자체를 볼 수 있으면
        let usedParents = Set(channels.filter { shown.contains($0.id) }.compactMap(\.parentId))
        for ch in channels where ch.kind == .category && (usedParents.contains(ch.id) || canView(ch)) {
            shown.insert(ch.id)
        }
        return channels.filter { shown.contains($0.id) }
    }

    /// 서버 권한에 채널 덮어쓰기를 @everyone → 역할 → 나 순서로 적용 (Discord 규칙)
    static func permissions(of ch: DAChannel, base: UInt64, guildId: String, userId: String, roles: Set<String>) -> UInt64 {
        var p = base
        let overwrites = ch.permissionOverwrites ?? []
        if let everyone = overwrites.first(where: { !$0.isMember && $0.id == guildId }) {
            p &= ~everyone.deny
            p |= everyone.allow
        }
        var allow: UInt64 = 0
        var deny: UInt64 = 0
        for o in overwrites where !o.isMember && o.id != guildId && roles.contains(o.id) {
            allow |= o.allow
            deny |= o.deny
        }
        p &= ~deny
        p |= allow
        if let member = overwrites.first(where: { $0.isMember && $0.id == userId }) {
            p &= ~member.deny
            p |= member.allow
        }
        return p
    }
}

// MARK: - 메시지

struct DAMessage: Codable, Identifiable, Hashable {
    let id: String
    var channelId: String
    var guildId: String?
    var content: String?
    var author: DAUser?
    var editedTimestamp: String?
    var attachments: [DAAttachment]?
    var embeds: [DAEmbed]?
    var mentions: [DAUser]?
    var stickerItems: [DAStickerItem]?
    var type: Int?
    var nonce: DANonce?
    var reactions: [DAReaction]?
    var mentionEveryone: Bool?
    var messageReference: DAMessageReference?
    /// 답장한 원래 메시지 (요약만)
    var referencedMessage: DAReplyPreview?

    var date: Date { DASnowflake.date(id) }

    /// 답장 메시지인지 (type 19)
    var isReply: Bool { type == 19 || messageReference?.messageId != nil && referencedMessage != nil }
}

struct DAMessageReference: Codable, Hashable {
    var messageId: String?
    var channelId: String?
    var guildId: String?
}

/// 답장 위에 보이는 원래 메시지 요약 (재귀 구조를 피하려고 따로 둠)
struct DAReplyPreview: Codable, Hashable {
    let id: String
    var content: String?
    var author: DAUser?
    var attachments: [DAAttachment]?
    var mentions: [DAUser]?
}

// MARK: - 이모지와 반응

struct DAEmoji: Codable, Hashable {
    /// 커스텀 이모지만 ID가 있음
    var id: String?
    var name: String?
    var animated: Bool?

    var isCustom: Bool { id != nil }

    /// 같은 이모지인지 비교하는 키
    var key: String { id ?? name ?? "" }

    func imageURL(size: Int = 48, animate: Bool = true) -> URL? {
        guard let id else { return nil }
        let ext = (animated == true && animate) ? "gif" : "png"
        return URL(string: "\(DACDN.base)/emojis/\(id).\(ext)?size=\(DACDN.validSize(size))&quality=lossless")
    }

    /// 반응 API 경로에 넣는 값 (유니코드는 그대로, 커스텀은 이름:ID)
    var apiValue: String {
        let raw = id.map { "\(name ?? "_"):\($0)" } ?? (name ?? "")
        return raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? raw
    }
}

struct DAReaction: Codable, Hashable {
    var emoji: DAEmoji
    var count: Int
    var me: Bool
}

/// nonce는 문자열이나 숫자로 옴
enum DANonce: Codable, Hashable {
    case string(String), int(Int64)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s) } else { self = .int(try c.decode(Int64.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        }
    }

    var stringValue: String {
        switch self {
        case .string(let s): s
        case .int(let i): String(i)
        }
    }
}

struct DAAttachment: Codable, Identifiable, Hashable {
    let id: String
    var filename: String
    var url: String
    var proxyUrl: String?
    var contentType: String?
    var width: Int?
    var height: Int?
    var size: Int?

    var isImage: Bool {
        if let contentType { return contentType.hasPrefix("image/") }
        return ["png", "jpg", "jpeg", "gif", "webp"].contains((filename as NSString).pathExtension.lowercased())
    }

    /// 주소에 만료 시간(ex=, is=, hm=)이 붙어 있어서 오래된 메시지는 다시 불러와야 함
    var imageURL: URL? { URL(string: proxyUrl ?? url) }
}

struct DAEmbed: Codable, Hashable {
    var type: String?
    var title: String?
    var description: String?
    var url: String?
    var color: Int?
    var image: DAEmbedMedia?
    var thumbnail: DAEmbedMedia?
    /// gifv(Tenor 등)는 mp4로 옴
    var video: DAEmbedMedia?
    var author: DAEmbedAuthor?
    var provider: DAEmbedAuthor?
}

struct DAEmbedMedia: Codable, Hashable {
    var url: String?
    var proxyUrl: String?
    var width: Int?
    var height: Int?

    var displayURL: URL? { URL(string: proxyUrl ?? url ?? "") }
}

struct DAEmbedAuthor: Codable, Hashable {
    var name: String?
    var url: String?
}

struct DAStickerItem: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    /// 1 PNG, 2 APNG, 3 Lottie, 4 GIF
    var formatType: Int

    var imageURL: URL? {
        switch formatType {
        case 3: nil   // Lottie는 아직 못 그림
        case 4: URL(string: "https://media.discordapp.net/stickers/\(id).gif?size=160")
        default: URL(string: "https://media.discordapp.net/stickers/\(id).png?size=160")
        }
    }
}

// MARK: - 친구와 상태

struct DARelationship: Codable, Identifiable, Hashable {
    let id: String
    /// 1 친구, 2 차단, 3 받은 요청, 4 보낸 요청
    var type: Int
    var user: DAUser?
    /// 새 형식의 READY에서는 user 대신 ID만 옴
    var userId: String?
    var nickname: String?
}

struct DAPresence: Codable, Hashable {
    var user: DAPresenceUser?
    var userId: String?
    var status: String?
    var activities: [DAActivity]?

    var id: String? { userId ?? user?.id }
}

struct DAPresenceUser: Codable, Hashable {
    let id: String
}

struct DAActivity: Codable, Hashable {
    var name: String?
    /// 0 게임, 1 방송, 2 듣는 중, 3 시청 중, 4 사용자 지정 상태, 5 경쟁
    var type: Int?
    var state: String?
    var details: String?

    var summary: String? {
        switch type {
        case 4: state
        case 2: name.map { "\($0) 듣는 중" }
        case 3: name.map { "\($0) 시청 중" }
        case 1: name.map { "\($0) 방송 중" }
        default: name.map { "\($0) 하는 중" }
        }
    }
}

// MARK: - 프로필

struct DAProfile: Codable, Hashable {
    var user: DAUser
    var userProfile: DAUserProfile?
    var mutualGuilds: [DAMutualGuild]?
    var premiumType: Int?
}

struct DAUserProfile: Codable, Hashable {
    var bio: String?
    var banner: String?
    var accentColor: Int?
    var pronouns: String?
}

struct DAMutualGuild: Codable, Hashable {
    let id: String
    var nick: String?
}

// MARK: - 게이트웨이 이벤트 본문

struct DAReady: Decodable {
    var user: DAUser
    var sessionId: String
    var resumeGatewayUrl: String?
    /// 중복을 줄인 형식: 친구·DM 상대 정보가 여기에 한 번만 옴
    var users: [DAUser]?
    var readState: DAEntries<DAReadState>?
    var userGuildSettings: DAEntries<DAGuildSettings>?
    var guilds: [DAGuild]?
    /// 중복을 줄인 형식: 서버별 멤버 목록 (guilds와 같은 순서)
    var mergedMembers: [[DAGuildMember]]?
    var privateChannels: [DAChannel]?
    var relationships: [DARelationship]?
    var presences: [DAPresence]?
}

struct DAReadySupplemental: Decodable {
    struct Merged: Decodable { var friends: [DAPresence]? }
    var mergedPresences: Merged?
}

struct DAMessageDelete: Decodable {
    var id: String
    var channelId: String
}

struct DARelationshipRemove: Decodable {
    var id: String
}

/// 배열로 오거나 `{ "entries": [...] }`로 오는 목록 (READY 형식이 버전마다 다름)
struct DAEntries<T: Decodable>: Decodable {
    var items: [T]

    private struct Wrapped: Decodable { var entries: [T] }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let list = try? c.decode([T].self) {
            items = list
        } else {
            items = (try? c.decode(Wrapped.self).entries) ?? []
        }
    }
}

// MARK: - 읽음 상태와 알림 설정

struct DAReadState: Decodable {
    /// 채널 ID
    var id: String
    var lastMessageId: DAFlexibleID?
    var mentionCount: Int?
}

/// ID가 문자열이나 숫자로 옴 (읽음 상태의 last_message_id는 0일 때 숫자)
struct DAFlexibleID: Decodable, Hashable {
    var value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s } else { value = String(try c.decode(UInt64.self)) }
    }
}

struct DAGuildSettings: Decodable {
    struct Override: Decodable {
        var channelId: String
        var muted: Bool?
    }
    var guildId: String?
    var muted: Bool?
    var channelOverrides: [Override]?
}

// MARK: - 기타 게이트웨이 이벤트

struct DAReactionEvent: Decodable {
    var userId: String
    var channelId: String
    var messageId: String
    var emoji: DAEmoji
}

struct DATypingEvent: Decodable {
    struct Member: Decodable { var user: DAUser? }
    var channelId: String
    var userId: String
    var member: Member?
}

struct DAChannelDelete: Decodable {
    var id: String
    var guildId: String?
}

struct DAMemberUpdate: Decodable {
    var guildId: String
    var user: DAUser?
    var roles: [String]?
}

struct DARoleEvent: Decodable {
    var guildId: String
    var role: DARole
}

struct DARoleDelete: Decodable {
    var guildId: String
    var roleId: String
}

struct DAMessageAck: Decodable {
    var channelId: String
    var messageId: String
}
