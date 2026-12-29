import Foundation

enum AIMemoryKind: String, Codable, CaseIterable, Sendable {
    case preference, promise, event, relationship

    var title: String {
        switch self {
        case .preference: "취향과 정보"
        case .promise: "약속"
        case .event: "함께한 일"
        case .relationship: "관계"
        }
    }

    var icon: String {
        switch self {
        case .preference: "star"
        case .promise: "calendar"
        case .event: "bubble.left.and.bubble.right"
        case .relationship: "heart"
        }
    }
}

/// 모델이 제안할 수 있는 것은 짧은 메모뿐이다. 소유자, 출처, 공개 범위는 앱이 결정한다.
struct AIMemoryNote: Sendable {
    let kind: AIMemoryKind
    let text: String
    var affinity = 0

    static func eligible(_ text: String) -> Bool {
        let line = text.lowercased().filter { !$0.isWhitespace }
        guard !line.isEmpty, !line.contains("://"), !line.contains("aiza"),
              line.range(of: #"[0-9]{7,}"#, options: .regularExpression) == nil else { return false }
        return !["비밀번호", "비번", "비밀키", "인증번호", "카드번호", "계좌번호", "주민등록",
                 "전화번호", "기억하지마", "기억하지말", "저장하지마", "저장하지말", "잊어줘",
                 "password", "apikey", "api_key", "access_token", "donotremember"].contains { line.contains($0) }
    }

    // 과거 대화와 요약이 없는 응답에는 사용자가 직접 말한 문장만 활용한다.
    static func excerpt(_ text: String) -> Self? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count >= 4, line.count <= 180, eligible(line), !line.contains("?"), !line.contains("？") else { return nil }
        let key = line.lowercased().filter { !$0.isWhitespace }
        let topics: [(AIMemoryKind, [String])] = [
            (.promise, ["약속", "만나자", "만나기로", "같이가자", "보기로", "예약했", "하기로했", "let'smeet"]),
            (.relationship, ["우리사귀", "우리헤어", "우리관계", "화해했", "너를좋아", "널좋아", "우리친구", "사랑해"]),
            (.preference, ["좋아해", "좋아하는", "싫어해", "못먹", "좋아함", "취미는", "내생일", "내이름", "불러줘",
                           "알레르기", "최애", "선호해", "ilike", "ilove", "myfavorite", "mynameis"]),
            (.event, ["기억해", "기억해줘", "우리같이", "다녀왔", "졸업했", "합격했", "이사했", "rememberthis"])
        ]
        guard let kind = topics.first(where: { $0.1.contains(where: key.contains) })?.0 else { return nil }
        return Self(kind: kind, text: "사용자 발언 · " + line)
    }
}

struct AIMemory: Identifiable, Codable, Sendable {
    var id = UUID()
    let owner: UUID
    var roomID: UUID
    let witnesses: Set<UUID>
    let date: Date
    var kind: AIMemoryKind
    var text: String
    var affinity: Int
    var edited = false
    var retired = false
    var unselected: Bool?

    // 보관과 회상에 같은 기준을 쓴다. 직접 고친 메모와 호감도 이력은 자동 정리하지 않는다.
    var importance: Int {
        if edited { return 18 }
        switch kind {
        case .relationship: return 9 + min(3, abs(affinity))
        case .promise: return 8
        case .preference: return 6
        case .event:
            return ["처음", "기념일", "졸업", "합격", "이사", "기억해", "첫 만남", "고백"].contains(where: text.contains) ? 9 : 1
        }
    }
}

/// Gemini에 보내는 회상에는 내부 UUID나 다른 방의 원문, 첨부 파일을 싣지 않는다.
struct AIMemoryContext: Sendable {
    struct Fact: Encodable, Sendable {
        let date: String?
        let when: String?
        let scope: String
        let kind: String
        let text: String
    }
    struct Recall: Encodable, Sendable {
        let facts: [Fact]
        let affinity: Int
    }

    var owners: Set<UUID> = []
    var recalls: [UUID: Recall] = [:]
    var collecting = false
    var paused: Set<UUID> = []

    static func affinity(_ entries: [AIMemory]) -> Int {
        min(100, max(0, 50 + entries.reduce(0) { $0 + $1.affinity }))
    }
}

