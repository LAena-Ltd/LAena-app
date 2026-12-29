import Foundation

/// 메시지가 없는 시점의 편집도 순서대로 보관한다. 자동 변화는 메시지에 저장한 상태에서 계산한다.
struct AIHistoryEdit: Identifiable, Codable, Sendable {
    var id = UUID()
    let count: Int
    var world: AIWorld?
    var previousRelationship: String?
    var relationship: String?
    var beforeReply = false
    // 1.8.4부터 사용자가 확인한 시계 편집과 구버전 답변에서 복사된 상태를 구별한다.
    var explicitClock: Bool?
}

extension AIRoom {
    mutating func noteEdit(world: AIWorld? = nil, from: String? = nil, to: String? = nil) {
        guard world != nil || from != to else { return }
        if historyEdits == nil { historyEdits = [] }
        historyEdits?.append(AIHistoryEdit(count: messages.count, world: world,
                                            previousRelationship: from, relationship: to,
                                            explicitClock: world == nil ? nil : true))
    }

    /// 저장, 초대 취소, 리롤에서 동일한 시점의 장면을 참조한다.
    func worldAt(_ count: Int) -> AIWorld? {
        if let edit = historyEdits?.last(where: { $0.count == count && !$0.beforeReply && $0.world != nil }) {
            return edit.world
        }
        return count > 0 ? messages[count - 1].worldAfter : nil
    }

    mutating func trimHistory(to count: Int) {
        if let later = historyEdits?.first(where: { $0.count > count && $0.previousRelationship != nil }) {
            romance?.relationship = later.previousRelationship ?? ""
        }
        historyEdits?.removeAll { $0.count > count }
    }
}

struct AIHistoryEntry: Identifiable, Sendable {
    enum Category: String, CaseIterable, Sendable { case scene = "장면", relationship = "관계" }

    struct Change: Sendable {
        let category: Category
        let label: String
        var before = ""
        var after = ""
        var detail = ""
        var delta: Int?
    }

    let id: UUID
    let messageID: UUID?
    let title: String
    let time: String
    let place: String
    let quote: String
    let changes: [Change]

    func filtered(by category: Category?, query: String) -> Self? {
        let subset = changes.filter { category == nil || $0.category == category }
        guard !subset.isEmpty else { return nil }
        if !query.isEmpty {
            let content = [title, time, place, quote] + subset.flatMap { [$0.label, $0.before, $0.after, $0.detail] }
            guard content.contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return nil }
        }
        return Self(id: id, messageID: messageID, title: title, time: time, place: place, quote: quote, changes: subset)
    }
}

private extension AIWorld {
    func changes(since old: AIWorld, name: (UUID) -> String) -> [AIHistoryEntry.Change] {
        var values: [AIHistoryEntry.Change] = []
        func compare(_ label: String, _ before: String, _ after: String) {
            guard before != after else { return }
            values.append(.init(category: .scene, label: label, before: before, after: after))
        }
        if old.day != day { compare("극중 날짜", "\(old.day)일차", "\(day)일차") }
        compare("극중 시간", old.localTime, localTime)
        compare("장소", old.place, place)
        let people = Set((lives ?? [:]).keys).union((old.lives ?? [:]).keys)
        for id in people.sorted(by: { $0.uuidString < $1.uuidString }) {
            let a = old.life(id), b = life(id)
            if a.together != b.together || a.awayPlace != b.awayPlace {
                compare(name(id) + " · 위치", a.status(at: old, scene: true), b.status(at: self, scene: true))
            }
            compare(name(id) + " · 일과", a.routine.rawValue, b.routine.rawValue)
            for key in AIStoryLife.Feeling.allCases where a[key] != b[key] {
                values.append(.init(category: .relationship, label: name(id) + " · " + key.rawValue,
                                    before: String(a[key]), after: String(b[key]), delta: b[key] - a[key]))
            }
        }
        if plans != old.plans {
            func label(_ plan: AIStoryPlan?) -> String {
                guard let plan else { return "" }
                return "\(name(plan.owner)) · \(plan.label) · \(plan.title)" + (plan.prompted ? " (반영함)" : "")
            }
            for plan in plans ?? [] {
                compare("약속", label(old.plans?.first { $0.id == plan.id }), label(plan))
            }
            for plan in old.plans ?? [] where plans?.contains(where: { $0.id == plan.id }) != true {
                compare("약속", label(plan), "")
            }
        }
        for id in Set(actors.keys).union(old.actors.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            let before = old.actors[id] ?? AIActorState()
            let after = actors[id] ?? AIActorState()
            guard before != after else { continue }
            let prefix = name(id) + " · "
            compare(prefix + "복장", before.clothing, after.clothing)
            compare(prefix + "소지품", before.items, after.items)
            compare(prefix + "동작", before.pose, after.pose)
        }
        let removed = old.bonds.filter { prior in
            !bonds.contains { $0.source == prior.source && $0.target == prior.target }
        }
        for pair in bonds + removed {
            let a = bond(from: pair.source, to: pair.target)
            let b = old.bond(from: pair.source, to: pair.target)
            guard a != b else { continue }
            let delta = a.affinity - b.affinity
            values.append(.init(category: .relationship, label: "\(name(a.source)) → \(name(a.target))",
                                before: "\(b.kind.rawValue) \(b.affinity)", after: "\(a.kind.rawValue) \(a.affinity)",
                                detail: removed.contains(pair) ? "관계 초기화" : a.reason, delta: delta == 0 ? nil : delta))
        }
        return values
    }
}

