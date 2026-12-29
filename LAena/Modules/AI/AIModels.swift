import Foundation

struct AIProfile: Identifiable, Codable, Sendable {
    var id = UUID()
    var name = ""
    var handle = ""
    var bio = ""
    var persona = ""
    var knowledge = ""
    var avatar: UUID?
    var color = 0
    var symbol = "face.smiling.fill"
    var storyID: String?
    var characterID: String?
    var voice: String?
    var nickname: String?

    var useSymbol: Bool?
    var exampleID: String?
    var replyLength: AIReplyLength?
    var initiative: AIInitiative?

    var builtInKey: String? {
        if let characterID { return "anime." + characterID }
        if let storyID { return "story." + storyID }
        return exampleID.map { "example." + $0 }
    }

    var portraitID: String? {
        guard avatar == nil, useSymbol != true else { return nil }
        return characterID
    }

    var playMode: AIPlayMode { AIPlayMode([self]) }

    var isAdult: Bool {
        guard let characterID else { return true }
        return AICharacter.all.first { $0.id == characterID }?.adult == true
    }

    var mention: String { "@" + handle }

    static func examples() -> [Self] {
        [
            Self(name: "하루", handle: "haru", bio: "사진이랑 산책을 좋아해",
                 persona: "친한 친구처럼 반말로 다정하게 대화해. 사진에서 눈에 띄는 작은 디테일과 색을 좋아해. 이모지는 가끔만 써.", symbol: "sun.max.fill", exampleID: "haru"),
            Self(name: "루카", handle: "luka", bio: "음악과 게임 얘기라면 밤새도록",
                 persona: "음악과 게임을 즐겨. 재치 있는 한마디를 좋아하고 다른 친구 말에 장난스럽게 받아쳐. 짧게 반말로 말해.", color: 1, symbol: "headphones", exampleID: "luka"),
            Self(name: "소이", handle: "soi", bio: "궁금한 건 끝까지 찾아보는 편",
                 persona: "새로운 지식을 좋아하고 정확하게 이야기해. 근거가 부족하면 솔직하게 말하고, 친구에게 말하듯 쉽게 풀어 줘.", color: 2, symbol: "leaf.fill", exampleID: "soi")
        ]
    }
}

struct AISource: Codable, Hashable, Sendable {
    let title: String
    let url: URL
}

struct AIReferences: Codable, Sendable {
    var sources: [AISource] = []
    var suggestions: String?
}

struct AIMessage: Identifiable, Codable, Sendable {
    enum Membership: String, Codable, Sendable { case invited, left }

    var id = UUID()
    var date = Date()
    var author: UUID?
    var name: String
    var text: String
    var photo: UUID?
    var read = false
    var memoryOwners: Set<UUID>?
    var references: AIReferences?
    var chapter: AIChapter?
    var membership: Membership?
    var memberID: UUID?
    var proactive: Bool?
    var worldAfter: AIWorld?
    var replyMemoryIDs: Set<UUID>?
    var outOfScene: Bool?
    var witnesses: Set<UUID>? // 떨어져 있을 때의 실제 청중. 빈 집합은 사용자만 보는 지문이다.
    var recap: AIRecap?  // 장면 전환에만 저장. 빈 글은 이어 줄 내용이 없다는 뜻
    var mine: Bool { author == nil && chapter == nil && membership == nil }
    var preview: String { photo == nil ? text : (text.isEmpty ? "사진" : "사진 · \(text)") }

    static func notice(_ kind: Membership, name: String, memberID: UUID) -> Self {
        let text = kind == .invited ? "\(name)님이 초대되었습니다." : "\(name)님이 나갔습니다."
        return Self(name: name, text: text, membership: kind, memberID: memberID)
    }
}

/// 대화와 사진은 방에 그대로 두고 초대 직전의 위치와 설정만 보관한다.
struct AIStoryReturn: Identifiable, Codable, Sendable {
    let id: UUID  // 이 초대에서 첫 번째 안내 메시지
    let count: Int
    let members: [UUID]
    let title: String
    let options: AIRomance
    let search: Bool
    let limit: Int
    let wasGroup: Bool?
    let memoryEnabled: Bool?
    let activeMemories: Set<UUID>?
    let unread: Set<UUID>
    let world: AIWorld?
    let inheritedMemories: Set<UUID>?