struct AIMemoryBook: Codable, Sendable {
    var enabled = true
    var paused: Set<UUID> = []
    var items: [AIMemory] = []
    static let capacity = 160

    func owners(in room: AIRoom, members: [AIProfile]) -> Set<UUID> {
        guard enabled, room.memoryEnabled != false else { return [] }
        return Set(members.map(\.id)).subtracting(paused)
    }

    mutating func add(_ note: AIMemoryNote, owner: UUID, room: AIRoom, witnesses: Set<UUID>, date: Date) {
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard witnesses.contains(owner), !paused.contains(owner), enabled, room.memoryEnabled != false,
              text.count <= 200, AIMemoryNote.eligible(text) else { return }
        if items.contains(where: { $0.owner == owner && $0.roomID == room.id && !$0.retired &&
            $0.witnesses == witnesses && $0.text == text }) { return }
        // 새 일반 기억을 위해 호감도 변화를 삭제하면 대화 중 점수가 갑자기 바뀐다.
        let affinity = note.kind == .relationship ? min(3, max(-3, note.affinity)) : 0
        let owned = items.indices.filter { items[$0].owner == owner && items[$0].affinity == 0 }
        let entry = AIMemory(owner: owner, roomID: room.id, witnesses: witnesses, date: date, kind: note.kind,
                             text: text, affinity: affinity)
        if affinity == 0, owned.count >= Self.capacity {
            func priority(_ i: Int) -> Int {
                items[i].retired || items[i].unselected == true ? 0 : items[i].importance
            }
            guard let index = owned.filter({ !items[$0].edited }).min(by: {
                (priority($0), items[$0].date) < (priority($1), items[$1].date)
            }), priority(index) <= entry.importance else { return }
            items.remove(at: index)
        }
        items.append(entry)
    }

    mutating func removeOwner(_ id: UUID) {
        items.removeAll { $0.owner == id }
        paused.remove(id)
    }

    // 첫 답장이 실제로 저장되는 시점에 함께 들은 내용을 등록한다. 관계와 호감도는 발화자에게만 귀속한다.
    mutating func record(_ turn: AITurn, in room: AIRoom, author: UUID, note: AIMemoryNote?, first: Bool, date: Date) {
        let active = turn.memory.owners
        guard !active.isEmpty else { return }
        let personal = turn.memory.collecting && active.contains(author) ? note : nil
        // 공개된 사건과 약속은 침묵한 멤버도 들었다. 개인 관계를 다른 캐릭터에게 복사하지 않는다.
        let shared = first && (personal?.kind == .event || personal?.kind == .promise)
        if first {
            let pending = turn.currentMessages.reversed().prefix { $0.mine && !$0.read }
            for message in pending.reversed() where message.photo == nil {
                guard let audience = message.memoryOwners, let quote = AIMemoryNote.excerpt(message.text) else { continue }
                for owner in active.intersection(audience) {
                    if (shared || owner == author) && personal != nil && message.id == turn.messages.last?.id { continue }
                    add(quote, owner: owner, room: room, witnesses: audience, date: message.date)
                }
            }
        }
        if let personal {
            for owner in shared ? active : [author] {
                add(personal, owner: owner, room: room, witnesses: active, date: date)
            }
        }
    }

    mutating func retire(_ roomID: UUID) {
        for i in items.indices where items[i].roomID == roomID { items[i].retired = true }
    }

    // 1.7.0까지는 당시 참여자 명단을 기록하지 않았다. 실제로 답한 계정에만 소급 적용한다.
    static func importing(_ archive: AIArchive) -> Self {
        var book = Self()
        let known = Set(archive.profiles.map(\.id))
        for room in archive.rooms.sorted(by: { $0.updated < $1.updated }) where room.memoryEnabled != false {
            let messages = room.recentContent(600)
            var pending: [AIMessage] = []
            var replied = Set<UUID>()
            let first = messages.lastIndex { $0.chapter?.isCut == true } ?? messages.startIndex
            for m in messages[first...] {
                if m.mine {
                    if !replied.isEmpty { pending.removeAll(); replied.removeAll() }
                    if m.read && m.photo == nil { pending.append(m) }
                } else if m.chapter == nil, let id = m.author, known.contains(id), replied.insert(id).inserted {
                    for user in pending.suffix(8) {
                        if let note = AIMemoryNote.excerpt(user.text) {
                            book.add(note, owner: id, room: room, witnesses: [id], date: user.date)
                        }
                    }
                }
            }
        }
        book.items.sort { $0.date < $1.date }
        return book
    }

