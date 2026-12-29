import Foundation

/// 기기 시계와 무관한 극중 일과. 함께 있는 동안은 실제 장면이 일과보다 우선한다.
struct AIStoryLife: Codable, Equatable, Sendable {
    enum Routine: String, Codable, CaseIterable {
        case day = "주간", night = "야간", free = "자유"
    }
    enum Feeling: String, Codable, CaseIterable {
        case trust = "신뢰", jealousy = "질투", hurt = "서운함", attachment = "애착", anger = "화남"
        var initial: Int { self == .trust ? 50 : (self == .attachment ? 30 : 0) }
    }
    var routine: Routine = .day
    var workplace = ""
    var together = true
    var awayPlace = ""
    private var feelings: [Feeling: Int] = [:]

    subscript(_ key: Feeling) -> Int {
        get { feelings[key] ?? key.initial }
        set { feelings[key] = min(100, max(0, newValue)) }
    }

    func activity(at world: AIWorld) -> (place: String, action: String) {
        let work = workplace.isEmpty ? "일터" : workplace
        guard let minutes = world.storyMinutes else { return ("", "시간 미정") }
        let hour = (minutes / 60 + (routine == .night ? 12 : 0)) % 24
        switch hour {
        case 0..<7, 23: return ("집", "수면 중")
        case 7, 19: return ("집", "식사 중")
        case 8 where routine != .free: return ("이동 중", "출근 중")
        case 12: return (routine == .free ? "집" : work, "식사 중")
        case 9..<18 where routine != .free: return (work, "일과 중")
        case 18 where routine != .free: return ("이동 중", "퇴근 중")
        default: return ("집", "휴식 중")
        }
    }