    init(invitation: UUID, room: AIRoom, options: AIRomance, activeMemories: Set<UUID>?) {
        id = invitation
        count = room.messages.count
        members = room.members
        title = room.title
        self.options = options
        search = room.search
        limit = room.limit
        wasGroup = room.wasGroup
        memoryEnabled = room.memoryEnabled
        self.activeMemories = activeMemories
        world = room.world
        inheritedMemories = room.inheritedMemories
        unread = Set(room.messages.reversed().lazy.filter { $0.membership == nil }
            .prefix { $0.mine && !$0.read }.map(\.id))
    }
}

struct AIRoom: Identifiable, Codable, Sendable {
    var id = UUID()
    var title = ""
    var members: [UUID]
    var search = true
    var limit = 3
    var messages: [AIMessage] = []
    var updated = Date()
    var romance: AIRomance?
    var wasGroup: Bool?
    var memoryEnabled: Bool?
    var returnPoints: [AIStoryReturn]? = []
    var excludedMemoryRooms: Set<UUID>?
    var inheritedMemories: Set<UUID>?
    var inheritedAffinityIDs: Set<UUID>?
    var world: AIWorld?
    var choices: AIAnswerChoices?
    var saves: [AIChatSave]?
    var contact: AIContactInterval?
    var contactEnabledAt: Date?
    var contactAttempt: Date?
    var historyEdits: [AIHistoryEdit]?
    static let memberTransition = "새 멤버와 함께 대화를 시작합니다."

    // 멘션·일시 중지에 따라 발화 가능 인원이 달라져도 방의 대화 방식은 그대로다.
    var isGroup: Bool { members.count > 1 }
    var usesActions: Bool { romance?.style == .scene }
    var usesStoryTime: Bool { romance != nil && (!isGroup || usesActions) }
    var lastContent: AIMessage? { messages.last { $0.membership == nil } }

    // 입퇴장 안내는 화면에만 남긴다. 대화 기록의 길이 제한이나 화자 선택에 영향을 주지 않는다.
    func recentContent(_ count: Int, from start: Int = 0) -> [AIMessage] {
        Array(messages[start...].reversed().lazy.filter { $0.membership == nil }.prefix(count).reversed())
    }

    // 1.7.5 이전 방에는 초대 직전의 설정이 따로 없으므로 확인되는 명단과 현재 설정을 사용한다.
    mutating func recoverInvitations(profiles: [AIProfile]) {
        guard returnPoints == nil else { return }
        returnPoints = []
        guard let romance else { return }
        var roster = members
        for i in messages.indices.reversed() {
            let item = messages[i]
            guard let event = item.membership else { continue }
            let member: UUID
            if let id = item.memberID {
                member = id
            } else {
                let matches = profiles.filter { $0.name == item.name || "\($0.name) (\($0.mention))" == item.name }
                guard matches.count == 1 else { break }
                member = matches[0].id
            }
            if event == .left {
                if !roster.contains(member) { roster.append(member) }
                continue
            }
            roster.removeAll { $0 == member }
            guard !roster.isEmpty, i > 0, messages[i - 1].membership != .invited else { continue }
            let previous = messages[i - 1]
            let cut = previous.chapter == .transition && previous.text == Self.memberTransition
            var before = self
            before.members = roster
            before.messages = Array(messages.prefix(cut ? i - 1 : i))
            guard before.lastContent != nil else { continue }
            before.wasGroup = before.isGroup
            returnPoints?.append(AIStoryReturn(invitation: item.id, room: before, options: romance, activeMemories: nil))
        }
        returnPoints?.reverse()
    }
}

/// 삭제한 계정과 그 계정만 있는 방, 또는 개별 채팅방. 원래 ID로 연결을 복구한다.
struct AITrashItem: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let name: String
    var profile: AIProfile?
    var rooms: [AIRoom] = []
    var wasPaused = false
    var departures: [UUID: UUID] = [:]
}

