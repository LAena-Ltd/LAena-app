import Foundation
import Observation
import Translation

/// 그림을 한 장씩 분석하고 결과를 이 iPad의 분석함에 저장합니다.
@MainActor
@Observable
final class GalleryQueue {
    struct Job: Identifiable {
        enum Kind: Equatable {
            /// 페르소나 코멘트 (페르소나 id)
            case persona(String)
            /// 번역만
            case translate
            /// iPad에서 Gemini에 그림을 바로 전송
            case direct(GalleryDirectAnalysis.Options)
        }

        enum State: Equatable {
            case waiting
            case working
            /// Mac이 쉬는 중 (원격 화면 연결 중·메모리 부족) → 이때 다시 시도
            case resting(until: Date)
            case done
            case failed(String)
        }

        let id = UUID()
        let post: GalleryPost
        let kind: Kind
        var state: State = .waiting

        /// 분석함에 보관할 때의 열쇠 (페르소나 id 또는 번역)
        var archiveKey: String {
            switch kind {
            case .persona(let id): id
            case .translate: GalleryCommentSelection.translateID
            case .direct(let options): GalleryCommentSelection.direct(options.persona.id).archiveKey
            }
        }

        var isActive: Bool {
            switch state {
            case .waiting, .working, .resting: true
            case .done, .failed: false
            }
        }

        var isDirect: Bool {
            if case .direct = kind { return true }
            return false
        }
    }

    private(set) var jobs: [Job] = []
    private var runner: Task<Void, Never>?

    private let caption: GalleryCaptionClient
    private let archive: GalleryArchive

    init(caption: GalleryCaptionClient, archive: GalleryArchive) {
        self.caption = caption
        self.archive = archive
    }

    // MARK: 읽기

    /// 아직 안 끝난 일 수
    var activeCount: Int { jobs.filter(\.isActive).count }

    func isQueued(_ post: GalleryPost) -> Bool {
        jobs.contains { $0.post.id == post.id && $0.isActive }
    }

    func activeJob(for post: GalleryPost, archiveKey: String) -> Job? {
        jobs.first { $0.post.id == post.id && $0.archiveKey == archiveKey && $0.isActive }
    }

    // MARK: 맡기기

    /// 지금 고른 종류로 대기열에 넣음. 이미 들어 있거나 분석함에 있으면 넣지 않음
    @discardableResult
    func add(_ post: GalleryPost, selection: GalleryCommentSelection? = nil) -> Bool {
        let kind: Job.Kind
        switch selection ?? caption.selection {
        case .persona(let id): kind = .persona(id)
        case .translate: kind = .translate
        case .direct(let id):
            guard let persona = caption.directPersonas.first(where: { $0.id == id }) else { return false }
            kind = .direct(.init(model: caption.directModel, persona: persona))
        }
        let job = Job(post: post, kind: kind)
        guard (!job.isDirect || caption.hasDirectAPIKey),
              activeJob(for: post, archiveKey: job.archiveKey) == nil,
              archive.comment(for: post, persona: job.archiveKey) == nil else { return false }
        jobs.append(job)
        startIfNeeded()
        return true
    }

    func remove(_ id: Job.ID) {
        // 지금 처리 중인 일은 Mac에서 이미 돌고 있어서 목록에서만 뺌
        jobs.removeAll { $0.id == id }
    }

    func retry(_ id: Job.ID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = .waiting
        startIfNeeded()
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
    }

    // MARK: 처리

    private func startIfNeeded() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            await self?.run()
            self?.runner = nil
        }
    }

    private func run() async {
        while let index = jobs.firstIndex(where: { $0.state == .waiting }) {
            jobs[index].state = .working
            let job = jobs[index]
            do {
                let result = try await perform(job)
                await archive.save(job.post, comment: result)
                if archive.comment(for: job.post, persona: job.archiveKey) != nil {
                    set(job.id, .done)
                } else {
                    set(job.id, .failed(archive.lastError ?? "분석함에 저장하지 못했습니다."))
                }
            } catch CaptionClientError.resting(let seconds) {
                // Mac이 쉬는 중이면 기다렸다가 같은 일을 다시
                set(job.id, .resting(until: Date().addingTimeInterval(Double(seconds))))
                try? await Task.sleep(for: .seconds(seconds))
                if case .resting = state(of: job.id) { set(job.id, .waiting) }
            } catch {
                if (error as? URLError)?.code == .cancelled {
                    set(job.id, .failed("취소됨"))
                } else {
                    set(job.id, .failed(error.localizedDescription))
                }
            }
        }
    }

    private func perform(_ job: Job) async throws -> PersonaResult {
        switch job.kind {
        case .persona(let persona):
            guard let result = try await caption.comment(for: job.post, persona: persona) else {
                throw QueueError.empty
            }
            return result
        case .translate:
            let started = Date()
            guard let english = try await caption.caption(for: job.post, mode: .long) else {
                throw QueueError.empty
            }
            return try await translate(english, post: job.post, started: started)
        case .direct(let options):
            return try await caption.directAnalysis(for: job.post, localImage: archive.fileURL(for: job.post), options: options)
        }
    }

    /// 화면 없이 번역 (iPadOS 26+, 번역 언어를 이미 받아 둔 경우)
    private func translate(_ english: CaptionResult, post: GalleryPost, started: Date) async throws -> PersonaResult {
        guard #available(iOS 26.0, *) else { throw QueueError.translationUnavailable }
        let session = TranslationSession(installedSource: Locale.Language(identifier: "en"),
                                         target: Locale.Language(identifier: "ko"))
        let response: TranslationSession.Response
        do {
            response = try await session.translate(english.text)
        } catch {
            throw QueueError.translationUnavailable
        }
        return PersonaResult(
            key: post.id,
            persona: GalleryCommentSelection.translateID,
            text: response.targetText,
            caption: english.text,
            provider: nil,
            refused: false,
            cached: english.cached,
            seconds: Date().timeIntervalSince(started))
    }

    private func set(_ id: Job.ID, _ state: Job.State) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
    }

    private func state(of id: Job.ID) -> Job.State? {
        jobs.first { $0.id == id }?.state
    }
}

enum QueueError: LocalizedError {
    case empty
    case translationUnavailable

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Mac에서 결과를 받지 못했습니다."
        case .translationUnavailable:
            return "번역 언어가 아직 없습니다. 그림 화면에서 '번역만'을 한 번 써서 영어·한국어를 내려받은 뒤 다시 해 주세요."
        }
    }
}
