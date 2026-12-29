import Foundation
import Observation

@MainActor
@Observable
final class AIChatStore {
    typealias Transport = @Sendable (AITurn, String) async throws -> AIResponse
    typealias Assistant = @Sendable (AIAssist, String) async throws -> [String]

    private(set) var archive: AIArchive
    private(set) var typing: [UUID: String] = [:]
    private(set) var failures: [UUID: String] = [:]
    private(set) var ideas: [UUID: AIReplyIdeas] = [:]
    var alert: String?
    let directory: URL
    private let transport: Transport
    private let assistant: Assistant
    private let readKey: () -> String?
    private let defaults: UserDefaults
    private var unreadable = false
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var ideaJobs: [UUID: Task<Void, Never>] = [:]
    private var index: URL { directory.appending(path: "conversations.json") }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "AI", directoryHint: .isDirectory),
         defaults: UserDefaults = .standard, readKey: @escaping () -> String?,
         transport: @escaping Transport = { try await AIGemini.send($0, key: $1) },
         assistant: @escaping Assistant = { try await AIGemini.assist($0, key: $1) }) {
        self.directory = directory
        self.defaults = defaults
        self.readKey = readKey
        self.transport = transport
        self.assistant = assistant
        archive = AIArchive(profiles: [], rooms: [])
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: index.path) {
                archive = try JSONDecoder().decode(AIArchive.self, from: Data(contentsOf: index))
                archive.identifyLegacyExamples()
                archive.upgradeStoryStyle()
                let profiles = archive.profiles
                for i in archive.rooms.indices where archive.rooms[i].returnPoints == nil {
                    archive.rooms[i].recoverInvitations(profiles: profiles)
                }
                archive.recoverAffinity()
                var migratedClock = false
                for i in archive.rooms.indices {
                    if archive.rooms[i].recoverStoryDays() { migratedClock = true }
                }
                if archive.memory == nil {
                    archive.memory = AIMemoryBook.importing(archive)
                    try save(archive)
                } else if migratedClock {
                    try save(archive)
                }
            } else {
                archive = .firstLaunch()
                try save(archive)
            }
        } catch {
            unreadable = true
            alert = AIChatFailure.storage.localizedDescription
        }
    }

    var memory: AIMemoryBook { archive.memory ?? AIMemoryBook() }

    func setMemory(_ enabled: Bool, for owner: UUID? = nil) throws {
        try changeMemory(owner) { book in
            if let owner {
                if enabled { book.paused.remove(owner) } else { book.paused.insert(owner) }
            } else {
                book.enabled = enabled
            }
        }
    }

    func editMemory(_ entry: AIMemory) throws {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 200 else { throw ValidationError("기억은 1~200자로 적어 주세요.") }
        try changeMemory(entry.owner) { book in
            guard let i = book.items.firstIndex(where: { $0.id == entry.id && $0.owner == entry.owner }) else {
                throw ValidationError("이미 삭제된 기억입니다.")
            }
            book.items[i].text = text
            book.items[i].kind = entry.kind
            book.items[i].affinity = entry.kind == .relationship ? min(3, max(-3, entry.affinity)) : 0
            book.items[i].edited = true
        }
    }

    func deleteMemory(for owner: UUID, id: UUID? = nil) throws {
        try changeMemory(owner, includingTrash: true) { book in
            book.items.removeAll { $0.owner == owner && (id == nil || $0.id == id) }
        }
    }

    private func changeMemory(_ owner: UUID?, includingTrash: Bool = false, _ update: (inout AIMemoryBook) throws -> Void) throws {
        var next = archive
        var book = memory
        try update(&book)
        if includingTrash, let hidden = next.trashedMemories {
            var prior = AIMemoryBook(items: hidden)
            try update(&prior)
            next.trashedMemories = prior.items
        }
        if var entries = next.trash {
            for i in entries.indices {
                for j in entries[i].rooms.indices where owner.map(entries[i].rooms[j].members.contains) ?? true {
                    entries[i].rooms[j].choices = nil
                }
            }
            next.trash = entries
        }
        for i in next.rooms.indices where owner.map(next.rooms[i].members.contains) ?? true {
            // 편집하거나 삭제한 기억이 이전 답변 선택으로 다시 생기지 않도록 한다.
            next.rooms[i].choices = nil
        }
        next.memory = book
        try save(next)
        // 이전 설정으로 보낸 요청의 응답이 삭제한 기억을 다시 만들지 않도록 한다.
        for room in next.rooms where owner.map(room.members.contains) ?? true { stop(room.id) }
    }

    var profiles: [AIProfile] { archive.profiles.filter { archive.enabled($0.builtInKey) } }
    var rooms: [AIRoom] { archive.rooms.filter { !members($0).isEmpty }.sorted { $0.updated > $1.updated } }

    func profile(_ id: UUID) -> AIProfile? {
        archive.profiles.first { $0.id == id && archive.enabled($0.builtInKey) }
    }

    func room(_ id: UUID) -> AIRoom? { archive.rooms.first { $0.id == id && !members($0).isEmpty } }
    func members(_ room: AIRoom) -> [AIProfile] { room.members.compactMap(profile) }

    // 잠시 꺼 둔 멤버가 돌아올 때도 방의 표현 범위를 유지한다.
    func playMode(_ room: AIRoom) -> AIPlayMode {
        AIPlayMode(archive.profiles.filter { room.members.contains($0.id) })
    }

    func setEnabled(_ enabled: Bool, keys: Set<String>) throws {
        var next = archive
        var disabled = next.disabledBuiltIns ?? []
        if enabled { disabled.subtract(keys) } else { disabled.formUnion(keys) }
        next.disabledBuiltIns = disabled
        let affected = Set(archive.profiles.filter {
            $0.builtInKey.map(keys.contains) == true && archive.enabled($0.builtInKey) != next.enabled($0.builtInKey)
        }.map(\.id))
        try save(next)
        for room in next.rooms where !affected.isDisjoint(with: room.members) { stop(room.id) }
    }

    // MARK: 휴지통

    var trash: [AITrashItem] { archive.trash ?? [] }

    private static var originals: [AIProfile] {
        AICharacter.all.map(\.profile) + AIRomanceStory.all.map(\.profile) + AIProfile.examples()
    }

    var recoverableDefaults: [AIProfile] {
        let held = Set(trash.compactMap { $0.profile?.builtInKey })
        return Self.originals.filter {
            guard let key = $0.builtInKey else { return false }
            return archive.deletedBuiltIns?.contains(key) == true && !held.contains(key)
        }
    }

    func resetDefault(_ key: String) throws {
        guard var original = recoverableDefaults.first(where: { $0.builtInKey == key }) else { return }
        var next = archive
        next.deletedBuiltIns?.remove(key)
        next.disabledBuiltIns?.remove(key)
        if !next.profiles.contains(where: { $0.builtInKey == key }) {
            original.handle = availableHandle(original.handle)
            next.profiles.insert(original, at: 0)
        }
        try save(next)
    }

    private func moveToTrash(_ entry: AITrashItem, in source: AIArchive) throws {
        var next = source
        next.trash = [entry] + trash
        next.reconcileTrash()
        // 보관 중인 방에서 생성된 답장이 뒤늦게 도착하지 않도록 저장 성공 후에만 중지한다.
        let heldRooms = Set(entry.rooms.map(\.id))
        let owners = Set(memory.items.lazy.filter { heldRooms.contains($0.roomID) }.map(\.owner))
        try save(next)
        for room in entry.rooms { stop(room.id) }
        for room in next.rooms where entry.departures[room.id] != nil || !owners.isDisjoint(with: room.members) {
            stop(room.id)
        }
    }

    func restoreTrash(_ id: UUID) throws {
        guard let entry = trash.first(where: { $0.id == id }) else { return }
        var next = archive
        next.trash?.removeAll { $0.id == id }
        var changed = Set<UUID>()
        if var person = entry.profile {
            guard !next.profiles.contains(where: { $0.id == person.id }) else {
                throw ValidationError("이미 복구된 계정이에요.")
            }
            if let key = person.builtInKey {
                next.deletedBuiltIns?.remove(key)
                next.disabledBuiltIns?.remove(key)
            }
            person.handle = availableHandle(person.handle)
            next.profiles.insert(person, at: 0)
            if entry.wasPaused { next.memory?.paused.insert(person.id) }
            // 퇴장 후 대화가 계속된 방에는 자동으로 다시 초대하지 않는다.
            for i in next.rooms.indices {
                guard let departure = entry.departures[next.rooms[i].id],
                      next.rooms[i].messages.last?.id == departure,
                      !next.rooms[i].members.contains(person.id) else { continue }
                let roster = next.rooms[i].members + [person.id]
                updateMembers(in: &next.rooms[i], to: roster, restoring: person)
                changed.insert(next.rooms[i].id)
            }
        }
        let profiles = Set(next.profiles.map(\.id))
        for var room in entry.rooms {
            room.recoverStoryDays()
            guard Set(room.members).isSubset(of: profiles) else {
                throw ValidationError("이 방에 참여했던 AI를 휴지통에서 먼저 복구해 주세요.")
            }
            guard !next.rooms.contains(where: { $0.id == room.id }) else {
                throw ValidationError("이미 복구된 채팅방이에요.")
            }
            if let contact = room.contact, contact != .off { room.contactEnabledAt = Date() }
            next.rooms.insert(room, at: 0)
        }
        next.reconcileTrash()
        try save(next)
        for id in changed { stop(id) }
    }

    func purgeTrash(_ id: UUID) throws {
        guard let entry = trash.first(where: { $0.id == id }) else { return }
        var next = archive
        next.trash?.removeAll { $0.id == id }
        if let person = entry.profile, next.trash?.contains(where: {
            $0.rooms.contains { $0.members.contains(person.id) }
        }) == true {
            throw ValidationError("이 AI가 참여한 휴지통 채팅방을 먼저 복구하거나 영구 삭제해 주세요.")
        }
        next.reconcileTrash()
        try save(next)
        if let avatar = entry.profile?.avatar { discard(avatar) }
        for room in entry.rooms { room.attachedPhotos.forEach(discard) }
    }

    func deletionNotice(_ person: AIProfile) -> String {
        let count = archive.rooms.filter { $0.members == [person.id] }.count
        return "\(person.mention) 계정과 기억, 이 AI만 있는 방 \(count)개를 사진과 함께 휴지통에 보관해요. 단체방에서는 나가고 대화는 남아요. AI 설정에서 복구할 수 있어요."
    }

    func deleteBuiltIn(_ key: String) throws {
        guard archive.deletedBuiltIns?.contains(key) != true else { return }
        if let person = archive.profiles.first(where: { $0.builtInKey == key }) {
            try removeProfile(person)
        } else if let original = Self.originals.first(where: { $0.builtInKey == key }) {
            var next = archive
            next.deletedBuiltIns = (next.deletedBuiltIns ?? []).union([key])
            next.disabledBuiltIns?.remove(key)
            try moveToTrash(AITrashItem(name: original.name, profile: original), in: next)
        }
    }

    func title(_ room: AIRoom) -> String {
        room.title.isEmpty ? members(room).map(\.name).joined(separator: ", ") : room.title
    }

    private func save(_ next: AIArchive) throws {
        guard !unreadable else { throw AIChatFailure.storage }
        try JSONEncoder().encode(next).write(to: index, options: .atomic)
        archive = next
    }

    private func write(_ data: Data) throws -> UUID {
        let id = UUID()
        try data.write(to: AITurn.file(id, at: directory), options: .atomic)
        return id
    }

    private func discard(_ id: UUID) {
        // 복원한 방과 초대 후 방은 기존 첨부 파일을 공유한다.
        guard !archive.profiles.contains(where: { $0.avatar == id }),
              !archive.rooms.contains(where: { $0.attachedPhotos.contains(id) }),
              !trash.contains(where: { entry in
                  entry.profile?.avatar == id || entry.rooms.contains { $0.attachedPhotos.contains(id) }
              }) else { return }
        try? FileManager.default.removeItem(at: AITurn.file(id, at: directory))
    }

    func storeProfile(_ value: AIProfile, photo: Data?) throws {
        var next = archive
        guard !trash.contains(where: { $0.profile?.id == value.id }) else {
            throw ValidationError("휴지통에서 해당 AI를 먼저 복구해 주세요.")
        }
        guard archive.enabled(value.builtInKey) else { throw ValidationError("사용하지 않는 기본 캐릭터입니다.") }
        var edited = value
        if profile(value.id) == nil {
            edited.handle = availableHandle(value.handle)
        } else if archive.profiles.contains(where: { $0.id != value.id && $0.handle.lowercased() == value.handle.lowercased() }) {
            throw ValidationError("이미 사용하는 계정 이름입니다.")
        }
        let old = profile(value.id)?.avatar
        if let photo { edited.avatar = try write(photo) }
        if let i = next.profiles.firstIndex(where: { $0.id == value.id }) {
            next.profiles[i] = edited
        } else {
            next.profiles.insert(edited, at: 0)
        }
        do {
            try save(next)
            if let old, old != edited.avatar { discard(old) }
        } catch {
            if let image = edited.avatar, photo != nil { discard(image) }
            throw error
        }
    }

    func removeProfile(_ profile: AIProfile) throws {
        guard let profile = archive.profiles.first(where: { $0.id == profile.id }) else { return }
        var next = archive
        var entry = AITrashItem(name: profile.name, profile: profile, wasPaused: memory.paused.contains(profile.id))
        if let key = profile.builtInKey {
            next.deletedBuiltIns = (next.deletedBuiltIns ?? []).union([key])
            next.disabledBuiltIns?.remove(key)
        }
        for i in next.rooms.indices.reversed() where next.rooms[i].members.contains(profile.id) {
            let remaining = next.rooms[i].members.filter { $0 != profile.id }
            if remaining.isEmpty {
                entry.rooms.append(next.rooms.remove(at: i))
            } else {
                updateMembers(in: &next.rooms[i], to: remaining)
                entry.departures[next.rooms[i].id] = next.rooms[i].messages.last?.id
            }
        }
        next.profiles.removeAll { $0.id == profile.id }
        next.memory?.paused.remove(profile.id)
        try moveToTrash(entry, in: next)
    }

    struct ValidationError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    func availableHandle(_ source: String) -> String {
        let handles = Set(archive.profiles.map { $0.handle.lowercased() })
        var candidate = source
        var suffix = 2
        while handles.contains(candidate.lowercased()) {
            let tail = "_\(suffix)"
            candidate = String(source.prefix(24 - tail.count)) + tail
            suffix += 1
        }
        return candidate
    }

    /// 원본에서 처음 추가할 때만 복사한다. 직접 고친 이름, 말투와 사진은 다시 덮지 않는다.
    func addCharacter(_ character: AICharacter) throws -> AIProfile {
        guard archive.enabled(character.profile.builtInKey) else { throw ValidationError("사용하지 않는 캐릭터입니다.") }
        if let current = archive.profiles.first(where: { $0.characterID == character.id }) { return current }
        var person = character.profile
        person.handle = availableHandle(person.handle)
        try storeProfile(person, photo: nil)
        return person
    }

    func freeChat(with id: UUID, romance: Bool, fresh: Bool = false) throws -> UUID {
        guard profile(id) != nil else { throw ValidationError("프로필을 찾을 수 없어요.") }
        if !fresh, let room = archive.rooms.first(where: {
            $0.wasGroup != true && $0.members == [id] && ($0.romance != nil) == romance && $0.romance?.storyID == nil &&
            $0.messages.first?.chapter != .opening
        }) { return room.id }
        let room = AIRoom(members: [id], search: !romance, romance: romance ? AIRomance() : nil)
        try storeRoom(room)
        return room.id
    }

    /// 프로필과 첫 메시지가 들어 있는 방을 한 번에 저장한다. 이미 편집한 계정은 그대로 둔다.
    func beginStory(_ story: AIRomanceStory, settings: AIRomance) throws -> UUID {
        var next = archive
        guard archive.enabled(story.profile.builtInKey) else { throw ValidationError("사용하지 않는 캐릭터입니다.") }
        var person: AIProfile
        if let old = next.profiles.first(where: { $0.storyID == story.id }) {
            person = old
        } else {
            person = story.profile
            person.handle = availableHandle(person.handle)
            next.profiles.append(person)
        }
        let first = AIMessage(author: person.id, name: person.name, text: story.openingText(settings.style), chapter: .opening)
        var options = settings
        options.storyID = story.id
        var room = AIRoom(title: story.title, members: [person.id], search: false, messages: [first], romance: options)
        room.setOpeningTime()
        next.rooms.insert(room, at: 0)
        try save(next)
        return room.id
    }

    func nextScene(_ id: UUID, description: String) {
        guard room(id)?.romance != nil, !description.isEmpty else { return }
        stop(id)
        do {
            try append(AIMessage(name: "장면 전환", text: description, chapter: .transition), to: id)
        } catch { alert = error.localizedDescription }
    }

    private func updateMembers(in room: inout AIRoom, to ids: [UUID], restoring: AIProfile? = nil) {
        let previous = room.members
        if room.isGroup { room.wasGroup = true }
        room.members = ids
        let before = Set(previous), after = Set(ids)
        guard before != after else { return }
        room.choices = nil
        room.world?.keep(ids)
        // 같은 계정이 다시 참여하면 퇴장 직전의 캐릭터 간 관계를 잇는다.
        for arriving in after.subtracting(before) {
            guard let departure = room.messages.lastIndex(where: { $0.membership == .left && $0.memberID == arriving }),
                  let atDeparture = room.worldAt(departure) else { continue }
            if var life = atDeparture.lives?[arriving] {
                life.together = true
                life.awayPlace = ""
                if room.world == nil { room.world = AIWorld() }
                room.world?.setLife(life, for: arriving)
            }
            for bond in atDeparture.bonds where (bond.source == arriving || bond.target == arriving)
                && after.contains(bond.source) && after.contains(bond.target) {
                if room.world == nil { room.world = AIWorld() }
                room.world?.set(bond)
            }
        }
        // 삭제 직전의 이름도 남기고, 같은 이름의 계정은 핸들로 구분한다.
        var participants = archive.profiles.filter { before.contains($0.id) || after.contains($0.id) }
        if let restoring { participants.append(restoring) }
        func notice(_ id: UUID, _ kind: AIMessage.Membership) -> AIMessage? {
            guard let person = participants.first(where: { $0.id == id }) else { return nil }
            let duplicate = participants.contains { $0.id != id && $0.name == person.name }
            let name = duplicate ? "\(person.name) (\(person.mention))" : person.name
            var entry = AIMessage.notice(kind, name: name, memberID: id)
            entry.worldAfter = room.world
            return entry
        }
        for id in previous where !after.contains(id) {
            if let message = notice(id, .left) { room.messages.append(message) }
        }
        for id in ids where !before.contains(id) {
            if let message = notice(id, .invited) { room.messages.append(message) }
        }
        room.updated = room.messages.last?.date ?? room.updated
    }

    func storeRoom(_ value: AIRoom) throws {
        var next = archive
        guard !trash.contains(where: { $0.rooms.contains { $0.id == value.id } }) else {
            throw ValidationError("휴지통에서 이 방을 먼저 복구해 주세요.")
        }
        let previous = room(value.id)
        guard !members(value).isEmpty, Set(value.members).count == value.members.count,
              value.members.allSatisfy({ profile($0) != nil || previous?.members.contains($0) == true }) else {
            throw ValidationError("초대할 AI를 골라 주세요.")
        }
        var value = value
        let mode = playMode(value)
        if mode == .roleplay { value.romance?.level = .glance }
        if let i = next.rooms.firstIndex(where: { $0.id == value.id }) {
            // 새 참여자에게 이전 성인 장면과 사진을 전송하지 않는다. 기기에는 그대로 보존한다.
            let old = next.rooms[i]
            if mode == .roleplay, old.romance != nil, playMode(old) == .romance, old.lastContent != nil {
                next.memory?.retire(value.id)
                next.rooms[i].world = nil
                if old.inheritedMemories != nil { next.rooms[i].inheritedMemories = [] }
                next.rooms[i].messages.append(
                    AIMessage(name: "장면 전환", text: AIRoom.memberTransition, chapter: .transition, worldAfter: AIWorld())
                )
            }
            // 설정을 여는 동안 도착한 메시지도 보존한다.
            updateMembers(in: &next.rooms[i], to: value.members)
            if let options = old.romance,
               let invite = next.rooms[i].messages.dropFirst(old.messages.count).first(where: { $0.membership == .invited }) {
                let active = Set(memory.items.lazy.filter { $0.roomID == old.id && !$0.retired }.map(\.id))
                let point = AIStoryReturn(invitation: invite.id, room: old, options: options, activeMemories: active)
                next.rooms[i].returnPoints?.append(point)
            }
            next.rooms[i].title = value.title
            next.rooms[i].limit = value.limit
            next.rooms[i].search = value.search
            next.rooms[i].memoryEnabled = value.memoryEnabled
            next.rooms[i].romance = value.romance
            next.rooms[i].contact = value.contact
            if old.contact != value.contact {
                next.rooms[i].contactEnabledAt = Date()
            }
            if old.romance != value.romance || old.memoryEnabled != value.memoryEnabled {
                next.rooms[i].choices = nil
                let previousWorld = next.rooms[i].state
                if old.usesActions != value.usesActions || old.usesStoryTime != value.usesStoryTime {
                    next.rooms[i].world?.resetScene()
                    if old.usesStoryTime && value.usesStoryTime {
                        next.rooms[i].world?.copyClock(from: previousWorld)
                    } else {
                        next.rooms[i].world?.storyDay = nil
                    }
                }
                let currentWorld = next.rooms[i].state
                next.rooms[i].noteEdit(world: previousWorld == currentWorld ? nil : currentWorld,
                                       from: old.romance?.relationship ?? "", to: value.romance?.relationship ?? "")
            }
        } else {
            if let interval = value.contact, interval != .off { value.contactEnabledAt = Date() }
            if value.messages.isEmpty { value.setOpeningTime() }
            if value.isGroup && value.messages.isEmpty {
                let invited = value.members
                value.members = []
                updateMembers(in: &value, to: invited)
            }
            next.rooms.insert(value, at: 0)
        }
        let changed = previous?.members != value.members || previous?.romance != value.romance ||
            previous?.limit != value.limit || previous?.search != value.search || previous?.contact != value.contact
        try save(next)
        if previous?.memoryEnabled != value.memoryEnabled {
            stopReaders(of: value.id)
        } else if changed { stop(value.id) }
    }

    func restoreStory(_ id: UUID, before invitation: UUID) throws {
        guard let i = archive.rooms.firstIndex(where: { $0.id == id }),
              let points = archive.rooms[i].returnPoints,
              let point = points.first(where: { $0.id == invitation }),
              let invite = archive.rooms[i].messages.firstIndex(where: { $0.id == invitation && $0.membership == .invited }),
              point.count <= invite, !point.members.isEmpty else {
            throw ValidationError("초대 전 대화를 찾을 수 없어요.")
        }
        guard point.members.allSatisfy({ profile($0) != nil }) else {
            throw ValidationError("초대 전 참여자가 삭제되었거나 꺼져 있어요. 기본 캐릭터 관리에서 확인해 주세요.")
        }
        var next = archive
        var saved = next.rooms.remove(at: i)
        let date = saved.messages[invite].date
        var restored = saved
        restored.members = point.members
        restored.title = point.title
        restored.romance = point.options
        if playMode(restored) == .roleplay { restored.romance?.level = .glance }
        restored.search = point.search
        restored.limit = point.limit
        restored.wasGroup = point.wasGroup
        restored.memoryEnabled = point.memoryEnabled
        restored.world = point.world
        restored.inheritedMemories = point.inheritedMemories
        restored.choices = nil
        restored.contact = .off
        saved.contact = .off
        saved.choices = nil
        saved.saves = nil
        restored.messages = Array(saved.messages.prefix(point.count))
        restored.trimHistory(to: point.count)
        restored.recoverStoryDays()
        for j in restored.messages.indices where point.unread.contains(restored.messages[j].id) {
            restored.messages[j].read = false
        }
        restored.returnPoints = points.filter { $0.count < point.count }
        restored.updated = Date()

        saved.inheritedAffinityIDs = memory.affinityIDs(in: saved, rooms: archive.rooms)
        saved.id = UUID()
        saved.title = title(saved) + " · 초대 후"
        saved.wasGroup = true
        saved.returnPoints = []
        // 양쪽에서 이후에 생기는 기억이 다시 상대 장면으로 섞이지 않도록 한다.
        restored.excludedMemoryRooms = (restored.excludedMemoryRooms ?? []).union([saved.id])
        saved.excludedMemoryRooms = (saved.excludedMemoryRooms ?? []).union([id])
        var book = memory
        let sceneStart = restored.messages.last { $0.chapter?.isCut == true }?.date ?? .distantPast
        for j in book.items.indices where book.items[j].roomID == id {
            let item = book.items[j]
            if item.date >= date {
                book.items[j].roomID = saved.id
            } else {
                // 삭제한 기억은 되살리지 않는다. 구버전은 초대 직전 장면의 날짜 범위만 복구한다.
                book.items[j].retired = !(point.activeMemories?.contains(item.id) ?? (item.date >= sceneStart))
            }
        }
        next.memory = book
        next.rooms.insert(contentsOf: [restored, saved], at: 0)
        try save(next)
        stop(id)
    }

    private func stopReaders(of roomID: UUID) {
        let owners = Set(memory.items.lazy.filter { $0.roomID == roomID }.map(\.owner))
        for room in archive.rooms where room.id == roomID || !owners.isDisjoint(with: room.members) { stop(room.id) }
    }

    func removeRoom(_ id: UUID) {
        var next = archive
        guard let index = next.rooms.firstIndex(where: { $0.id == id }) else { return }
        let removed = next.rooms.remove(at: index)
        do {
            try moveToTrash(AITrashItem(name: title(removed), rooms: [removed]), in: next)
        } catch { alert = error.localizedDescription }
    }

    private func append(_ message: AIMessage, to id: UUID, turn: AITurn? = nil, reply: AIReply? = nil,
                        first: Bool = false) throws {
        var next = archive
        guard let i = next.rooms.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        var updated = next.rooms.remove(at: i)
        var message = message
        updated.choices = nil
        if message.mine { updated.contactAttempt = nil }
        // 1건의 사용자 입력을 저장할 때만 진행한다. 단체 답장, 재시도, 리롤에서는 다시 계산하지 않는다.
        let move = updated.usesStoryTime && (message.mine || message.chapter == .transition)
            ? AIStoryClock.move(in: message.text, from: updated.state.time, scene: message.chapter == .transition)
            : nil
        if message.chapter?.isCut == true {
            next.memory?.retire(id)
            if updated.inheritedMemories != nil { updated.inheritedMemories = [] }
            let clock = updated.state
            updated.world?.resetScene()
            if updated.usesStoryTime { updated.world?.copyClock(from: clock) }
        }
        if let move {
            var world = updated.state
            world.moveClock(move)
            updated.world = world
        }
        if updated.usesActions {
            if message.mine || message.chapter == .transition {
                var world = updated.state
                world.applyPresence(message.text, members: members(updated))
                if let place = AIStoryClock.arrival(in: message.text) {
                    let destination = place.replacingOccurrences(of: #"^(혼자|함께|같이)\s+"#, with: "", options: .regularExpression)
                    world.arrive(at: destination)
                }
                if world != updated.state { updated.world = world }
            }
            let audience = updated.audience
            if audience.count < updated.members.count {
                message.witnesses = audience
                message.memoryOwners?.formIntersection(audience)
            }
        }
        message.worldAfter = updated.world
        if let turn, let author = message.author, let reply {
            let before = updated.state
            var world = before
            world.applyStoryReply(reply, turn: turn, first: first)
            if turn.usesStoryTime || turn.isGroup {
                updated.world = world
                message.worldAfter = world
            }
            let existing = Set(memory.items.map(\.id))
            next.memory?.record(turn, in: updated, author: author, note: reply.note, first: first, date: message.date)
            let fresh = next.memory?.items.filter { !existing.contains($0.id) } ?? []
            message.replyMemoryIDs = Set(fresh.map(\.id))
            let pending = Set(turn.currentMessages.reversed().prefix { $0.mine && !$0.read }.map(\.id))
            let selected = AIAnswerVersion(text: message.text, references: message.references, world: world, memories: fresh)
            updated.choices = AIAnswerChoices(messageID: message.id, before: before, unread: first ? pending : [], versions: [selected])
        }
        if message.author != nil, let turn {
            // Gemini가 해당 맥락을 받고 실제로 답한 뒤에만 읽음으로 바꾼다.
            let received = Set(turn.currentMessages.map(\.id))
            for j in updated.messages.indices.reversed() {
                if updated.messages[j].membership != nil { continue }
                if !updated.messages[j].mine || updated.messages[j].read { break }
                if received.contains(updated.messages[j].id) { updated.messages[j].read = true }
            }
        }
        updated.messages.append(message)
        updated.updated = message.date
        next.rooms.insert(updated, at: 0)
        try save(next)
    }

    private var username: String {
        let name = defaults.string(forKey: "ai.username")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "나" : String(name.prefix(30))
    }

    @discardableResult
    func send(_ text: String, photo: Data?, to id: UUID) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room = room(id), !body.isEmpty || photo != nil else { return false }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return false }
        var image: UUID?
        do {
            if let photo { image = try write(photo) }
            let owners = memory.owners(in: room, members: members(room))
            try append(AIMessage(name: username, text: body, photo: image, memoryOwners: owners), to: id)
        } catch {
            if let image { discard(image) }
            alert = error.localizedDescription
            return false
        }
        start(id, key: key)
        return true
    }

    func canResume(_ room: AIRoom) -> Bool {
        guard !room.audience.isEmpty else { return false }
        guard let last = room.lastContent else { return true }
        guard last.visible(to: room.audience) else { return false }
        if last.chapter?.isCut == true { return true }
        if last.mine {
            if last.read { return false }
            if !room.usesActions || room.audience.count == room.members.count { return true }
            let called = last.addressed(in: members(room))
            return called.isEmpty || called.contains { room.audience.contains($0.id) }
        }
        return members(room).contains { room.audience.contains($0.id) && $0.id != last.author }
    }

    func resume(_ id: UUID) {
        guard jobs[id] == nil, let room = room(id), canResume(room) else { return }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return }
        start(id, key: key)
    }

    func stop(_ id: UUID) {
        jobs.removeValue(forKey: id)?.cancel()
        typing[id] = nil
        failures[id] = nil
        hideIdeas(id)
    }

    // MARK: 지난 이야기와 대답 추천

    /// 장면을 넘긴 뒤 처음 요청할 때 한 번만 요약한다. 실패해도 답장을 막지 않는다.
    private func recap(for id: UUID, model: String, key: String) async throws -> AIRecap? {
        guard let room = room(id) else { return nil }
        let mode = playMode(room)
        guard let source = room.recapSource(memory: memory, mode: mode, user: username, model: model) else {
            return room.recap(for: mode)
        }
        var text = source.fallback
        if !source.messages.isEmpty {
            do {
                if let line = try await assistant(.recap(source), key).first?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !line.isEmpty { text = line }
            } catch AIChatFailure.rejected, AIChatFailure.empty {
                // 같은 장면을 다시 보내지 않고 이미 아는 내용만 남긴다.
            } catch {
                try Task.checkCancellation()
                // 연결이나 한도 문제는 저장하지 않아 다음 요청에서 다시 요약한다.
                return text.isEmpty ? nil : AIRecap(text: text, members: source.members)
            }
        }
        try Task.checkCancellation()
        var next = archive
        guard let i = next.rooms.firstIndex(where: { $0.id == id }),
              let j = next.rooms[i].messages.lastIndex(where: { $0.id == source.cutID }) else { throw CancellationError() }
        next.rooms[i].messages[j].recap = AIRecap(text: text, members: source.members)
        try save(next)
        return next.rooms[i].recap(for: mode)
    }

    /// 상대의 말이나 새 장면에 이어 내가 말할 차례일 때만 추천한다.
    func canSuggest(_ room: AIRoom) -> Bool {
        guard typing[room.id] == nil, !room.audience.isEmpty, let last = room.lastContent,
              last.visible(to: room.audience) else { return false }
        return last.author != nil || last.chapter?.isCut == true
    }

    func ideas(for room: AIRoom) -> AIReplyIdeas? {
        ideas[room.id].flatMap { $0.matches(room) ? $0 : nil }
    }

    func hideIdeas(_ id: UUID) {
        ideaJobs.removeValue(forKey: id)?.cancel()
        ideas[id] = nil
    }

    func suggestReplies(_ id: UUID) {
        guard let room = room(id), canSuggest(room), let last = room.lastContent else { return }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return }
        let shown = ideas(for: room)?.lines ?? []
        hideIdeas(id)
        var value = AIReplyIdeas(messageID: last.id, text: last.text)
        ideas[id] = value
        ideaJobs[id] = Task {
            do {
                var turn = makeTurn(room)
                if turn.afterCut, turn.recap == nil { turn.recap = try await recap(for: id, model: turn.model, key: key) }
                value.lines = try await assistant(.replies(turn, avoiding: shown), key)
            } catch AIChatFailure.rejected {
                // 장면을 넘기지 않는다. 추천을 받지 못했을 뿐 대화는 그대로다.
                value.failure = "이 장면에서는 추천을 만들지 못했어요. 직접 적어 이어 갈 수 있어요."
            } catch {
                value.failure = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            ideaJobs[id] = nil
            ideas[id] = value
        }
    }

    func makeTurn(_ room: AIRoom, forced: UUID? = nil, book: AIMemoryBook? = nil) -> AITurn {
        let model = defaults.string(forKey: "ai.model") ?? "gemini-3.8-flash"
        var turn = AITurn(room: room, members: members(room), user: username, model: model,
                          directory: directory, continuing: room.lastContent?.mine == false, playMode: playMode(room), forced: forced)
        turn.memory = (book ?? memory).context(for: turn, room: room, rooms: archive.rooms)
        return turn
    }

    private func start(_ id: UUID, key: String, custom: AITurn? = nil) {
        stop(id)
        guard let room = room(id) else { return }
        let turn = custom ?? makeTurn(room)
        guard let first = turn.speakers.first else { return }
        typing[id] = turn.speakers.count == 1 ? first.name : "참여자"
        // 새 입력은 이전 작업을 취소한다. 취소된 작업이 나중에 돌려주는 응답과 오류도 무시한다.
        jobs[id] = Task {
            defer {
                if !Task.isCancelled {
                    jobs[id] = nil
                    typing[id] = nil
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(450))
                var turn = turn
                if turn.afterCut, turn.recap == nil { turn.recap = try await recap(for: id, model: turn.model, key: key) }
                let response = try await transport(turn, key)
                try Task.checkCancellation()
                var remaining = Set(turn.speakers.map(\.id))
                let replies = response.replies.filter { remaining.remove($0.profile.id) != nil }.prefix(turn.limit)
                guard !replies.isEmpty else { throw AIChatFailure.empty }
                for (offset, reply) in replies.enumerated() {
                    if turn.alternativeTo != nil {
                        try addAlternative(in: id, turn: turn, reply: reply, references: response.references)
                        break
                    }
                    typing[id] = reply.profile.name
                    try await Task.sleep(for: .milliseconds(min(1400, 300 + reply.text.count * 16)))
                    try Task.checkCancellation()
                    let sources = offset == replies.count - 1 ? response.references : nil
                    try append(AIMessage(author: reply.profile.id, name: reply.profile.name,
                                         text: reply.text, references: sources, proactive: turn.proactive ? true : nil), to: id,
                               turn: turn, reply: reply, first: offset == 0)
                }
            } catch AIChatFailure.rejected where turn.romance != nil && !turn.proactive && turn.alternativeTo == nil {
                guard !Task.isCancelled else { return }
                // 로컬 장면 구분선이다. 모델 답장이나 읽음으로 표시하지 않고, 자동 재요청도 하지 않는다.
                let cut = AIMessage(name: "장면 전환", text: turn.isGroup && !turn.usesActions ? "잠시 뒤, 다시 채팅방에 모였다." : "잠시 뒤, 조용히 다시 이야기를 꺼낼 수 있는 순간.",
                                    chapter: .unavailable)
                do { try append(cut, to: id) }
                catch { failures[id] = error.localizedDescription }
            } catch {
                guard !Task.isCancelled else { return }
                if turn.alternativeTo != nil || turn.proactive { alert = error.localizedDescription }
                else { failures[id] = error.localizedDescription }
            }
        }
    }
}