    private static func keywords(_ text: String) -> Set<String> {
        var result = Set<String>()
        for token in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 2 {
            result.insert(String(token))
            if token.count > 2 {
                for (a, b) in zip(token, token.dropFirst()) { result.insert(String([a, b])) }
            }
        }
        return result
    }

    // 장면 전환으로 대화에 보내지 않는 이전 메모도 호감도에는 반영한다.
    // 저장본에서는 그 시점의 기록만, 원래 방에서는 현재 선택한 답변만 합산한다.
    func affinityIDs(in room: AIRoom?, rooms: [AIRoom]) -> Set<UUID> {
        let sources = Set(rooms.filter { room == nil || $0.memoryEnabled != false }.map(\.id))
        let branches = Set(rooms.filter { $0.inheritedMemories != nil || $0.inheritedAffinityIDs != nil }.map(\.id))
        let inherited = room?.inheritedAffinityIDs ?? room?.inheritedMemories
        return Set(items.compactMap { item in
            guard item.affinity != 0, sources.contains(item.roomID),
                  room?.members.contains(item.owner) != false else { return nil }
            if item.roomID != room?.id {
                if let inherited { return inherited.contains(item.id) ? item.id : nil }
                if branches.contains(item.roomID) || room?.excludedMemoryRooms?.contains(item.roomID) == true { return nil }
            }
            return item.unselected == true ? nil : item.id
        })
    }

    func affinity(for owner: UUID, in room: AIRoom? = nil, rooms: [AIRoom]) -> Int {
        let counted = affinityIDs(in: room, rooms: rooms)
        return AIMemoryContext.affinity(items.filter { $0.owner == owner && counted.contains($0.id) })
    }

    func visibleIDs(in room: AIRoom, rooms: [AIRoom], audience: Set<UUID>? = nil) -> Set<UUID> {
        let audience = audience ?? Set(room.members)
        let sources = Set(rooms.filter { $0.memoryEnabled != false }.map(\.id)).subtracting(room.excludedMemoryRooms ?? [])
        let branches = Set(rooms.filter { $0.inheritedMemories != nil }.map(\.id))
        return Set(items.compactMap { item in
            guard sources.contains(item.roomID), audience.contains(item.owner), audience.isSubset(of: item.witnesses) else { return nil }
            if item.roomID != room.id {
                if let history = room.inheritedMemories { return history.contains(item.id) ? item.id : nil }
                if branches.contains(item.roomID) { return nil }
            }
            return item.retired ? nil : item.id
        })
    }

