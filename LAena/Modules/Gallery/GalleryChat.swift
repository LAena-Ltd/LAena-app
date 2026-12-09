import SwiftUI

/// 그림을 두고 Gemini와 나눈 대화의 한 마디. 분석함의 그림 항목에 같이 저장됩니다.
struct GalleryChatMessage: Codable, Hashable, Identifiable, Sendable {
    enum Role: String, Codable, Sendable { case user, model }

    var id = UUID()
    var role: Role
    var text: String
    var date = Date()
    /// 답한 모델·페르소나 이름 (답에만)
    var model: String?
    var persona: String?
    /// Gemini가 답에 붙여 준 생각 서명. 다음 요청에 그대로 돌려줌
    var signature: String?

    var turn: GalleryDirectAnalysis.Turn {
        .init(role: role == .user ? .user : .model, text: text, signature: signature)
    }

    /// 미리보기용으로 Markdown 기호를 뺀 글
    var previewText: String {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { line in
                var line = line.trimmingCharacters(in: .whitespaces)
                while line.hasPrefix("#") || line.hasPrefix(">") { line.removeFirst() }
                if line.hasPrefix("- ") || line.hasPrefix("* ") { line.removeFirst(2) }
                return line.trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
    }
}

// MARK: - 분석 아래의 대화 입구

/// API 직접 분석 결과 밑에 붙는 "더 물어보기" 버튼
struct GalleryChatEntry: View {
    let post: GalleryPost
    let analysis: PersonaResult

    @Environment(GalleryArchive.self) private var archive
    @State private var showChat = false

    var body: some View {
        let chat = archive.chat(for: post, analysisKey: analysis.persona)
        let questions = chat.filter { $0.role == .user }.count
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showChat = true
            } label: {
                Label(questions == 0 ? "이 그림에 대해 더 물어보기" : "대화 이어 가기 · 질문 \(questions)개",
                      systemImage: "bubble.left.and.bubble.right")
            }
            .laenaGlassButton(prominent: questions > 0)
            .tint(LAenaModule.gallery.color)
            if let last = chat.last(where: { $0.role == .model }), questions > 0 {
                Text(last.previewText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .sheet(isPresented: $showChat) {
            GalleryChatView(post: post, analysis: analysis)
                .galleryLockCover()
        }
    }
}

// MARK: - 대화 화면

/// 그림을 두고 Gemini와 이어서 대화. 보낼 때마다 그림과 지난 대화를 모두 함께 보내서 맥락을 기억하고,
/// 대화는 분석 결과의 페르소나별로 저장됩니다.
struct GalleryChatView: View {
    let post: GalleryPost

    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(\.dismiss) private var dismiss

    /// 대화를 처음 열 때의 첫 답 (분석 결과)
    @State private var opening: GalleryChatMessage
    private let analysis: PersonaResult

    @State private var draft = ""
    @State private var pending: GalleryChatMessage?
    @State private var sending = false
    /// 받는 중인 답 (스트리밍)
    @State private var streaming: String?
    /// 마지막 답을 다시 받는 중 (그동안 예전 답은 감춤)
    @State private var regenerating = false
    @State private var sentAt: Date?
    @State private var problem: String?
    @State private var confirmClear = false
    @FocusState private var composing: Bool

    init(post: GalleryPost, analysis: PersonaResult) {
        self.post = post
        self.analysis = analysis
        _opening = State(initialValue: GalleryChatMessage(
            role: .model, text: analysis.text, model: analysis.analysisModel, persona: analysis.analysisPersona))
    }

    private var saved: [GalleryChatMessage] { archive.chat(for: post, analysisKey: analysis.persona) }

    private var persona: GalleryDirectAnalysis.Persona? {
        switch GalleryCommentSelection(archiveKey: analysis.persona) {
        case .direct(let id?): return caption.directPersonas.first { $0.id == id }
        case .direct(nil):
            guard let name = analysis.analysisPersona else { return .neutral }
            let matches = caption.directPersonas.filter { $0.name == name }
            return matches.count == 1 ? matches.first : nil
        default: return nil
        }
    }