    func status(at world: AIWorld, scene: Bool) -> String {
        if scene && together { return "함께 있음" }
        if scene && !awayPlace.isEmpty { return awayPlace + " · 따로 있음" }
        let current = activity(at: world)
        return [current.place, current.action].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // 실제 선택된 인물의 대사·지문에 드러난 감정만 작게 반영한다. 사용자 지시로 점수를 지정할 수 없다.
    mutating func react(to reply: AIReply) {
        let line = reply.text.replacingOccurrences(of: #"[^.!?。？\n]*[?？]"#, with: "", options: .regularExpression)
            .filter { !$0.isWhitespace }
        func said(_ words: String...) -> Bool { words.contains(where: line.contains) }
        if said("믿을게", "믿어도되겠", "널믿어", "든든해", "안심이돼") { self[.trust] += 3 }
        if said("믿기힘들", "못믿겠", "배신감") { self[.trust] -= 5 }
        if said("보고싶었", "곁에있고싶", "소중해", "사랑해") { self[.attachment] += 3 }
        if said("질투나", "질투가나", "질투가났", "질투심에") { self[.jealousy] += 6 }
        if said("서운해", "섭섭해", "서운했", "상처받았") { self[.hurt] += 6 }
        if said("화났어", "화가나", "화가났", "화난표정", "화가치밀") { self[.anger] += 7 }
        if said("오해가풀", "이젠괜찮아", "화풀렸", "화가풀", "용서할게") {
            self[.hurt] -= 5
            self[.anger] -= 6
            self[.jealousy] -= 4
        }
    }

    var emotionalHint: String {
        Feeling.allCases.filter { self[$0] != $0.initial }
            .sorted { abs(self[$0] - $0.initial) > abs(self[$1] - $1.initial) }
            .prefix(2).map { "\($0.rawValue) \(self[$0])/100" }.joined(separator: ", ")
    }

    func sleeping(at world: AIWorld) -> Bool { activity(at: world).action == "수면 중" }
}

struct AIStoryPlan: Identifiable, Codable, Equatable, Sendable {
    static let capacity = 20
    var id = UUID()
    var owner: UUID
    var day: Int
    var minutes: Int?
    var title: String
    var audience: Set<UUID>
    var prompted = false

    var label: String {
        "\(day)일차" + (minutes.map { " · " + AIStoryClock.clockLabel($0) } ?? "")
    }

    func due(in world: AIWorld) -> Bool {
        guard !prompted, day == world.day else { return false }
        guard let minutes else { return true }
        return (world.storyMinutes ?? -1) >= minutes
    }

    static func inferred(_ text: String, in world: AIWorld, owner: UUID, audience: Set<UUID>) -> Self? {
        // 행동 속 ‘다음 날’은 시계가 이미 처리했다. 약속으로 한 말만 따로 읽는다.
        let line = text.replacingOccurrences(of: #"[(（][^()（）]*[)）]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count <= 120, AIMemoryNote.eligible(line),
              line.range(of: #"취소|못\s*만|안\s*만|말자|미루|미뤘|였는데|했다면|[?？]"#, options: .regularExpression) == nil,
              line.range(of: #"만나자|만나기로|보자|보기로|하기로\s*했|약속했|같이\s*가자|가져[갈올]게|돌려줄게"#,
                         options: .regularExpression) != nil else { return nil }
        let dates = [("모레", 2), ("내일", 1), ("오늘", 0), ("이틀 뒤", 2), ("하루 뒤", 1), ("다음 날", 1)]
        guard let (cue, offset) = dates.first(where: { line.contains($0.0) }) else { return nil }
        let minutes = AIStoryClock.appointmentMinutes(in: line)
        let title = line.replacingOccurrences(of: cue, with: "").trimmingCharacters(in: .whitespaces)
        return Self(owner: owner, day: world.day + offset, minutes: minutes,
                    title: String(title.prefix(80)), audience: audience)
    }
}

extension AIWorld {
    var storyMinutes: Int? {
        let value = AIStoryClock.Stamp(time)?.clock ?? localTime
        return AIStoryClock.minutes(value) ?? ["새벽": 300, "아침": 480, "오전": 600, "점심": 720,
                                               "낮": 780, "오후": 900, "저녁": 1140, "밤": 1320][value]
    }

    func life(_ id: UUID) -> AIStoryLife { lives?[id] ?? AIStoryLife() }

    mutating func setLife(_ life: AIStoryLife, for id: UUID) {
        let previous = self.life(id)
        guard life != previous else { return }
        if previous.together && !life.together { actors[id] = nil }
        if !previous.together && life.together { actors.removeAll() }
        if lives == nil { lives = [:] }
        lives?[id] = life
    }

    mutating func applyPresence(_ text: String, members: [AIProfile]) {
        let prefix = String(text.prefix(240))
        // 완료된 지문만 해석한다. ‘내일 각자 집에 가자’ 같은 대사는 제외한다.
        for part in prefix.matches(of: #/[(（]([^()（）\n]+)[)）]/#) {
            let action = part.1.filter { !$0.isWhitespace && $0 != "." }
            let meet = action.hasSuffix("다시만난다") || action.hasSuffix("합류한다") ||
                (action.contains("함께") && action.hasSuffix("도착한다"))
            let leave = action.hasSuffix("각자집으로돌아간다") || action.hasSuffix("자리를떠난다") ||
                action.hasSuffix("각자헤어진다") || action.hasSuffix("나간다") ||
                (action.contains("혼자") && action.hasSuffix("도착한다"))
            guard meet || leave else { continue }
            let named = members.filter { person in
                let name = person.name.filter { !$0.isWhitespace }
                if action.contains(person.mention) { return true }
                return !name.isEmpty && ["가", "이", "는", "은", "와", "과", "랑"].contains { action.contains(name + $0) }
            }
            for person in named.isEmpty ? members : named {
                var state = life(person.id)
                state.together = meet
                state.awayPlace = ""
                setLife(state, for: person.id)
            }
        }
    }

    var schedule: [AIStoryPlan] {
        (plans ?? []).sorted { ($0.day, $0.minutes ?? -1) < ($1.day, $1.minutes ?? -1) }
    }

    mutating func addPlan(_ plan: AIStoryPlan) {
        var list = plans ?? []
        guard !list.contains(where: {
            $0.day == plan.day && $0.owner == plan.owner && $0.title == plan.title && $0.minutes == plan.minutes
        }) else { return }
        if list.count >= AIStoryPlan.capacity {
            guard let old = list.firstIndex(where: { $0.day < day || $0.prompted }) else { return }
            list.remove(at: old)
        }
        list.append(plan)
        plans = list
    }

    // 한 번의 기존 답장에 최대 한 건. 아직 오지 않은 시각을 약속 때문에 앞당기지 않는다.
    func reminder(for turn: AITurn) -> AIStoryPlan? {
        guard turn.usesStoryTime else { return nil }
        let present = Set(turn.members.map(\.id))
        return schedule.first { plan in
            plan.due(in: self) && plan.audience.isSuperset(of: present) && turn.speakers.contains { $0.id == plan.owner }
        }
    }

    func storyHints(for turn: AITurn) -> [[String: String]] {
        var hints: [[String: String]] = []
        if let plan = reminder(for: turn), let owner = turn.speakers.first(where: { $0.id == plan.owner }) {
            hints.append(["id": owner.handle, "오늘 먼저 꺼낼 약속": plan.title, "예정": plan.label])
        }
        for p in turn.speakers {
            let person = life(p.id)
            var hint = [String: String]()
            if storyMinutes != nil {
                if !turn.usesActions { hint["일과"] = person.status(at: self, scene: false) }
                else if let last = turn.messages.last, last.mine,
                        last.text.range(of: #"다시\s*만|합류|뭐\s*했|일과|출근|퇴근|잘\s*잤|밥\s*먹"#, options: .regularExpression) != nil {
                    hint["평소 이 시각(현재 장면 우선)"] = person.status(at: self, scene: false)
                }
            }
            if !person.emotionalHint.isEmpty { hint["감정"] = person.emotionalHint }
            if !hint.isEmpty {
                hint["id"] = p.handle
                hints.append(hint)
            }
            if hints.count == 3 { break }
        }
        return hints
    }

    mutating func applyStoryReply(_ reply: AIReply, turn: AITurn, first: Bool) {
        let author = reply.profile.id
        apply(reply.change, by: author, turn: turn)
        guard turn.usesStoryTime, turn.speakers.contains(where: { $0.id == author }) else { return }
        var state = life(author)
        state.react(to: reply)
        setLife(state, for: author)
        if let plan = turn.world.reminder(for: turn), plan.owner == author,
           let index = plans?.firstIndex(where: { $0.id == plan.id }) {
            plans?[index].prompted = true
        }
        guard first, turn.memory.collecting, turn.memory.owners.contains(author),
              let last = turn.currentMessages.last, last.mine, !last.read, last.photo == nil,
              reply.text.range(of: #"못\s*(?:가|만나|갈)|어려울\s*것|취소하|안\s*돼|거절할"#, options: .regularExpression) == nil else { return }
        let present = Set(turn.members.map(\.id))
        let note = reply.note?.kind == .promise ? reply.note?.text : nil
        if let plan = [last.text, note].compactMap({ $0 }).lazy.compactMap({
            AIStoryPlan.inferred($0, in: turn.world, owner: author, audience: present)
        }).first { addPlan(plan) }
    }
}

extension AIMessage {
    func visible(to audience: Set<UUID>) -> Bool { witnesses?.isSuperset(of: audience) ?? true }

    func addressed(in people: [AIProfile]) -> [AIProfile] {
        let tokens = Set(text.lowercased().split {
            !$0.isLetter && !$0.isNumber && $0 != "@" && $0 != "_"
        }.map(String.init))
        return people.filter { tokens.contains($0.mention.lowercased()) }
    }
}

extension AIRoom {
    var audience: Set<UUID> {
        usesActions ? Set(members.filter { state.life($0).together }) : Set(members)
    }
}