extension AIRoom {
    /// 읽을 때만 계산한다. 저장본에는 선택한 답변과 연결된 메시지, 직접 편집한 내역만 남는다.
    func history(profiles: [AIProfile], memories: [AIMemory]) -> [AIHistoryEntry] {
        var names: [UUID: String] = [:]
        for m in messages {
            if let id = m.author ?? m.memberID { names[id] = m.name }
        }
        let byName = Dictionary(grouping: profiles, by: \.name)
        for p in profiles {
            names[p.id] = (byName[p.name]?.count ?? 0) > 1 ? "\(p.name) \(p.mention)" : p.name
        }
        func name(_ id: UUID) -> String { names[id] ?? "이전 참여자" }
        let edits = Dictionary(grouping: historyEdits ?? [], by: \.count)
        var notes: [UUID: AIMemory] = [:]
        for note in memories where note.kind == .relationship { notes[note.id] = note }
        var world = AIWorld()
        var result: [AIHistoryEntry] = []

        func record(_ id: UUID, _ title: String, _ message: AIMessage?, _ next: AIWorld?,
                    extra: [AIHistoryEntry.Change] = [], quote: String = "") {
            var changes = extra
            if let next, next != world {
                if message?.membership == nil || id != message?.id {
                    changes += next.changes(since: world, name: name)
                }
                world = next
            }
            guard !changes.isEmpty else { return }
            result.append(.init(id: id, messageID: message?.id, title: title, time: world.day > 1 ? world.storyStamp : world.time,
                                place: world.place, quote: quote, changes: changes))
        }
        func manual(_ edit: AIHistoryEdit, at message: AIMessage?) {
            var changes: [AIHistoryEntry.Change] = []
            if let from = edit.previousRelationship, let to = edit.relationship, from != to {
                changes.append(.init(category: .relationship, label: "관계 설정", before: from, after: to))
            }
            record(edit.id, "직접 수정", message, edit.world, extra: changes)
        }
        for edit in edits[0] ?? [] { manual(edit, at: nil) }
        for (index, message) in messages.enumerated() {
            let revisions = edits[index + 1] ?? []
            for edit in revisions where edit.beforeReply { manual(edit, at: message) }
            var changes: [AIHistoryEntry.Change] = []
            var title = message.name
            var next = message.worldAfter
            if let chapter = message.chapter {
                title = chapter.isCut ? "장면 전환" : "첫 장면"
                if chapter.isCut && next == nil {
                    var cleared = world
                    cleared.resetScene()
                    next = cleared
                }
                changes.append(.init(category: .scene, label: title, detail: message.text))
            } else if message.membership != nil {
                title = message.text
            }
            for id in (message.replyMemoryIDs ?? []).sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let note = notes[id] else { continue }
                changes.append(.init(category: .relationship, label: "\(name(note.owner)) → 나",
                                     detail: note.text, delta: note.affinity == 0 ? nil : note.affinity))
            }
            let quote = message.chapter == nil && message.membership == nil ? String(message.preview.prefix(180)) : ""
            record(message.id, title, message, next, extra: changes, quote: quote)
            for edit in revisions where !edit.beforeReply { manual(edit, at: message) }
        }
        return result.reversed()
    }
}