    private var personaName: String { persona?.name ?? analysis.analysisPersona ?? "기존 분석" }

    /// 화면의 대화: 저장된 대화(없으면 분석 답 하나) + 보내는 중인 질문
    private var messages: [GalleryChatMessage] {
        var list = saved.isEmpty ? [opening] : saved
        if regenerating, list.count > 1, list.last?.role == .model { list.removeLast() }
        if let pending { list.append(pending) }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        header
                        ForEach(messages) { message in
                            bubble(message).id(message.id)
                        }
                        if sending {
                            typing.id("typing")
                        }
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                                .id("problem")
                        }
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { scrollToEnd(proxy, animated: false) }
                .onChange(of: messages.count) { scrollToEnd(proxy) }
                .onChange(of: sending) { scrollToEnd(proxy) }
                .onChange(of: streaming?.count ?? 0) { scrollToEnd(proxy, animated: false) }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("그림과 대화 · \(personaName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button("대화 지우기", systemImage: "trash", role: .destructive) { confirmClear = true }
                            .disabled(saved.isEmpty || sending)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("더 보기")
                }
            }
            .confirmationDialog("이 페르소나와 나눈 대화를 지울까요? 첫 분석 결과는 남습니다.",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("대화 지우기", role: .destructive) {
                    archive.setChat([], for: post, analysisKey: analysis.persona)
                    problem = nil
                }
            }
        }
    }

    // MARK: 위쪽 그림

    private var header: some View {
        HStack(spacing: 12) {
            GalleryRemoteImage(url: archive.fileURL(for: post).map(GalleryImageCache.thumbnailURL) ?? post.previewURL)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(post.source == .mine ? "내 사진" : "\(post.source.title) #\(String(post.parentID ?? post.postID))")
                    .font(.headline)
                Text("보낼 때마다 그림과 지난 대화를 함께 보내서 Gemini가 앞의 맥락을 압니다. 대화는 분석함에 저장돼요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: 말풍선

    @ViewBuilder
    private func bubble(_ message: GalleryChatMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 60)
                GalleryCommentText(text: message.text, fillsWidth: false)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(LAenaModule.gallery.color.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .opacity(message.id == pending?.id ? 0.6 : 1)
            }
            .contextMenu {
                Button("복사", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
            }
        case .model:
            VStack(alignment: .leading, spacing: 6) {
                GalleryCommentText(text: message.text)
                    .textSelection(.enabled)
                Text([message.persona, message.model].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contextMenu {
                Button("복사", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                if canRegenerate(message) {
                    Button("다시 답하기", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await regenerate() }
                    }
                }
            }
        }
    }

    /// 답을 기다리는 동안: 받은 데까지 말풍선에 바로 보여 줌
    @ViewBuilder
    private var typing: some View {
        if let streaming, !streaming.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                GalleryCommentText(text: streaming)
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("\(personaName) · 받는 중")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("\(personaName) · Gemini가 답하는 중…")
                if let sentAt {
                    Text(sentAt, style: .timer).monospacedDigit()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 입력

    @ViewBuilder
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !caption.hasDirectAPIKey {
                Text("갤러리 설정 › API 직접 분석에 Gemini API 키를 저장하면 대화할 수 있습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if persona == nil {
                Text("보관된 대화입니다. 새 질문은 사진 상세에서 사용할 페르소나를 선택해 보내세요.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("이 그림에 대해 물어보기", text: $draft, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($composing)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .onSubmit { Task { await send() } }
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 34))
                    }
                    .tint(LAenaModule.gallery.color)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                    .accessibilityLabel("보내기")
                }
                Text("\(personaName) · \(caption.directModel.title) · 질문마다 그림이 Gemini로 다시 전송됩니다")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: 보내기

    private func send() async {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !sending, let persona else { return }
        problem = nil
        draft = ""
        let ask = GalleryChatMessage(role: .user, text: question)
        pending = ask
        sending = true
        streaming = nil
        sentAt = .now
        defer {
            sending = false
            pending = nil
            streaming = nil
        }
        // 대화는 분석함의 그림 항목에 저장되므로, 처음이면 그림과 분석 결과부터 분석함에 넣음
        if archive.comment(for: post, persona: analysis.persona) == nil {
            await archive.save(post, comment: analysis)
            guard archive.comment(for: post, persona: analysis.persona) != nil else {
                problem = archive.lastError ?? "그림을 분석함에 저장하지 못해 대화를 시작할 수 없습니다."
                draft = question
                return
            }
        }
        let base = saved.isEmpty ? [opening] : saved
        let options = GalleryDirectAnalysis.Options(model: caption.directModel, persona: persona)
        do {
            let reply = try await caption.directChat(for: post, localImage: archive.fileURL(for: post),
                                                     history: (base + [ask]).map(\.turn), options: options,
                                                     onText: { streaming = $0 })
            let answer = GalleryChatMessage(role: .model, text: reply.text, model: options.model.title,
                                            persona: options.persona.name, signature: reply.signature)
            archive.setChat(base + [ask, answer], for: post, analysisKey: analysis.persona)
        } catch {
            // 실패한 질문은 저장하지 않고 입력창에 되돌림
            if draft.isEmpty { draft = question }
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            problem = error.localizedDescription
        }
    }

    /// 현재 대화에서 마지막 답만 다시 받습니다.
    private func canRegenerate(_ message: GalleryChatMessage) -> Bool {
        !sending && persona != nil && caption.hasDirectAPIKey && saved.count >= 3 && saved.last?.id == message.id
    }

    private func regenerate() async {
        guard saved.count >= 3, saved.last?.role == .model, !sending, let persona else { return }
        let base = Array(saved.dropLast())
        let options = GalleryDirectAnalysis.Options(model: caption.directModel, persona: persona)
        problem = nil
        sending = true
        regenerating = true
        streaming = nil
        sentAt = .now
        defer {
            sending = false
            regenerating = false
            streaming = nil
        }
        do {
            let reply = try await caption.directChat(for: post, localImage: archive.fileURL(for: post),
                                                     history: base.map(\.turn), options: options,
                                                     onText: { streaming = $0 })
            let answer = GalleryChatMessage(role: .model, text: reply.text, model: options.model.title,
                                            persona: options.persona.name, signature: reply.signature)
            archive.setChat(base + [answer], for: post, analysisKey: analysis.persona)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            problem = error.localizedDescription
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool = true) {
        let target: AnyHashable? = problem != nil ? AnyHashable("problem")
            : sending ? AnyHashable("typing") : messages.last.map { AnyHashable($0.id) }
        guard let target else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .bottom) }
        } else {
            proxy.scrollTo(target, anchor: .bottom)
        }
    }
}

// MARK: - 페르소나 고르기

/// 직접 분석·대화에 쓸 페르소나를 바로 바꾸는 메뉴
struct GalleryPersonaMenu: View {
    @Binding var showManager: Bool
    var savedSelection: Binding<String>? = nil
    var choices: [PersonaInfo]? = nil
    @Environment(GalleryCaptionClient.self) private var caption

    var body: some View {
        let selection = savedSelection ?? Binding(get: { caption.directPersonaID }, set: { caption.directPersonaID = $0 })
        let entries = choices ?? caption.directPersonas.map { PersonaInfo(id: $0.id, name: $0.name) }
        let name = entries.first(where: { $0.id == selection.wrappedValue })?.name ?? caption.directPersona.name
        Menu {
            Picker("페르소나", selection: selection) {
                ForEach(entries) { persona in
                    Text(persona.name).tag(persona.id)
                }
            }
            Divider()
            Button("페르소나 관리…", systemImage: "slider.horizontal.3") { showManager = true }
        } label: {
            Label(name, systemImage: "theatermasks")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("페르소나: \(name)")
    }
}