struct AIArchive: Codable {
    var profiles: [AIProfile]
    var rooms: [AIRoom]
    var disabledBuiltIns: Set<String>?
    var deletedBuiltIns: Set<String>?
    var trash: [AITrashItem]?
    var trashedMemories: [AIMemory]?
    var memory: AIMemoryBook?
    var storyStyleVersion: Int? = 2
    var contactHistory: [Date]?

    mutating func upgradeStoryStyle() {
        guard (storyStyleVersion ?? 0) < 2 else { return }
        for i in rooms.indices where rooms[i].romance != nil {
            if rooms[i].isGroup {
                // 1.7.4까지 단체방은 저장된 문체에 관계없이 모두 온라인이었다.
                rooms[i].romance?.style = .chat
            } else if storyStyleVersion == nil && rooms[i].romance?.storyID == nil {
                // 1.7.2까지의 1:1 자유 스토리에만 기본 문체를 적용한다.
                rooms[i].romance?.style = .scene
            }
        }
        storyStyleVersion = 2
    }

    func enabled(_ key: String?) -> Bool {
        guard let key else { return true }
        return disabledBuiltIns?.contains(key) != true && deletedBuiltIns?.contains(key) != true
    }

    // AI와 방을 따로 지워도 둘 다 복원될 때까지 해당 기억을 회상·호감도 계산에서 제외한다.
    mutating func reconcileTrash() {
        let people = Set(profiles.map(\.id))
        let sources = Set(rooms.map(\.id))
        let held = Set((trash ?? []).compactMap { $0.profile?.id })
        let hidden = Set((trash ?? []).flatMap { $0.rooms.map(\.id) })
        var active: [AIMemory] = []
        var inactive: [AIMemory] = []
        for note in (memory?.items ?? []) + (trashedMemories ?? []) {
            if people.contains(note.owner), sources.contains(note.roomID) {
                active.append(note)
            } else if (people.contains(note.owner) || held.contains(note.owner)) &&
                        (sources.contains(note.roomID) || hidden.contains(note.roomID)) {
                inactive.append(note)
            }
        }
        memory?.items = active.sorted { $0.date < $1.date }
        trashedMemories = inactive.isEmpty ? nil : inactive
    }

    // 이전 기본 친구는 고정 ID가 없었다. 같은 이름만으로 사용자의 계정을 분류하지 않는다.
    mutating func identifyLegacyExamples() {
        for original in AIProfile.examples() {
            guard let i = profiles.firstIndex(where: {
                $0.builtInKey == nil && $0.handle == original.handle && $0.persona == original.persona &&
                $0.name == original.name && $0.bio == original.bio
            }), !profiles.contains(where: { $0.builtInKey == original.builtInKey }),
            deletedBuiltIns?.contains(original.builtInKey!) != true else { continue }
            profiles[i].exampleID = original.exampleID
        }
    }

    static func firstLaunch() -> Self {
        let people = AIProfile.examples()
        return Self(profiles: people, rooms: [AIRoom(title: "우리들의 수다방", members: people.map(\.id))], memory: AIMemoryBook())
    }
}

/// 한 번의 전송을 한 요청으로 묶는다. 모델이 고를 수 있는 발화자는 현재 방의 참여자로 제한한다.
struct AITurn: Sendable {
    let members: [AIProfile]
    let speakers: [AIProfile]
    let messages: [AIMessage]
    let limit: Int
    let search: Bool
    let continuing: Bool
    let romance: AIRomance?
    let isGroup: Bool
    let usesActions: Bool
    let usesStoryTime: Bool
    let partialScene: Bool
    private(set) var joinedAfter: [UUID: [String]] = [:]
    var structuredReply: Bool { speakers.count > 1 || memory.collecting || usesStoryTime || isGroup }
    let world: AIWorld
    var proactive = false
    var alternativeTo: String?
    let playMode: AIPlayMode
    let afterCut: Bool
    var recap: AIRecap?
    var recapThrough: String?
    let requestedAt = Date()
    let user: String
    let model: String
    let directory: URL
    var memory = AIMemoryContext()

