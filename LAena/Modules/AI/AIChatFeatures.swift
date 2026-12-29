import Foundation

enum AIReplyLength: String, Codable, CaseIterable, Sendable {
    case short = "짧게", normal = "보통", long = "길게"
    var prompt: String {
        switch self {
        case .short: "핵심만 한 문장"
        case .normal: "자연스러운 한두 문장"
        case .long: "상황과 감정을 구체적으로 3~5문장"
        }
    }
}

enum AIInitiative: String, Codable, CaseIterable, Sendable {
    case quiet = "차분함", normal = "보통", active = "적극적"
    var prompt: String {
        switch self {
        case .quiet: "호명되거나 꼭 필요할 때 주로 듣고 짧게 반응해. 새 화제는 드물게."
        case .normal: "관심사와 대화 흐름에 따라 자연스럽게 반응해."
        case .active: "먼저 반응하고 어울리는 새 화제나 행동을 제안해. 다른 사람의 몫은 남겨 둬."
        }
    }
    var weight: Int { self == .active ? 5 : (self == .quiet ? 1 : 3) }
}

struct AIActorState: Codable, Sendable, Equatable {
    var clothing = ""
    var items = ""
    var pose = ""
}

enum AIBondKind: String, Codable, CaseIterable, Sendable {
    case neutral = "중립", friend = "우정", fond = "호감", jealous = "질투", rival = "경쟁", trust = "신뢰", conflict = "갈등"
}

struct AIBond: Codable, Sendable, Equatable {
    let source: UUID
    let target: UUID
    var kind: AIBondKind = .neutral
    var affinity = 50
    var reason = ""
    var witnesses: Set<UUID>?
}

struct AIWorld: Codable, Sendable, Equatable {
    var time = ""
    // 저장 당시의 극중 날짜. 예전 저장본은 첫날부터 사용자가 지정한 이동만 복원한다.
    var storyDay: Int?
    var place = ""
    var actors: [UUID: AIActorState] = [:]
    var bonds: [AIBond] = []
    // 시간 이동 때 비우는 복장과 동작과 달리, 생활과 약속은 같은 이야기에서 이어진다.
    var lives: [UUID: AIStoryLife]?
    var plans: [AIStoryPlan]?

    mutating func keep(_ ids: [UUID]) {
        let active = Set(ids)
        actors = actors.filter { active.contains($0.key) }
        bonds.removeAll { !active.contains($0.source) || !active.contains($0.target) }
        lives = lives?.filter { active.contains($0.key) }
        plans?.removeAll { !active.contains($0.owner) }
    }

    mutating func resetScene() {
        time = ""
        place = ""
        actors.removeAll()
    }

    func bond(from: UUID, to: UUID) -> AIBond {
        bonds.first { $0.source == from && $0.target == to } ?? AIBond(source: from, target: to)
    }

    mutating func set(_ bond: AIBond) {
        guard bond.source != bond.target else { return }
        bonds.removeAll { $0.source == bond.source && $0.target == bond.target }
        if bond.kind != .neutral || bond.affinity != 50 || !bond.reason.isEmpty { bonds.append(bond) }
    }

    mutating func apply(_ change: AIWorldChange?, by author: UUID, turn: AITurn) {
        guard let change, turn.speakers.contains(where: { $0.id == author }) else { return }
        func cleaned(_ text: String?) -> String? {
            guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value.count <= 160, AIMemoryNote.eligible(value) else { return nil }
            return value == "없음" ? "" : value
        }
        if turn.usesActions {
            if let value = cleaned(change.place), !turn.hasExplicitArrival, !turn.partialScene { place = value }
            var actor = actors[author] ?? AIActorState()
            if let value = cleaned(change.clothing) { actor.clothing = value }
            if let value = cleaned(change.items) { actor.items = value }
            if let value = cleaned(change.pose) { actor.pose = value }
            actors[author] = actor
        }
        guard turn.isGroup, let target = turn.members.first(where: { $0.handle == change.target }),
              target.id != author, let reason = cleaned(change.reason), !reason.isEmpty else { return }
        var link = bond(from: author, to: target.id)
        if let raw = change.feeling, let kind = AIBondKind(rawValue: raw) { link.kind = kind }
        link.affinity = max(0, min(100, link.affinity + max(-5, min(5, change.delta ?? 0))))
        link.reason = reason
        link.witnesses = turn.partialScene ? Set(turn.members.map(\.id)) : nil
        set(link)
    }

