import SwiftUI
import Translation

/// 그림 한 장: 크게 보기 · 좋아요 · 태그 · Mac에 설명 부탁하기
struct GalleryPostView: View {
    let post: GalleryPost
    let fromArchive: Bool

    @Environment(GalleryStore.self) private var store
    @Environment(GalleryTaste.self) private var taste
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(GalleryMine.self) private var mine
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    @State private var viewer: DAViewerItem?
    @State private var confirmRemoveMine = false

    private var isMine: Bool { post.source == .mine }

    var body: some View {
        Group {
            if sizeClass == .regular {
                HStack(spacing: 0) {
                    picture
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    ScrollView { details.padding(20) }
                        .frame(width: 380)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        picture
                            .frame(maxWidth: .infinity)
                            .aspectRatio(post.aspect, contentMode: .fit)
                        details.padding(20)
                    }
                }
            }
        }
        .navigationTitle(isMine ? "내 사진" : "\(post.source.title) #\(post.parentID ?? post.postID)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    taste.toggleFavorite(post)
                } label: {
                    Image(systemName: taste.isFavorite(post) ? "heart.fill" : "heart")
                        .foregroundStyle(taste.isFavorite(post) ? .pink : .primary)
                }
                .accessibilityLabel(taste.isFavorite(post) ? "좋아요 취소" : "좋아요")
                if isMine {
                    // 내 사진은 사이트 주소가 없어 그림 파일을 공유
                    ShareLink(item: GalleryMine.fileURL(for: post.fileURL) ?? post.fileURL)
                } else {
                    ShareLink(item: post.pageURL)
                }
                if archive.contains(post) {
                    Button(role: .destructive) {
                        archive.remove(post)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("분석함에서 지우기")
                }
            }
        }
        .fullScreenCover(item: $viewer) { item in
            DAImageViewer(item: item)
                .galleryLockCover()
        }
        .confirmationDialog("이 사진을 내 사진에서 지울까요? 사진 앱이나 Mac의 원본은 그대로 있습니다.",
                            isPresented: $confirmRemoveMine, titleVisibility: .visible) {
            Button("내 사진에서 지우기", role: .destructive) {
                mine.remove(post)
                dismiss()
            }
        }
    }

    // MARK: 그림

    @ViewBuilder
    private var picture: some View {
        if post.isVideo {
            // 움짤·동영상: 받아서 반복 재생. 분석함에 있으면 받기 전·실패 때 저장된 첫 장면을 보여 줌
            GalleryVideoView(post: post, poster: archive.fileURL(for: post) ?? post.sampleURL)
                .background(Color.black.opacity(0.04))
        } else {
            still
        }
    }

    private var still: some View {
        let local = archive.fileURL(for: post)
        return ZStack {
            Color.black.opacity(0.04)
            if let local {
                // 분석함에 저장된 그림: 인터넷 없이도 보임
                GalleryRemoteImage(url: local, contentMode: .fit)
            } else {
                GalleryRemoteImage(url: post.previewURL, contentMode: .fit)
                    .blur(radius: 6)
                GalleryRemoteImage(url: post.sampleURL, contentMode: .fit)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            viewer = DAViewerItem(url: local ?? GalleryMine.fileURL(for: post.fileURL) ?? post.fileURL,
                                  filename: post.fileName)
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("크게 보기")
    }

    // MARK: 정보

    private var details: some View {
        VStack(alignment: .leading, spacing: 24) {
            summary
            actions
            GalleryCommentSection(post: post, fromArchive: fromArchive)
                .id(post.id)
            if !post.tags.isEmpty || !post.artists.isEmpty {
                tags
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        HStack(spacing: 10) {
            if post.rating != .safe { GalleryRatingBadge(rating: post.rating) }
            if post.isVideo { Label("움짤", systemImage: "play.rectangle") }
            if isMine {
                Label(mine.photo(for: post)?.origin == "tiger" ? "Tiger" : "사진 앱", systemImage: "photo")
            } else {
                Label("\(post.score)", systemImage: "arrow.up")
            }
            Text("\(post.width)×\(post.height)")
            if let created = post.created {
                Text(created.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private var actions: some View {
        let liked = taste.isFavorite(post)
        return HStack(spacing: 10) {
            Button {
                taste.toggleFavorite(post)
            } label: {
                Label("좋아요", systemImage: liked ? "heart.fill" : "heart")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .laenaGlassButton(prominent: true)
            .tint(.pink)

            if isMine {
                Button(role: .destructive) {
                    confirmRemoveMine = true
                } label: {
                    Label("지우기", systemImage: "trash")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .laenaGlassButton()
            } else {
                Button {
                    taste.dislike(post)
                    dismiss()
                } label: {
                    Label("별로", systemImage: "hand.thumbsdown")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .laenaGlassButton()
                .accessibilityLabel("별로예요 (숨기기)")

                Link(destination: post.pageURL) {
                    Label("사이트", systemImage: "safari")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .laenaGlassButton()
            }
        }
        .tint(.primary)
    }

    private var tags: some View {
        let shown = post.artists + post.tags.filter { !post.artists.contains($0) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("태그")
                .font(.headline)
            Text("누르면 그 태그로 검색합니다. 좋아요를 누를수록 자주 고른 태그가 추천에 반영돼요.")
                .font(.caption)
                .foregroundStyle(.secondary)
            GalleryFlowLayout(spacing: 6) {
                ForEach(shown, id: \.self) { tag in
                    Button {
                        store.search(tag: tag)
                        dismiss()
                    } label: {
                        tagChip(tag, artist: post.artists.contains(tag))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func tagChip(_ tag: String, artist: Bool) -> some View {
        let weight = taste.weights[tag] ?? 0
        return HStack(spacing: 4) {
            if artist { Image(systemName: "paintbrush.pointed").font(.caption2) }
            Text(tag.replacingOccurrences(of: "_", with: " "))
            if weight > 0.5 { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.pink) }
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            weight > 0.5 ? Color.pink.opacity(0.14) : Color(.secondarySystemFill),
            in: Capsule())
    }
}

// MARK: - AI 코멘트

/// Mac 분석과 API 직접 분석의 결과를 보여 주고 분석함에 저장합니다.
private struct GalleryCommentSection: View {
    let post: GalleryPost
    let fromArchive: Bool
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(GalleryQueue.self) private var queue
    @Environment(TigerHostBrowser.self) private var tiger

    /// 이 화면에서 받은 결과. 자동 저장을 꺼도 페르소나 사이를 오가며 확인할 수 있습니다.
    @State private var fetched: [String: PersonaResult] = [:]
    @State private var working = false
    @State private var problem: String?
    @State private var started: Date?
    @State private var showSettings = false
    @State private var showPersonas = false
    @State private var selectedComment: GalleryCommentSelection?
    @State private var personaBeforeSettings: String?
    /// 직접 분석 답을 받는 중 (스트리밍)
    @State private var streamingText: String?

    /// 내 사진은 Mac이 받아 갈 수 없어서 API 직접 분석만
    private var directOnly: Bool { post.source == .mine }

    /// 번역 기다리는 영어 설명
    private struct PendingTranslation {
        var english: CaptionResult
        var started: Date
        /// 번역이 끝나면 분석함에 저장할지
        var save: Bool
    }
    @State private var pending: PendingTranslation?
    @State private var translation: TranslationSession.Configuration?
    @State private var translating = false

    private var savedKeys: [String] {
        archive.entry(for: post)?.comments.keys.sorted() ?? []
    }

    private var savedPersonaIDs: [String] {
        savedKeys.filter { GalleryCommentSelection(archiveKey: $0).kind == .persona }
    }

    private var directPersonas: [PersonaInfo] {
        let live = caption.directPersonas.map {
            PersonaInfo(id: GalleryCommentSelection.direct($0.id).archiveKey, name: $0.name)
        }
        let liveKeys = Set(live.map(\.id))
        let archived = Set(savedKeys).union(fetched.keys).sorted().compactMap { key -> PersonaInfo? in
            guard !liveKeys.contains(key), GalleryCommentSelection(archiveKey: key).kind == .direct else { return nil }
            let result = fetched[key] ?? archive.comment(for: post, persona: key)
            let name = result?.analysisPersona.map { "\($0) (기존 분석)" } ?? "기존 분석"
            return PersonaInfo(id: key, name: name)
        }
        return live + archived
    }

    private var directOptions: GalleryDirectAnalysis.Options? {
        guard case .direct(let id?) = selection,
              let persona = caption.directPersonas.first(where: { $0.id == id }) else { return nil }
        return .init(model: caption.directModel, persona: persona)
    }

    private var selection: GalleryCommentSelection {
        if let selectedComment { return selectedComment }
        let preferred = caption.selection
        if directOnly, preferred.kind != .direct {
            let direct = GalleryCommentSelection.direct(caption.directPersona.id)
            return fromArchive ? direct.preferringSaved(savedKeys) : direct
        }
        if fromArchive || (preferred.kind != .direct && caption.baseURL == nil) {
            return preferred.preferringSaved(savedKeys)
        }
        return preferred
    }

    private var personas: [PersonaInfo] {
        var list = caption.personas
        let known = Set(list.map(\.id))
        list += savedPersonaIDs.filter { !known.contains($0) }.map { PersonaInfo(id: $0, name: $0) }
        if !list.isEmpty, case .persona(let id) = selection, !list.contains(where: { $0.id == id }) {
            list.append(PersonaInfo(id: id, name: id))
        }
        return list
    }

    private func select(_ value: GalleryCommentSelection) {
        selectedComment = value
        if directOnly {
            // 내 사진에서 고른 것이 사이트 그림의 분석 종류를 바꾸지 않게 페르소나만 따라감
            if case .direct(let id?) = value, caption.directPersonas.contains(where: { $0.id == id }) {
                caption.directPersonaID = id
            }
        } else {
            caption.selection = value
        }
    }

    private func applyPersonaFromSettings() {
        defer { personaBeforeSettings = nil }
        guard selection.kind == .direct,
              let previous = personaBeforeSettings, previous != caption.directPersonaID else { return }
        select(.direct(caption.directPersona.id))
    }

    /// 탭과 같은 종류의 결과만 표시합니다.
    private var result: PersonaResult? {
        fetched[selection.archiveKey] ?? archive.comment(for: post, persona: selection.archiveKey)
    }

    private var lookupID: String {
        let host = fromArchive || selection.kind == .direct ? "" : caption.baseURL?.absoluteString ?? ""
        return "\(post.id)|\(selection.archiveKey)|\(host)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AI 코멘트", systemImage: "text.viewfinder")
                    .font(.headline)
                Spacer()
                if case .persona(let id) = selection, !personas.isEmpty {
                    Picker("페르소나", selection: Binding(
                        get: { selection.kind == .persona ? selection.archiveKey : id },
                        set: { select(.persona($0)) })) {
                        ForEach(personas) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .disabled(working)
                } else if selection.kind == .direct {
                    GalleryPersonaMenu(
                        showManager: Binding(get: { showPersonas }, set: { show in
                            if show { personaBeforeSettings = caption.directPersonaID }
                            showPersonas = show
                        }),
                        savedSelection: Binding(get: { selection.archiveKey }, set: { select(.init(archiveKey: $0)) }),
                        choices: directPersonas)
                        .font(.subheadline)
                        .disabled(working)
                    Button {
                        personaBeforeSettings = caption.directPersonaID
                        showSettings = true
                    } label: {
                        Label("직접 분석 설정", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(working)
                }
            }

            if !directOnly {
            Picker("코멘트 종류", selection: Binding(get: { selection.kind }, set: { kind in
                let preferred = GalleryCommentSelection(kind: kind, personaID: caption.personaID,
                                                        directPersonaID: caption.directPersona.id)
                let sameKindKeys = savedKeys.filter { GalleryCommentSelection(archiveKey: $0).kind == kind }
                select(fromArchive ? preferred.preferringSaved(sameKindKeys) : preferred)
            })) {
                ForEach(GalleryCommentSelection.Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(working)
            }

            if let result, streamingText == nil {
                resultView(result)
            }
            if directOptions != nil {
                if caption.hasDirectAPIKey || working {
                    askView(service: "Gemini", hasResult: result != nil)
                } else {
                    Text("API 직접 분석을 사용하려면 이 iPad에 Gemini API 키를 등록하세요.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("갤러리 설정 열기") {
                        personaBeforeSettings = caption.directPersonaID
                        showSettings = true
                    }
                        .laenaGlassButton()
                }
            } else if selection.kind != .direct, result == nil {
                switch caption.host {
                case .searching:
                    Text("이미지 분석을 켠 Mac을 찾는 중…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                case .notFound:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("이미지 분석을 켠 Mac을 찾지 못했습니다. Mac의 LAena Host에서 '이미지 분석'을 켜 주세요. 밖에서는 갤러리 설정에 Mac의 Tailscale 주소를 넣으면 됩니다.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("다시 찾기") { Task { await caption.locate(using: tiger) } }
                            .laenaGlassButton()
                    }
                case .found(let name, _):
                    askView(service: name)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassBackground(in: RoundedRectangle(cornerRadius: LAenaTheme.tileCorner, style: .continuous))
        .translationTask(translation) { session in
            await translate(using: session)
        }
        .sheet(isPresented: $showSettings, onDismiss: applyPersonaFromSettings) {
            GallerySettingsView().galleryLockCover()
        }
        .sheet(isPresented: $showPersonas, onDismiss: applyPersonaFromSettings) {
            NavigationStack { GalleryPersonaListView() }
                .galleryLockCover()
        }
        .onAppear {
            if fromArchive, selectedComment == nil { selectedComment = selection }
        }
        .task(id: lookupID) {
            guard !working else { return }
            problem = nil
            let requested = selection
            guard !fromArchive, result == nil else { return }
            // Mac에 이미 만든 설명이 있으면 모델을 켜지 않고 바로 보여 줌
            switch requested {
            case .persona(let id):
                guard let saved = try? await caption.comment(for: post, persona: id, onlySaved: true),
                      !Task.isCancelled, requested == selection, !working else { return }
                fetched[saved.persona] = saved
                // 분석함에 있는 그림이면 이 코멘트도 같이 보관 (그림은 다시 받지 않음)
                if archive.contains(post) { await archive.save(post, comment: saved) }
            case .translate:
                guard let english = try? await caption.caption(for: post, mode: .long, onlySaved: true),
                      !Task.isCancelled, requested == selection, !working else { return }
                requestTranslation(english, save: archive.contains(post))
            case .direct:
                break
            }
        }
    }

    // MARK: 번역 (이 iPad의 애플 번역, 인터넷의 AI로 보내지 않음)

    private func requestTranslation(_ english: CaptionResult, save: Bool) {
        working = true
        pending = PendingTranslation(english: english, started: started ?? .now, save: save)
        if translation == nil {
            translation = .init(source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: "ko"))
        } else {
            translation?.invalidate()
        }
    }

    private func translate(using session: TranslationSession) async {
        guard let job = pending, !translating else { return }
        translating = true
        defer {
            pending = nil
            translating = false
            working = false
        }
        do {
            let response = try await session.translate(job.english.text)
            let translated = PersonaResult(
                key: post.id,
                persona: GalleryCommentSelection.translateID,
                text: response.targetText,
                caption: job.english.text,
                provider: nil,
                refused: false,
                cached: job.english.cached,
                seconds: Date().timeIntervalSince(job.started))
            fetched[translated.persona] = translated
            if job.save { await archive.save(post, comment: translated) }
        } catch {
            problem = "번역하지 못했습니다. 설정 › 앱 › 번역에서 한국어·영어를 받아 두었는지 확인하세요. (\(error.localizedDescription))"
        }
    }

    private func resultView(_ result: PersonaResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GalleryCommentText(text: result.text)
                .textSelection(.enabled)
            Text(footnote(result))
                .font(.caption)
                .foregroundStyle(result.refused ? .orange : .secondary)
            if !result.refused, !result.caption.isEmpty {
                DisclosureGroup("영어 원문 (조이캡션)") {
                    Text(result.caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption)
            }
            archiveRow(result)
                .padding(.top, 4)
            if GalleryCommentSelection(archiveKey: result.persona).kind == .direct, !working {
                // 분석에 이어 이 그림을 두고 대화 (분석함에 저장)
                GalleryChatEntry(post: post, analysis: result)
                    .id(result.persona)
                    .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func archiveRow(_ result: PersonaResult) -> some View {
        let saved = archive.comment(for: post, persona: result.persona)
        if archive.saving.contains(post.id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("분석함에 그림 저장 중…")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else if GalleryCommentSelection(archiveKey: result.persona).kind == .direct ? saved == result : saved != nil {
            Label("분석함에 저장됨 · 이 iPad", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let error = archive.lastError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                Button {
                    Task { await archive.save(post, comment: result) }
                } label: {
                    Label(saved == nil ? "분석함에 저장 (이 iPad)" : "새 결과를 분석함에 저장",
                          systemImage: "square.and.arrow.down")
                }
                .laenaGlassButton()
                .tint(LAenaModule.gallery.color)
            }
        }
    }

    private func askView(service: String, hasResult: Bool = false) -> some View {
        Group {
            if let job = queue.activeJob(for: post, archiveKey: selection.archiveKey) {
                // 대기열에서 처리 중: 끝나면 분석함에 저장되고 여기 바로 보임
                HStack(spacing: 10) {
                    if job.state == .working { ProgressView() } else { Image(systemName: "clock") }
                    Text(job.state == .working ? "대기열에서 \(service)이(가) 분석하는 중…" : "분석 대기열에서 기다리는 중")
                    Spacer()
                    Button("빼기") { queue.remove(job.id) }
                        .buttonStyle(.borderless)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else if working {
                VStack(alignment: .leading, spacing: 10) {
                if let streamingText, !streamingText.isEmpty {
                    // 받는 대로 바로 보여 줌
                    GalleryCommentText(text: streamingText)
                }
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pending != nil ? "번역하는 중…"
                             : streamingText?.isEmpty == false ? "\(service)이(가) 답하는 중…"
                             : "\(service)이(가) 그림을 보는 중…")
                        if let started {
                            Text(started, style: .timer)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .font(.subheadline)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem {
                        Text(problem)
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    Button {
                        Task { await ask() }
                    } label: {
                        switch selection.kind {
                        case .translate:
                            Label("번역 받기", systemImage: "character.book.closed")
                        case .persona:
                            Label("코멘트 받기", systemImage: "sparkles")
                        case .direct:
                            Label(hasResult ? "다시 분석" : "Gemini로 사진 분석", systemImage: "sparkles")
                        }
                    }
                    .laenaGlassButton(prominent: true)
                    .tint(LAenaModule.gallery.color)
                    if !hasResult {
                        Button {
                            queue.add(post, selection: selection)
                        } label: {
                            Label("대기열에 넣고 다른 그림 보기", systemImage: "tray.and.arrow.down")
                        }
                        .laenaGlassButton()
                        .tint(LAenaModule.gallery.color)
                    }
                    Text(explanation(service: service))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func explanation(service: String) -> String {
        let save = archive.autoSave ? " 받은 것은 그림과 함께 분석함에 저장됩니다." : ""
        switch selection.kind {
        case .persona:
            return "\(service)의 로컬 모델이 그림을 영어로 설명하고, 안전 등급은 Gemini · 그 외는 Grok이 페르소나 말투로 다듬습니다. AI에는 그림이 아니라 설명 글만 갑니다." + save
        case .translate:
            return "\(service)의 로컬 모델이 그림을 영어로 자세히 설명하고, 이 iPad가 그대로 한국어로 번역합니다. 외부 AI를 거치지 않아 거절이나 순화가 없습니다. 처음 한 번은 번역 언어를 내려받을지 묻습니다." + save
        case .direct:
            let name = directOptions?.persona.name ?? caption.directPersona.name
            return "\(caption.directModel.title) · \(name). 이 iPad가 그림을 Gemini에 보냅니다. 유료 프로젝트는 사용량에 따라 과금됩니다." + save
        }
    }

    private func ask() async {
        guard !working else { return }
        working = true
        started = .now
        problem = nil
        do {
            let comment: PersonaResult?
            switch selection {
            case .persona(let id):
                comment = try await caption.comment(for: post, persona: id)
            case .direct:
                guard let directOptions else {
                    working = false
                    return
                }
                streamingText = ""
                defer { streamingText = nil }
                comment = try await caption.directAnalysis(for: post, localImage: archive.fileURL(for: post),
                                                           options: directOptions,
                                                           onText: { streamingText = $0 })
            case .translate:
                guard let english = try await caption.caption(for: post, mode: .long) else {
                    working = false
                    return
                }
                // 번역이 끝나면 translate(using:)에서 working을 끔
                requestTranslation(english, save: archive.autoSave)
                return
            }
            if let comment {
                fetched[comment.persona] = comment
                if archive.autoSave { await archive.save(post, comment: comment) }
            }
            working = false
        } catch {
            working = false
            if (error as? URLError)?.code == .cancelled { return }
            problem = error.localizedDescription
        }
    }

    private func footnote(_ result: PersonaResult) -> String {
        if result.persona == GalleryCommentSelection.translateID {
            return "번역만 · 이 iPad에서 번역 · " + (result.cached ? "저장된 설명" : String(format: "%.0f초", result.seconds))
        }
        if GalleryCommentSelection(archiveKey: result.persona).kind == .direct {
            return [result.analysisModel ?? "Gemini", result.analysisPersona, String(format: "%.0f초", result.seconds)]
                .compactMap { $0 }.joined(separator: " · ")
        }
        let who = caption.personas.first { $0.id == result.persona }?.name ?? result.persona
        let by = result.refused ? "AI가 거절해서 영어 설명을 보여 줌" : (result.provider?.title ?? "")
        let time = result.cached ? "저장된 코멘트" : String(format: "%.0f초", result.seconds)
        return "\(who) · \(by) · \(time)"
    }
}

// MARK: - 줄바꿈 배치

/// 칩을 가로로 늘어놓다가 넘치면 다음 줄로
struct GalleryFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