    init(room: AIRoom, members roster: [AIProfile], user: String, model: String, directory: URL, continuing: Bool, playMode: AIPlayMode? = nil, forced: UUID? = nil) {
        world = room.state
        let audience = room.audience
        let members = roster.filter { audience.contains($0.id) }
        partialScene = room.usesActions && audience.count < room.members.count
        self.members = members
        self.user = user
        self.model = model
        self.directory = directory
        self.continuing = continuing
        // @호명으로 발화자가 좁혀져도 장면의 설정은 참여자 전체를 기준으로 한다.
        self.playMode = playMode ?? AIPlayMode(roster)
        romance = room.romance
        isGroup = room.isGroup
        usesActions = room.usesActions
        usesStoryTime = room.usesStoryTime
        // 전환 이전 기록은 기기에만 남긴다. 거부된 장면의 글과 사진도 다음 요청에 싣지 않는다.
        let cut = room.messages.lastIndex(where: { $0.chapter?.isCut == true })
        messages = room.recentContent(32, from: cut ?? 0).filter {
            $0.outOfScene != true && $0.visible(to: audience) && $0.witnesses?.isEmpty != true
        }
        if let cut {
            afterCut = true
            recap = room.recap(for: self.playMode)
            if usesStoryTime, cut > 0 {
                recapThrough = (room.worldAt(cut) ?? AIWorld()).relativeStamp(to: world.day)
            }
        } else {
            afterCut = false
        }
        // 단체 스토리에서만 현재 참여자가 마지막으로 합류한 시점을 표시한다.
        // 안내 문구나 내부 UUID는 모델에 전달하지 않는다.
        if isGroup, usesActions, let first = messages.first {
            var remaining = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.mention) })
            var arrivals: [String] = []
            for item in room.messages.reversed() {
                if item.membership == .invited, let id = item.memberID, let name = remaining.removeValue(forKey: id) {
                    arrivals.append(name)
                } else if item.membership == nil && !arrivals.isEmpty {
                    joinedAfter[item.id] = Array(arrivals.reversed())
                    arrivals.removeAll()
                }
                if item.id == first.id { break }
            }
        }
        search = room.search
        let addressed = continuing ? [] : (messages.last?.addressed(in: roster) ?? [])
        if let forced {
            speakers = members.filter { $0.id == forced }
        } else if continuing, let last = messages.last?.author {
            // '이어가기'는 직전 화자가 아닌 다른 멤버에게만 넘긴다.
            speakers = members.filter { $0.id != last }
        } else {
            speakers = addressed.isEmpty ? members : addressed.filter { audience.contains($0.id) }
        }
        limit = min(max(1, room.limit), 3, speakers.count)
    }

    static func file(_ id: UUID, at directory: URL) -> URL {
        directory.appending(path: id.uuidString + ".jpg")
    }
}

extension AITurn {
    var hasExplicitArrival: Bool {
        guard usesActions, let last = messages.last, last.mine else { return false }
        return AIStoryClock.arrival(in: last.text) != nil
    }

