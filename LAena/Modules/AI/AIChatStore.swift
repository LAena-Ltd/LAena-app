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
            } else {
                archive = .firstLaunch()
                try save(archive)
            }
        } catch {
            unreadable = true
            alert = AIChatFailure.storage.localizedDescription
        }
    }

    func profile(_ id: UUID) -> AIProfile? { archive.profiles.first { $0.id == id } }
    func room(_ id: UUID) -> AIRoom? { archive.rooms.first { $0.id == id } }
    func members(_ room: AIRoom) -> [AIProfile] { room.members.compactMap(profile) }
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
        try? FileManager.default.removeItem(at: AITurn.file(id, at: directory))
    }

    func storeProfile(_ value: AIProfile, photo: Data?) throws {
        var next = archive
        var edited = value
        let old = profile(value.id)?.avatar
        if let photo { edited.avatar = try write(photo) }
        if let i = next.profiles.firstIndex(where: { $0.id == value.id }) {
            next.profiles[i] = edited
        } else {
            next.profiles.append(edited)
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
        var next = archive
        guard !next.rooms.contains(where: { $0.members == [profile.id] }) else {
            throw ValidationError("이 AI만 있는 채팅방에 다른 AI를 초대하거나 해당 방을 먼저 삭제해 주세요.")
        }
        let affected = next.rooms.indices.filter { next.rooms[$0].members.contains(profile.id) }
        for i in affected { next.rooms[i].members.removeAll { $0 == profile.id } }
        next.profiles.removeAll { $0.id == profile.id }
        try save(next)
        for i in affected { stop(next.rooms[i].id) }
        if let image = profile.avatar { discard(image) }
    }

    struct ValidationError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    func storeRoom(_ value: AIRoom) throws {
        var next = archive
        guard !value.members.isEmpty, value.members.allSatisfy({ profile($0) != nil }) else {
            throw ValidationError("초대할 AI를 골라 주세요.")
        }
        if let i = next.rooms.firstIndex(where: { $0.id == value.id }) {
            // 설정을 여는 동안 도착한 메시지도 보존한다.
            next.rooms[i].members = value.members
            next.rooms[i].title = value.title
            next.rooms[i].limit = value.limit
            next.rooms[i].search = value.search
        } else {
            next.rooms.insert(value, at: 0)
        }
        let changed = room(value.id)?.members != value.members
        try save(next)
        if changed { stop(value.id) }
    }

    func removeRoom(_ id: UUID) {
        var next = archive
        let photos = room(id)?.messages.compactMap(\.photo) ?? []
        next.rooms.removeAll { $0.id == id }
        do {
            try save(next)
            stop(id)
            photos.forEach(discard)
        } catch { alert = error.localizedDescription }
    }

    private func append(_ message: AIMessage, to id: UUID) throws {
        var next = archive
        guard let i = next.rooms.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        var updated = next.rooms.remove(at: i)
        if !message.mine {
            // Gemini가 해당 맥락을 받고 실제로 답한 뒤에만 읽음으로 바꾼다.
            for j in updated.messages.indices.reversed() {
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
        guard !body.isEmpty || photo != nil else { return false }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return false }
        var image: UUID?
        do {
            if let photo { image = try write(photo) }
            try append(AIMessage(name: username, text: body, photo: image), to: id)
        } catch {
            if let image { discard(image) }
            alert = error.localizedDescription
            return false
        }
        start(id, key: key)
        return true
    }

    func resume(_ id: UUID) {
        guard jobs[id] == nil, room(id)?.messages.isEmpty == false else { return }
        guard let key = readKey(), !key.isEmpty else { alert = AIChatFailure.key.localizedDescription; return }
        start(id, key: key)
    }

    func stop(_ id: UUID) {
        jobs.removeValue(forKey: id)?.cancel()
        typing[id] = nil
        failures[id] = nil
    }

    private func start(_ id: UUID, key: String) {
        stop(id)
        guard let room = room(id), let last = room.messages.last else { return }
        let model = defaults.string(forKey: "ai.model") ?? "gemini-3.8-flash"
        let turn = AITurn(room: room, members: members(room), user: username, model: model,
                          directory: directory, continuing: !last.mine)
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
                for (offset, reply) in response.replies.enumerated() {
                    typing[id] = reply.profile.name
                    try await Task.sleep(for: .milliseconds(min(1400, 300 + reply.text.count * 16)))
                    try Task.checkCancellation()
                    let sources = offset == response.replies.count - 1 ? response.references : nil
                    try append(AIMessage(author: reply.profile.id, name: reply.profile.name,
                                         text: reply.text, references: sources), to: id)
                }
            } catch {
                guard !Task.isCancelled else { return }
                failures[id] = error.localizedDescription
            }
        }
    }
}
