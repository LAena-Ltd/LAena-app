import Foundation
import Observation

/// 분석함: AI 코멘트를 받은 그림을 iPad 안에 따로 보관합니다.
/// 그림 파일과 페르소나별 코멘트를 같이 저장해서, 사이트나 Mac에 연결되지 않아도 다시 볼 수 있습니다.
/// 위치: Application Support/Gallery/Analyzed/ (그림 파일 + index.json)
@MainActor
@Observable
final class GalleryArchive {
    struct Entry: Codable, Identifiable {
        var post: GalleryPost
        /// 분석 종류와 페르소나를 포함한 보관 열쇠 → 코멘트
        var comments: [String: PersonaResult]
        /// 폴더 안 그림 파일 이름
        var fileName: String
        var savedAt: Date
        var bytes: Int
        /// API 직접 분석에 이어 나눈 대화 (첫 분석 답부터). 없으면 nil
        var chat: [GalleryChatMessage]? = nil

        var id: String { post.id }
    }

    /// 최근에 저장한 것부터
    private(set) var entries: [Entry] = []
    /// 지금 그림을 받는 중인 post id
    private(set) var saving: Set<String> = []
    private(set) var lastError: String?
    @ObservationIgnored private var firstSaves: [String: Task<Void, Never>] = [:]

    /// 코멘트를 받으면 바로 분석함에 저장
    var autoSave: Bool {
        didSet { UserDefaults.standard.set(autoSave, forKey: Keys.auto) }
    }
    /// 원본 화질로 저장 (끄면 사이트의 큰 미리보기, 보통 1500px 안팎)
    var saveOriginal: Bool {
        didSet { UserDefaults.standard.set(saveOriginal, forKey: Keys.original) }
    }

    private enum Keys {
        static let auto = "gallery.archive.auto"
        static let original = "gallery.archive.original"
    }

    let folder: URL

    private var indexURL: URL { folder.appending(path: "index.json") }

    init(folder: URL = URL.applicationSupportDirectory
        .appending(path: "Gallery", directoryHint: .isDirectory)
        .appending(path: "Analyzed", directoryHint: .isDirectory)) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        autoSave = UserDefaults.standard.object(forKey: Keys.auto) as? Bool ?? true
        saveOriginal = UserDefaults.standard.object(forKey: Keys.original) as? Bool ?? false
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            // 파일이 지워진 항목은 버림
            entries = saved.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0.fileName).path) }
        }
    }

    // MARK: 읽기

    func entry(for post: GalleryPost) -> Entry? {
        entries.first { $0.id == post.id }
    }

    func contains(_ post: GalleryPost) -> Bool {
        entry(for: post) != nil
    }

    func comment(for post: GalleryPost, persona: String) -> PersonaResult? {
        entry(for: post)?.comments[persona]
    }

    /// 저장된 그림 파일 (없으면 nil)
    func fileURL(for post: GalleryPost) -> URL? {
        entry(for: post).map { folder.appending(path: $0.fileName) }
    }

    var totalBytes: Int { entries.reduce(0) { $0 + $1.bytes } }

    /// 이 그림을 두고 나눈 대화 (분석함에 없으면 빈 목록)
    func chat(for post: GalleryPost) -> [GalleryChatMessage] {
        entry(for: post)?.chat ?? []
    }

    /// 대화를 통째로 저장. 그림이 분석함에 있어야 함
    func setChat(_ messages: [GalleryChatMessage], for post: GalleryPost) {
        guard let index = entries.firstIndex(where: { $0.id == post.id }) else { return }
        entries[index].chat = messages.isEmpty ? nil : messages
        writeIndex()
    }

    // MARK: 저장

    /// 코멘트와 그림을 저장. 이미 있으면 코멘트만 더함 (페르소나별로 하나씩)
    func save(_ post: GalleryPost, comment: PersonaResult) async {
        if addSavedComment(comment, for: post) { return }
        if let first = firstSaves[post.id] {
            await first.value
            _ = addSavedComment(comment, for: post)
            return
        }
        saving.insert(post.id)
        lastError = nil
        let first = Task { await saveNewPost(post, comment: comment) }
        firstSaves[post.id] = first
        await first.value
        firstSaves[post.id] = nil
        saving.remove(post.id)
    }

    private func addSavedComment(_ comment: PersonaResult, for post: GalleryPost) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == post.id }) else { return false }
        entries[index].comments[comment.persona] = comment
        writeIndex()
        return true
    }

    private func saveNewPost(_ post: GalleryPost, comment: PersonaResult) async {
        let source = saveOriginal ? post.fileURL : post.sampleURL
        do {
            let (data, response) = try await BooruClient.session.data(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
                throw URLError(.badServerResponse)
            }
            let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension.lowercased()
            let name = "\(post.source.rawValue)-\(post.postID).\(ext)"
            try data.write(to: folder.appending(path: name), options: .atomic)

            entries.insert(Entry(post: post, comments: [comment.persona: comment], fileName: name,
                                 savedAt: .now, bytes: data.count), at: 0)
            writeIndex()
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            lastError = "그림을 저장하지 못했습니다. (\(error.localizedDescription))"
        }
    }

    func remove(_ post: GalleryPost) {
        guard let index = entries.firstIndex(where: { $0.id == post.id }) else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: entries[index].fileName))
        entries.remove(at: index)
        writeIndex()
    }

    func removeAll() {
        for entry in entries {
            try? FileManager.default.removeItem(at: folder.appending(path: entry.fileName))
        }
        entries = []
        writeIndex()
    }

    private func writeIndex() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