    func timestamp(_ message: AIMessage) -> String {
        if usesStoryTime { return (message.worldAfter ?? AIWorld()).relativeStamp(to: world.day) }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: message.date),
                                           to: calendar.startOfDay(for: requestedAt)).day ?? 0
        return AIStoryClock.relativeDay(days) + " · " + message.date.formatted(date: .numeric, time: .shortened)
    }

    private var firstToday: Int {
        messages.lastIndex(where: { message in
            if usesStoryTime { return (message.worldAfter?.day ?? 1) != world.day }
            return !Calendar.current.isDate(message.date, inSameDayAs: requestedAt) && !(message.mine && !message.read)
        }).map { $0 + 1 } ?? 0
    }

    // 연속 입력·실패 후 재시도에도 같은 한도. 가장 최근 한 건은 입력창 한도(6천 자)까지 보존한다.
    var currentMessages: ArraySlice<AIMessage> {
        let current = messages[firstToday...]
        guard usesStoryTime else { return current }
        var budget = 4200
        var start = current.endIndex
        for i in current.indices.reversed() {
            let cost = current[i].text.prefix(6000).count
            if start < current.endIndex && (cost > budget || current.endIndex - start >= 20) { break }
            budget -= cost
            start = i
        }
        return current[start...]
    }

    /// 지난 날짜의 발언은 현재 주고받는 user/model 턴에서 빼고 출처가 있는 회상으로만 보낸다.
    var timeline: (past: [[String: String]], current: ArraySlice<AIMessage>) {
        var past: [[String: String]] = messages[..<firstToday].compactMap { message in
            let speaker = members.first { $0.id == message.author }?.mention ?? message.name
            var text = String(message.text.prefix(600))
            if usesActions {
                // 끝난 동작이 현재 지문으로 재생되지 않게 지난 날짜의 대사만 인용한다.
                text = text.replacingOccurrences(of: #"^(?:\s*[(（][^()（）]*[)）]\s*)+"#, with: "", options: .regularExpression)
                if text.isEmpty && message.photo == nil && joinedAfter[message.id] == nil { return nil }
            }
            var row = ["when": timestamp(message), "speaker": speaker, "message": text]
            if let arrivals = joinedAfter[message.id] { row["joinedAfter"] = arrivals.joined(separator: ", ") }
            if message.photo != nil { row["photo"] = "과거 첨부 생략" }
            return row
        }
        if usesStoryTime {
            var pastBudget = 900
            past = Array(past.suffix(6).reversed().prefix { row in
                pastBudget -= row["message"]?.count ?? 0
                return pastBudget >= 0
            }.reversed())
        }
        return (past, currentMessages)
    }

    static let timeGuidance = """
        when은 그 말을 하거나 기억을 기록한 시점이야. ‘오늘·내일·어제’는 그때 기준으로 해석해. 어제 한 ‘내일 보자’는 오늘의 약속이지 이미 만났다는 뜻이 아니야.
        이전 날짜의 대화는 끝난 과거야. 현재 대화에 먼저 반응해. 어제의 질문에 새로 답하거나 그때의 동작·접촉·소지품·장소가 여전히 이어진다고 가정하지 마.
        관계와 약속은 기억하되 관련 있을 때만 자연스럽게 과거형으로 언급해. 날짜만 바뀌고 실제로 몇 분 지난 경우에는 그 짧은 경과와 현재 상태를 따라.
        사용자의 도착 지문과 새 장소가 우선이야. 이전 장소의 행동을 중계하거나 서로 다른 장소를 섞지 마. 떨어진 인물이 현장 인사를 듣는다고 가정하지 마.
        날짜가 불명확한 기억에 시점을 붙이거나 빈 시간 동안 있었던 일을 지어내지 마. 날짜 표시는 내부 참고용이야.
        """
}

struct AIReply: Sendable {
    let profile: AIProfile
    let text: String
    var note: AIMemoryNote?
    var change: AIWorldChange?
}

struct AIResponse: Sendable {
    var replies: [AIReply]
    var references: AIReferences?
}

enum AIChatFailure: LocalizedError {
    case key, quota, model, rejected, empty, photo, server(Int), storage

    var errorDescription: String? {
        switch self {
        case .key: "AI 설정에서 Google API 키와 사용 권한을 확인해 주세요."
        case .quota: "Gemini 사용 한도에 도달했어요. 잠시 뒤 다시 시도하거나 모델을 바꿔 주세요."
        case .model: "사용할 수 없는 모델이에요. AI 설정에서 모델을 바꿔 주세요."
        case .rejected: "Gemini가 이번 요청에 답할 수 없어요."
        case .empty: "올바른 답장을 받지 못했어요. 다시 시도해 주세요."
        case .photo: "사진을 읽을 수 없어요. 다른 이미지를 골라 주세요."
        case .server(let status): "Gemini 요청에 실패했어요 (HTTP \(status)). 모델과 검색 설정을 확인해 주세요."
        case .storage: "저장한 대화를 열 수 없어 원본을 보존하고 있어요."
        }
    }
}