extension AIChatStore {
    func editWorld(_ value: AIWorld, roomID: UUID) throws {
        guard let room = room(roomID), let i = archive.rooms.firstIndex(where: { $0.id == roomID }) else { return }
        var state = value
        state.keep(room.members)
        if room.usesStoryTime, room.state.day > 1, state.storyDay == nil {
            state.storyDay = 1 // 첫날로 복구한 기록을 구버전의 날짜 누락과 구분한다.
        }
        if room.usesStoryTime { state.applyTimeEdit(from: room.state) }
        if !room.usesActions {
            let clock = state
            state.resetScene()
            if room.usesStoryTime { state.copyClock(from: clock) } else { state.storyDay = nil }
        }
        guard state != room.state else { return }
        var next = archive
        next.rooms[i].world = state
        next.rooms[i].noteEdit(world: state)
        next.rooms[i].choices = nil
        try save(next)
        stop(roomID)
    }

    /// 저장본에는 다른 저장본과 선택하지 않은 리롤 후보를 포함하지 않는다.
    @discardableResult
    func savePoint(in id: UUID, name: String, through messageID: UUID? = nil) throws -> UUID {
        guard var snapshot = room(id), let i = archive.rooms.firstIndex(where: { $0.id == id }) else {
            throw ValidationError("채팅방을 찾을 수 없어요.")
        }
        guard jobs[id] == nil else { throw ValidationError("답변이 끝난 뒤 저장해 주세요.") }
        var visible = memory.visibleIDs(in: snapshot, rooms: archive.rooms)
        var scores = memory.affinityIDs(in: snapshot, rooms: archive.rooms)
        let end = messageID.flatMap { id in snapshot.messages.firstIndex { $0.id == id } }
        guard messageID == nil || end != nil else { throw ValidationError("저장할 메시지를 찾을 수 없어요.") }
        if let end, end < snapshot.messages.count - 1 {
            let later = snapshot.messages[(end + 1)...]
            guard !later.contains(where: { $0.membership != nil || $0.chapter?.isCut == true }) else {
                throw ValidationError("현재 참여자와 장면 안에서 저장해 주세요. 초대 이전은 초대 안내에서 돌아갈 수 있어요.")
            }
            let date = snapshot.messages[end].date
            snapshot.messages = Array(snapshot.messages.prefix(end + 1))
            snapshot.trimHistory(to: end + 1)
            snapshot.world = snapshot.worldAt(end + 1)
            let included = Set(snapshot.messages.flatMap { $0.replyMemoryIDs ?? [] })
            let future = Set(later.flatMap { $0.replyMemoryIDs ?? [] })
                .union(memory.items.filter { $0.date > date && !included.contains($0.id) }.map(\.id))
            visible.subtract(future)
            scores.subtract(future)
            if snapshot.messages[end].mine { snapshot.messages[end].read = false }
        }
        snapshot.saves = nil
        snapshot.inheritedAffinityIDs = scores
        snapshot.choices = nil
        snapshot.returnPoints = []
        snapshot.contact = .off
        snapshot.contactAttempt = nil
        snapshot.contactEnabledAt = nil
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        let entry = AIChatSave(name: title.isEmpty ? "저장 \((room(id)?.saves?.count ?? 0) + 1)" : title,
                               snapshot: snapshot, memoryIDs: visible)
        var next = archive
        var saves = next.rooms[i].saves ?? []
        saves.insert(entry, at: 0)
        next.rooms[i].saves = saves
        try save(next)
        return entry.id
    }