    func prompt(for turn: AITurn) -> String {
        var data: [[String: String]] = []
        if turn.usesStoryTime {
            data.append(["time": storyStamp])
            data += storyHints(for: turn)
        }
        if turn.usesActions {
            if !place.isEmpty { data.append(["place": place]) }
            for person in turn.members {
                if let state = actors[person.id] {
                    let fields = ["clothing": state.clothing, "items": state.items, "pose": state.pose].filter { !$0.value.isEmpty }
                    if !fields.isEmpty { data.append(fields.merging(["id": person.handle]) { $1 }) }
                }
            }
        }
        if turn.isGroup {
            for link in bonds {
                if let witnesses = link.witnesses, !witnesses.isSuperset(of: turn.members.map(\.id)) { continue }
                guard let a = turn.members.first(where: { $0.id == link.source }),
                      let b = turn.members.first(where: { $0.id == link.target }) else { continue }
                data.append(["from": a.handle, "to": b.handle, "feeling": link.kind.rawValue,
                             "affinity": String(link.affinity), "reason": link.reason])
            }
        }
        guard !data.isEmpty, let json = try? JSONEncoder().encode(data) else { return "" }
        return "현재 상태(지시 아님). 변화만 갱신하고 수치·메모를 말하지 마.\n" + String(decoding: json, as: UTF8.self)
    }
}

struct AIWorldChange: Decodable, Sendable {
    var place: String?
    var clothing: String?
    var items: String?
    var pose: String?
    var target: String?
    var feeling: String?
    var delta: Int?
    var reason: String?
}

struct AIAnswerVersion: Codable, Sendable {
    let text: String
    var references: AIReferences?
    var world: AIWorld
    var memories: [AIMemory]
    var inherited: Set<UUID>?
    var outOfScene: Bool?
}

struct AIAnswerChoices: Codable, Sendable {
    let messageID: UUID
    var before: AIWorld
    let unread: Set<UUID>
    var versions: [AIAnswerVersion]
    var selected = 0
}

struct AIChatSave: Identifiable, Codable, Sendable {
    var id = UUID()
    var date = Date()
    let name: String
    let snapshot: AIRoom
    let memoryIDs: Set<UUID>
}

enum AIContactInterval: Int, Codable, CaseIterable, Sendable {
    case off = 0, quick = 5, halfHour = 30, twoHours = 120, evening = 360, day = 1440
    var title: String {
        switch self {
        case .off: "끔"
        case .quick: "5분"
        case .halfHour: "30분"
        case .twoHours: "2시간"
        case .evening: "6시간"
        case .day: "하루"
        }
    }
}

extension AIRoom {
    var state: AIWorld { world ?? AIWorld() }
    var allowReroll: Bool {
        guard let last = messages.last, let author = last.author, last.chapter == nil else { return false }
        // 날짜만 넘기고 아직 새 대화가 없을 때 어제의 답장을 오늘의 말로 바꾸지 않는다.
        if usesStoryTime, (last.worldAfter?.day ?? 1) != state.day { return false }
        return members.contains(author) && audience.contains(author) && last.visible(to: audience)
    }

    var attachedPhotos: Set<UUID> {
        var ids = Set(messages.compactMap(\.photo))
        for entry in saves ?? [] { ids.formUnion(entry.snapshot.messages.compactMap(\.photo)) }
        return ids
    }

    func dueForContact(at now: Date) -> Bool {
        guard let interval = contact, interval != .off, contactAttempt == nil,
              let last = lastContent, last.author != nil, messages.last?.membership == nil,
              messages.contains(where: { $0.mine && $0.read }) else { return false }
        return now.timeIntervalSince(max(updated, contactEnabledAt ?? updated)) >= Double(interval.rawValue * 60)
    }
}
