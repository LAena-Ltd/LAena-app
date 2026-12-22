import Foundation
import Observation

@MainActor
@Observable
final class AIChatStore {
    typealias Transport = @Sendable (AITurn, String) async throws -> AIResponse

    private(set) var archive: AIArchive
    private(set) var typing: [UUID: String] = [:]
    private(set) var failures: [UUID: String] = [:]
    var alert: String?
    let directory: URL
    private let transport: Transport
    private let readKey: () -> String?
    private let defaults: UserDefaults
    private var unreadable = false
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
    private var index: URL { directory.appending(path: "conversations.json") }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "AI", directoryHint: .isDirectory),
         defaults: UserDefaults = .standard, readKey: @escaping () -> String?,
         transport: @escaping Transport = { try await AIGemini.send($0, key: $1) }) {
        self.directory = directory
        self.defaults = defaults
        self.readKey = readKey
        self.transport = transport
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
                if archive.memory == nil {
                    archive.memory = AIMemoryBook.importing(archive)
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
        try changeMemory(owner) { book in
            book.items.removeAll { $0.owner == owner && (id == nil || $0.id == id) }
        }
    }

    private func changeMemory(_ owner: UUID?, _ update: (inout AIMemoryBook) throws -> Void) throws {
        var next = archive
        var book = memory
        try update(&book)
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

    func deletionNotice(_ key: String) -> String {
        guard let person = archive.profiles.first(where: { $0.builtInKey == key }) else {
            return "기본 목록에서 영구 삭제합니다. 직접 만든 AI는 유지됩니다."
        }
        let count = archive.rooms.filter { $0.members == [person.id] }.count
        return "\(person.mention) 계정과 기억, 이 AI만 있는 방 \(count)개와 그 사진이 삭제됩니다. 다른 AI가 있는 방은 기존 대화를 보존합니다. 삭제는 되돌릴 수 없습니다."
    }

    func deleteBuiltIn(_ key: String) throws {
        var next = archive
        next.deletedBuiltIns = (next.deletedBuiltIns ?? []).union([key])
        next.disabledBuiltIns?.remove(key)
        var files: [UUID] = []
        var affected: [UUID] = []
        if let person = next.profiles.first(where: { $0.builtInKey == key }) {
            if let avatar = person.avatar { files.append(avatar) }
            next.profiles.removeAll { $0.id == person.id }
            next.memory?.removeOwner(person.id)
            for i in next.rooms.indices.reversed() where next.rooms[i].members.contains(person.id) {
                affected.append(next.rooms[i].id)
                let remaining = next.rooms[i].members.filter { $0 != person.id }
                if remaining.isEmpty {
                    files += next.rooms.remove(at: i).messages.compactMap(\.photo)
                } else {
                    updateMembers(in: &next.rooms[i], to: remaining)
                }
            }
        }
        try save(next)
        affected.forEach { stop($0) }
        files.forEach { discard($0) }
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
        guard !archive.rooms.contains(where: { room in room.messages.contains { $0.photo == id } }) else { return }
        try? FileManager.default.removeItem(at: AITurn.file(id, at: directory))
    }

    func storeProfile(_ value: AIProfile, photo: Data?) throws {
        var next = archive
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
        if let key = profile.builtInKey { try deleteBuiltIn(key); return }
        var next = archive
        guard !next.rooms.contains(where: { $0.members == [profile.id] }) else {
            throw ValidationError("이 AI만 있는 채팅방에 다른 AI를 초대하거나 해당 방을 먼저 삭제해 주세요.")
        }
        let affected = next.rooms.indices.filter { next.rooms[$0].members.contains(profile.id) }
        for i in affected {
            let remaining = next.rooms[i].members.filter { $0 != profile.id }
            updateMembers(in: &next.rooms[i], to: remaining)
        }
        next.profiles.removeAll { $0.id == profile.id }
        next.memory?.removeOwner(profile.id)
        try save(next)
        for i in affected { stop(next.rooms[i].id) }
        if let image = profile.avatar { discard(image) }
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
        let room = AIRoom(title: story.title, members: [person.id], search: false, messages: [first], romance: options)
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

    private func updateMembers(in room: inout AIRoom, to ids: [UUID]) {
        let previous = room.members
        if room.isGroup { room.wasGroup = true }
        room.members = ids
        let before = Set(previous), after = Set(ids)
        guard before != after else { return }
        // 삭제 직전의 이름도 남기고, 같은 이름의 계정은 핸들로 구분한다.
        let participants = archive.profiles.filter { before.contains($0.id) || after.contains($0.id) }
        func notice(_ id: UUID, _ kind: AIMessage.Membership) -> AIMessage? {
            guard let person = participants.first(where: { $0.id == id }) else { return nil }
            let duplicate = participants.contains { $0.id != id && $0.name == person.name }
            let name = duplicate ? "\(person.name) (\(person.mention))" : person.name
            return .notice(kind, name: name, memberID: id)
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
                next.rooms[i].messages.append(
                    AIMessage(name: "장면 전환", text: AIRoom.memberTransition, chapter: .transition)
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
        } else {
            if value.isGroup && value.messages.isEmpty {
                let invited = value.members
                value.members = []
                updateMembers(in: &value, to: invited)
            }
            next.rooms.insert(value, at: 0)
        }
        let changed = previous?.members != value.members || previous?.romance != value.romance ||
            previous?.limit != value.limit || previous?.search != value.search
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
        restored.messages = Array(saved.messages.prefix(point.count))
        for j in restored.messages.indices where point.unread.contains(restored.messages[j].id) {
            restored.messages[j].read = false
        }
        restored.returnPoints = points.filter { $0.count < point.count }
        restored.updated = Date()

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
        let photos = room(id)?.messages.compactMap(\.photo) ?? []
        stopReaders(of: id)
        next.rooms.removeAll { $0.id == id }
        next.memory?.items.removeAll { $0.roomID == id }
        do {
            try save(next)
            stop(id)
            photos.forEach(discard)
        } catch { alert = error.localizedDescription }
    }

    private func append(_ message: AIMessage, to id: UUID, turn: AITurn? = nil, note: AIMemoryNote? = nil,
                        first: Bool = false) throws {
        var next = archive
        guard let i = next.rooms.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        var updated = next.rooms.remove(at: i)
        if message.chapter?.isCut == true { next.memory?.retire(id) }
        if let turn, let author = message.author {
            next.memory?.record(turn, in: updated, author: author, note: note, first: first, date: message.date)
        }
        if message.author != nil {
            // Gemini가 해당 맥락을 받고 실제로 답한 뒤에만 읽음으로 바꾼다.
            for j in updated.messages.indices.reversed() {
                if updated.messages[j].membership != nil { continue }
                if !updated.messages[j].mine || updated.messages[j].read { break }
                updated.messages[j].read = true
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
        guard let last = room.lastContent else { return true }
        if last.chapter?.isCut == true { return true }
        if last.mine { return !last.read }
        return members(room).count > 1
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
    }

    func makeTurn(_ room: AIRoom) -> AITurn {
        let model = defaults.string(forKey: "ai.model") ?? "gemini-3.8-flash"
        var turn = AITurn(room: room, members: members(room), user: username, model: model,
                          directory: directory, continuing: room.lastContent?.mine == false, playMode: playMode(room))
        turn.memory = memory.context(for: turn, room: room, rooms: archive.rooms)
        return turn
    }

    private func start(_ id: UUID, key: String) {
        stop(id)
        guard let room = room(id) else { return }
        let turn = makeTurn(room)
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
                let response = try await transport(turn, key)
                try Task.checkCancellation()
                var remaining = Set(turn.speakers.map(\.id))
                let replies = response.replies.filter { remaining.remove($0.profile.id) != nil }.prefix(turn.limit)
                guard !replies.isEmpty else { throw AIChatFailure.empty }
                for (offset, reply) in replies.enumerated() {
                    typing[id] = reply.profile.name
                    try await Task.sleep(for: .milliseconds(min(1400, 300 + reply.text.count * 16)))
                    try Task.checkCancellation()
                    let sources = offset == replies.count - 1 ? response.references : nil
                    try append(AIMessage(author: reply.profile.id, name: reply.profile.name,
                                         text: reply.text, references: sources), to: id,
                               turn: turn, note: reply.note, first: offset == 0)
                }
            } catch AIChatFailure.rejected where turn.romance != nil {
                guard !Task.isCancelled else { return }
                // 로컬 장면 구분선이다. 모델 답장이나 읽음으로 표시하지 않고, 자동 재요청도 하지 않는다.
                let cut = AIMessage(name: "장면 전환", text: turn.isGroup && !turn.usesActions ? "잠시 뒤, 다시 채팅방에 모였다." : "잠시 뒤, 조용히 다시 이야기를 꺼낼 수 있는 순간.",
                                    chapter: .unavailable)
                do { try append(cut, to: id) }
                catch { failures[id] = error.localizedDescription }
            } catch {
                guard !Task.isCancelled else { return }
                failures[id] = error.localizedDescription
            }
        }
    }
}