    func loadPoint(_ pointID: UUID, from id: UUID) throws -> UUID {
        guard let entry = room(id)?.saves?.first(where: { $0.id == pointID }) else {
            throw ValidationError("저장한 시점을 찾을 수 없어요.")
        }
        var copy = entry.snapshot
        copy.recoverStoryDays()
        guard !copy.members.isEmpty, copy.members.allSatisfy({ profile($0) != nil }) else {
            throw ValidationError("저장 당시 참여자가 꺼져 있거나 삭제됐어요. 기본 캐릭터 관리에서 확인해 주세요.")
        }
        if playMode(copy) == .roleplay { copy.romance?.level = .glance }
        copy.title = "\(title(copy)) · \(entry.name)"
        copy.id = UUID()
        copy.wasGroup = true // 친구 목록에서 원래 1:1을 열 때 분기한 방을 대신 선택하지 않는다.
        copy.updated = Date()
        copy.inheritedMemories = entry.memoryIDs
        if copy.inheritedAffinityIDs == nil {
            copy.inheritedAffinityIDs = entry.memoryIDs.union(copy.messages.flatMap { $0.replyMemoryIDs ?? [] })
        }
        var next = archive
        next.rooms.insert(copy, at: 0)
        try save(next)
        return copy.id
    }

    func removePoint(_ pointID: UUID, from id: UUID) throws {
        guard let i = archive.rooms.firstIndex(where: { $0.id == id }),
              let entry = archive.rooms[i].saves?.first(where: { $0.id == pointID }) else { return }
        var next = archive
        next.rooms[i].saves?.removeAll { $0.id == pointID }
        try save(next)
        entry.snapshot.attachedPhotos.forEach(discard)
    }