    func context(for turn: AITurn, room: AIRoom, rooms: [AIRoom]) -> AIMemoryContext {
        let active = owners(in: room, members: turn.members)
        var result = AIMemoryContext(owners: active)
        result.paused = Set(turn.members.map(\.id)).subtracting(active)
        guard !active.isEmpty else { return result }
        let visible = visibleIDs(in: room, rooms: rooms, audience: room.audience)
        let scores = affinityIDs(in: room, rooms: rooms)
        let mismatched = Set(room.messages.lazy.filter { $0.outOfScene == true }.flatMap { $0.replyMemoryIDs ?? [] })
        // 저장 시점의 메시지와 연결되는 기억만 이 이야기의 날짜에 배치한다.
        // 저장본에서 물려받은 기억도 같은 메시지 ID를 가진다. 다른 방의 날짜는 비교할 수 없다.
        var moments: [UUID: AIWorld] = [:]
        if turn.usesStoryTime, !visible.isEmpty {
            for message in room.messages {
                guard let ids = message.replyMemoryIDs else { continue }
                for id in ids where visible.contains(id) { moments[id] = message.worldAfter ?? AIWorld() }
            }
        }
        let topics = Self.keywords(String((turn.messages.last?.text ?? "").prefix(500)))
        let pending = turn.currentMessages.reversed().prefix { $0.mine && !$0.read }
        let candidates = turn.speakers.filter { active.contains($0.id) }
        result.collecting = !candidates.isEmpty && !pending.isEmpty && pending.allSatisfy {
            $0.photo == nil && AIMemoryNote.eligible($0.text) && $0.memoryOwners == active
        }
        let maximum = turn.usesStoryTime ? 6 : 24
        var remaining = maximum
        var textBudget = turn.usesStoryTime ? 420 : 4800
        var sharedFacts = Set<String>()
        for speaker in candidates {
            // 그룹은 한 요청을 공유한다. 모든 참여자가 들은 기억만 그룹에 넣는다. @호명도 마찬가지다.
            let available = items.filter {
                $0.owner == speaker.id && visible.contains($0.id) && !mismatched.contains($0.id)
            }
            let scored = items.filter { $0.owner == speaker.id && scores.contains($0.id) }
            guard !available.isEmpty || !scored.isEmpty else { continue }
            var ranked: [(AIMemory, Int)] = []
            for (index, item) in available.reversed().enumerated() {
                let overlap = topics.isEmpty ? 0 : min(6, Self.keywords(item.text).intersection(topics).count)
                var score = overlap * 6 + max(0, 6 - index) + item.importance
                if turn.usesStoryTime, item.kind == .promise, let recorded = moments[item.id], recorded.day < turn.world.day - 1 {
                    score -= 7
                }
                ranked.append((item, score))
            }
            ranked.sort { $0.1 == $1.1 ? $0.0.date > $1.0.date : $0.1 > $1.1 }
            let limit = min(turn.usesStoryTime ? 4 : 8, remaining, max(1, maximum / candidates.count))
            var chosen: [AIMemory] = []
            for (item, _) in ranked {
                if chosen.count >= limit { break }
                guard item.text.count <= textBudget else { continue }
                if turn.usesStoryTime && item.witnesses.count > 1 && (item.kind == .promise || item.kind == .event),
                   !sharedFacts.insert(item.text).inserted { continue }
                chosen.append(item)
                textBudget -= item.text.count
            }
            let facts = chosen.sorted { $0.date < $1.date }.map { item in
                let when = moments[item.id]?.relativeStamp(to: turn.world.day) ?? "과거 기억 · 시점 미상"
                return AIMemoryContext.Fact(date: turn.usesStoryTime ? nil : item.date.ISO8601Format(),
                                            when: turn.usesStoryTime ? when : nil,
                                            scope: item.witnesses.count > 1 ? "단체" : "개인",
                                            kind: item.kind.title, text: item.text)
            }
            remaining -= facts.count
            result.recalls[speaker.id] = .init(facts: facts, affinity: AIMemoryContext.affinity(scored))
        }
        return result
    }
}

extension AIArchive {
    /// 1.8.0은 지난 장면과 미선택 후보를 모두 retired로 표시했다.
    /// 대화에 채택된 관계 기록은 유지하고 저장본에만 남아 있는 후보를 구분한다.
    mutating func recoverAffinity() {
        for i in rooms.indices where rooms[i].inheritedMemories != nil && rooms[i].inheritedAffinityIDs == nil {
            let inherited = rooms[i].inheritedMemories ?? []
            rooms[i].inheritedAffinityIDs = inherited.union(rooms[i].messages.flatMap { $0.replyMemoryIDs ?? [] })
        }
        guard var book = memory, book.items.contains(where: { $0.retired && $0.affinity != 0 && $0.unselected == nil }) else { return }
        var otherVersions = Set<UUID>()
        for room in rooms {
            let selected = Dictionary(room.messages.compactMap { message in
                message.replyMemoryIDs.map { (message.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            for save in room.saves ?? [] {
                for message in save.snapshot.messages {
                    if let prior = message.replyMemoryIDs, let active = selected[message.id] {
                        otherVersions.formUnion(prior.subtracting(active))
                    }
                }
            }
            if let answers = room.choices, let active = selected[answers.messageID] {
                otherVersions.formUnion(Set(answers.versions.flatMap { $0.memories.map(\.id) }).subtracting(active))
            }
        }
        for index in book.items.indices {
            let item = book.items[index]
            guard item.retired, item.affinity != 0, item.unselected == nil else { continue }
            book.items[index].unselected = otherVersions.contains(item.id)
        }
        memory = book
    }
}