    private func baseForRoll(_ room: AIRoom) -> (AIRoom, AIMemoryBook, AIAnswerChoices)? {
        guard room.allowReroll, let last = room.messages.last else { return nil }
        var base = room
        base.messages.removeLast()
        var book = memory
        var choices: AIAnswerChoices
        if let current = room.choices {
            choices = current
        } else {
            // 저장본을 불러오면 선택한 답변의 기억만 원래 방에서 물려받는다.
            let ids = last.replyMemoryIDs ?? []
            let local = book.items.filter { ids.contains($0.id) && $0.roomID == room.id && !$0.edited && !$0.retired }
            let inherited = room.inheritedMemories?.union(room.inheritedAffinityIDs ?? []).intersection(ids)
            let original = AIAnswerVersion(text: last.text, references: last.references, world: room.state,
                                           memories: local, inherited: inherited, outOfScene: last.outOfScene)
            let pending = base.messages.reversed().prefix { $0.mine }.map(\.id)
            let edited = room.historyEdits?.last { $0.count == room.messages.count && $0.world != nil }?.world
            let before = edited ?? base.worldAt(base.messages.count) ?? (last.replyMemoryIDs == nil ? room.state : AIWorld())
            choices = AIAnswerChoices(messageID: last.id, before: before, unread: Set(pending), versions: [original])
        }
        guard choices.messageID == last.id, choices.versions.indices.contains(choices.selected) else { return nil }
        if room.usesStoryTime {
            // 재요청뿐 아니라 새 후보와 기존 후보로 전환할 때도 같은 시계를 사용한다.
            choices.before.copyClock(from: room.state)
            for i in choices.versions.indices {
                choices.versions[i].world.copyClock(from: room.state)
            }
        }
        base.world = choices.before
        base.choices = nil
        for i in base.messages.indices.reversed() {
            if base.messages[i].membership != nil { continue }
            if !base.messages[i].mine { break }
            if choices.unread.contains(base.messages[i].id) { base.messages[i].read = false }
        }
        let current = choices.versions[choices.selected]
        base.inheritedMemories?.subtract(current.inherited ?? [])
        base.inheritedAffinityIDs?.subtract(current.inherited ?? [])
        let prior = Set(current.memories.map(\.id))
        book.items.removeAll { prior.contains($0.id) }
        return (base, book, choices)
    }

    func reroll(_ id: UUID) {
        guard jobs[id] == nil, let room = room(id), let last = room.messages.last, let author = last.author,
              profile(author) != nil, let (base, book, _) = baseForRoll(room) else { return }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return }
        var turn = makeTurn(base, forced: author, book: book)
        turn.alternativeTo = last.outOfScene == true ? "" : last.text
        turn.proactive = last.proactive == true
        start(id, key: key, custom: turn)
    }

    private func addAlternative(in id: UUID, turn: AITurn, reply: AIReply, references: AIReferences?) throws {
        guard let room = room(id), room.messages.last?.author == reply.profile.id,
              let (base, prior, existing) = baseForRoll(room) else { return }
        guard !existing.versions.contains(where: { $0.text == reply.text }) else {
            throw ValidationError("기존 후보와 같은 답변이 왔어요. 원래 답변을 유지했어요.")
        }
        var world = base.state
        world.applyStoryReply(reply, turn: turn, first: !existing.unread.isEmpty)
        var book = prior
        let ids = Set(book.items.map(\.id))
        book.record(turn, in: base, author: reply.profile.id, note: reply.note, first: !existing.unread.isEmpty, date: Date())
        var choices = existing
        choices.versions.append(AIAnswerVersion(text: reply.text, references: references, world: world,
                                                memories: book.items.filter { !ids.contains($0.id) }))
        choices.selected = choices.versions.count - 1
        try commitChoice(choices, replacing: existing.versions[existing.selected], in: room, book: book)
    }

    func selectAnswer(_ index: Int, in id: UUID) throws {
        guard jobs[id] == nil, let room = room(id), let (_, prior, existing) = baseForRoll(room),
              existing.versions.indices.contains(index), existing.selected != index else { return }
        var choices = existing
        choices.selected = index
        var book = prior
        for item in choices.versions[index].memories {
            book.items.removeAll { $0.id == item.id }
            book.items.append(item)
        }
        try commitChoice(choices, replacing: existing.versions[existing.selected], in: room, book: book)
    }

    private func commitChoice(_ choices: AIAnswerChoices, replacing old: AIAnswerVersion, in room: AIRoom, book: AIMemoryBook) throws {
        guard let i = archive.rooms.firstIndex(where: { $0.id == room.id }),
              let j = room.messages.indices.last, room.messages[j].id == choices.messageID else { return }
        let option = choices.versions[choices.selected]
        var world = option.world
        if room.usesStoryTime { world.copyClock(from: room.state) }
        var next = archive
        // 이전 답변의 기억 중 이미 저장하거나 분기한 시점에서 필요한 것만 보관한다.
        var book = book
        if !old.memories.isEmpty {
            let removed = Set(old.memories.map(\.id)).subtracting(book.items.map(\.id))
            for var item in memory.items where removed.contains(item.id) {
                guard archive.rooms.contains(where: { source in
                    source.inheritedMemories?.contains(item.id) == true ||
                    source.inheritedAffinityIDs?.contains(item.id) == true ||
                    source.returnPoints?.contains { $0.inheritedMemories?.contains(item.id) == true } == true ||
                    source.saves?.contains { $0.memoryIDs.contains(item.id) || $0.snapshot.inheritedAffinityIDs?.contains(item.id) == true } == true
                }) else { continue }
                item.retired = true
                item.unselected = true
                book.items.append(item)
            }
        }
        next.memory = book
        next.rooms[i].inheritedMemories?.subtract(old.inherited ?? [])
        next.rooms[i].inheritedMemories?.formUnion(option.inherited ?? [])
        next.rooms[i].inheritedAffinityIDs?.subtract(old.inherited ?? [])
        next.rooms[i].inheritedAffinityIDs?.formUnion(option.inherited ?? [])
        for index in room.historyEdits?.indices ?? 0..<0 where room.historyEdits?[index].count == room.messages.count {
            next.rooms[i].historyEdits?[index].beforeReply = true
        }
        next.rooms[i].messages[j].replyMemoryIDs = Set(option.memories.map(\.id)).union(option.inherited ?? [])
        next.rooms[i].messages[j].text = option.text
        next.rooms[i].messages[j].outOfScene = option.outOfScene
        next.rooms[i].messages[j].references = option.references
        next.rooms[i].messages[j].worldAfter = world
        next.rooms[i].world = world
        next.rooms[i].choices = choices
        next.rooms[i].updated = Date()
        try save(next)
    }

    /// 앱이 활성 상태인 동안만 확인한다. 호출 전 시도 기록을 저장해 오류·중단·재시작 시에도 연쇄 호출을 막는다.
    @discardableResult
    func checkContact(now: Date = Date(), calendar: Calendar = .current) -> UUID? {
        guard jobs.isEmpty, (8..<23).contains(calendar.component(.hour, from: now)) else { return nil }
        let today = (archive.contactHistory ?? []).filter { calendar.isDate($0, inSameDayAs: now) }
        func senders(_ room: AIRoom) -> [AIProfile] {
            let audience = room.audience
            return members(room).filter {
                guard audience.contains($0.id), !$0.handle.isEmpty, !room.isGroup || $0.id != room.lastContent?.author else { return false }
                return !room.usesStoryTime || !room.state.life($0.id).sleeping(at: room.state)
            }
        }
        guard today.count < 3, now.timeIntervalSince(today.last ?? .distantPast) >= 300,
              let room = rooms.first(where: { $0.dueForContact(at: now) && !senders($0).isEmpty }),
              let i = archive.rooms.firstIndex(where: { $0.id == room.id }),
              let key = readKey(), !key.isEmpty else { return nil }
        let available = senders(room)
        let due = room.usesStoryTime ? room.state.schedule.first { plan in
            plan.due(in: room.state) && plan.audience.isSuperset(of: room.audience) && available.contains { $0.id == plan.owner }
        } : nil
        let pool = available.flatMap { Array(repeating: $0.id, count: ($0.initiative ?? .normal).weight) }
        guard let sender = due?.owner ?? pool.randomElement() else { return nil }
        var next = archive
        next.contactHistory = today + [now]
        next.rooms[i].contactAttempt = now
        do { try save(next) } catch { alert = error.localizedDescription; return nil }
        var turn = makeTurn(room, forced: sender)
        turn.proactive = true
        start(room.id, key: key, custom: turn)
        return room.id
    }
}
