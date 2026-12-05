import SwiftUI
import PhotosUI

/// 채널·DM 채팅 화면
struct DAChatView: View {
    @Environment(DiscordAltClient.self) private var client
    @Environment(\.scenePhase) private var scenePhase
    let channelId: String

    @State private var draft = ""
    @State private var loading = false
    @State private var loadingOlder = false
    @State private var problem: String?
    /// 처음 불러오기에 실패했을 때 (목록이 비어 있을 때만 화면에 보임)
    @State private var loadFailed: String?
    @State private var profileUser: DAUser?
    @FocusState private var inputFocused: Bool

    // 첨부
    @State private var uploads: [DAUpload] = []
    @State private var uploading = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false

    // 답장·수정·삭제·반응·이미지
    @State private var replyTo: DAMessage?
    @State private var mentionReplied = true
    @State private var editing: DAMessage?
    @State private var confirmDelete: DAMessage?
    @State private var reactingTo: DAMessage?
    @State private var viewer: DAViewerItem?
    @State private var highlighted: String?

    private var channel: DAChannel? { client.channel(channelId) }
    private var list: [DAMessage] { client.messages[channelId] ?? [] }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, message in
                        DAMessageRow(
                            message: message,
                            compact: isCompact(index),
                            highlighted: highlighted == message.id || replyTo?.id == message.id || editing?.id == message.id,
                            actions: actions(proxy: proxy))
                            .id(message.id)
                    }
                }
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) { composer }
        .overlay {
            if list.isEmpty {
                if loading {
                    ProgressView()
                } else if let loadFailed {
                    ContentUnavailableView {
                        Label("대화를 불러오지 못했습니다", systemImage: "exclamationmark.bubble")
                    } description: {
                        Text(loadFailed)
                    } actions: {
                        Button("다시 불러오기") { Task { await load() } }
                            .buttonStyle(.borderedProminent)
                            .tint(DAStyle.accent)
                    }
                }
            }
        }
        .navigationTitle(channel.map { $0.kind == .text || $0.kind == .announcement ? "# \($0.title)" : $0.title } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            client.activeChannel = channelId
            if list.isEmpty {
                await load()
            } else {
                // 다시 들어왔을 때: 자리를 비운 사이 온 메시지까지 채움 (예전에는 들고 있던 목록만 보여서 빠졌음)
                try? await client.refreshMessages(channel: channelId)
            }
            client.ack(channel: channelId)
        }
        .onChange(of: client.status) { _, status in
            // 앱을 켜자마자 네트워크가 안 돼서 못 불러왔으면 연결되는 대로 다시
            if status == .connected, list.isEmpty, !loading { Task { await load() } }
        }
        .onDisappear {
            if client.activeChannel == channelId { client.activeChannel = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                try? await client.refreshMessages(channel: channelId)
                client.ack(channel: channelId)
            }
        }
        .onChange(of: draft) { _, text in
            if editing == nil, !text.isEmpty { client.sendTyping(channel: channelId) }
        }
        .sheet(item: $profileUser) { user in
            DAProfileView(user: user)
        }
        .sheet(item: $reactingTo) { message in
            DAEmojiPicker { emoji in react(emoji, on: message) }
        }
        .fullScreenCover(item: $viewer) { item in
            DAImageViewer(item: item)
        }
        .confirmationDialog("이 메시지를 삭제할까요?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible, presenting: confirmDelete) { message in
            Button("삭제", role: .destructive) {
                Task {
                    do { try await client.delete(message) } catch { problem = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("삭제하면 되돌릴 수 없습니다.")
        }
        .alert("오류", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        loadFailed = nil
        do { try await client.loadMessages(channel: channelId) } catch { loadFailed = error.localizedDescription }
        loading = false
    }

    // MARK: 메시지 동작

    private func actions(proxy: ScrollViewProxy) -> DAMessageActions {
        DAMessageActions(
            myId: client.me?.id,
            openProfile: { profileUser = $0 },
            reply: { m in
                editing = nil
                replyTo = m
                inputFocused = true
            },
            edit: { m in
                replyTo = nil
                editing = m
                draft = m.content ?? ""
                inputFocused = true
            },
            delete: { confirmDelete = $0 },
            react: { emoji, m in react(emoji, on: m) },
            pickReaction: { reactingTo = $0 },
            openImage: { viewer = $0 },
            jumpTo: { id in
                guard list.contains(where: { $0.id == id }) else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
                highlighted = id
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    if highlighted == id { withAnimation { highlighted = nil } }
                }
            })
    }

    private func react(_ emoji: DAEmoji, on message: DAMessage) {
        // 화면에 보이는 최신 상태로 (시트가 열린 사이 바뀌었을 수 있음)
        let current = list.first { $0.id == message.id } ?? message
        Task {
            do { try await client.toggleReaction(emoji, on: current) } catch { problem = error.localizedDescription }
        }
    }

    // MARK: 머리

    /// 맨 위: 이전 메시지 불러오기 / 채널 시작
    @ViewBuilder
    private var header: some View {
        if client.reachedStart.contains(channelId) {
            VStack(alignment: .leading, spacing: 6) {
                Text(channel?.title ?? "")
                    .font(.title2.weight(.bold))
                Text(channel?.topic ?? "대화의 시작입니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        } else if !list.isEmpty {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(12)
            .onAppear(perform: loadOlder)
        }
    }

    private func loadOlder() {
        guard !loadingOlder else { return }
        loadingOlder = true
        Task {
            do { try await client.loadMessages(channel: channelId, older: true) } catch { problem = error.localizedDescription }
            loadingOlder = false
        }
    }

    /// 같은 사람이 7분 안에 이어서 보낸 메시지는 이름·사진을 생략 (답장은 항상 머리를 보임)
    private func isCompact(_ index: Int) -> Bool {
        guard index > 0 else { return false }
        let prev = list[index - 1], cur = list[index]
        return !cur.isReply && prev.author?.id == cur.author?.id && cur.date.timeIntervalSince(prev.date) < 7 * 60
    }

    // MARK: 입력창

    private var canSend: Bool {
        !uploading && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!uploads.isEmpty && editing == nil))
    }

    private var composer: some View {
        VStack(spacing: 0) {
            typingLine
            if let replyTo {
                contextBar(icon: "arrowshape.turn.up.left.fill",
                           text: "\(replyTo.author?.displayName ?? "알 수 없음")님에게 답장") {
                    Button {
                        mentionReplied.toggle()
                    } label: {
                        Label(mentionReplied ? "알림 켬" : "알림 끔", systemImage: mentionReplied ? "at" : "at.badge.minus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(mentionReplied ? DAStyle.accent : .secondary)
                    }
                    .buttonStyle(.plain)
                } onClose: {
                    self.replyTo = nil
                }
            }
            if editing != nil {
                contextBar(icon: "pencil", text: "메시지 수정 중") { EmptyView() } onClose: {
                    editing = nil
                    draft = ""
                }
            }
            if !uploads.isEmpty {
                DAUploadTray(uploads: $uploads)
            }
            if uploading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("파일 올리는 중…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            inputRow
        }
        .background(.bar)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    do { add(try DAUpload.from(fileURL: url)) } catch { problem = "\(url.lastPathComponent)을(를) 읽을 수 없습니다." }
                }
            case .failure(let error):
                problem = error.localizedDescription
            }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                for (i, item) in items.enumerated() {
                    do {
                        if let up = try await DAUpload.from(photo: item, index: i) { add(up) }
                    } catch {
                        problem = "사진을 불러오지 못했습니다."
                    }
                }
            }
        }
    }

    /// "OO님이 입력 중…"
    private var typingLine: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let names = client.typingNames(in: channelId, now: ctx.date)
            if !names.isEmpty {
                HStack(spacing: 6) {
                    DATypingDots()
                    Text(typingText(names))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
    }

    private func typingText(_ names: [String]) -> AttributedString {
        let joined: String
        switch names.count {
        case 1: joined = "**\(names[0])**님이"
        case 2: joined = "**\(names[0])**님과 **\(names[1])**님이"
        case 3: joined = "**\(names[0])**님, **\(names[1])**님, **\(names[2])**님이"
        default: joined = "여러 명이"
        }
        return (try? AttributedString(markdown: joined + " 입력 중…")) ?? AttributedString(joined + " 입력 중…")
    }

    private func contextBar<Extra: View>(icon: String, text: String, @ViewBuilder extra: () -> Extra,
                                         onClose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.caption).foregroundStyle(DAStyle.accent)
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
            Spacer()
            extra()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("취소")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DAStyle.accent.opacity(0.08))
    }

    private func add(_ upload: DAUpload) {
        guard uploads.count < 10 else {
            problem = "한 번에 10개까지 보낼 수 있습니다."
            return
        }
        uploads.append(upload)
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Button { showPhotos = true } label: { Label("사진·동영상", systemImage: "photo.on.rectangle") }
                Button { showFiles = true } label: { Label("파일", systemImage: "folder") }
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("첨부")
            .disabled(uploading || editing != nil)

            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 32))
            }
            .disabled(!canSend)
            .accessibilityLabel(editing == nil ? "보내기" : "수정 저장")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var placeholder: String {
        if editing != nil { return "메시지 수정" }
        guard let channel else { return "메시지 보내기" }
        return (channel.kind == .dm ? "@" : "#") + channel.title + "에 메시지 보내기"
    }

    private func send() {
        guard canSend else { return }

        if let editing {
            let text = draft
            self.editing = nil
            draft = ""
            Task {
                do { try await client.edit(editing, to: text) } catch { problem = error.localizedDescription }
            }
            return
        }

        if let big = uploads.first(where: { $0.data.count > DAUpload.sizeLimit }) {
            problem = "\(big.filename)이(가) 10MB보다 큽니다 (\(big.sizeText)). 빼고 보내 주세요."
            return
        }
        let text = draft
        let files = uploads
        let reply = replyTo
        let ping = mentionReplied
        draft = ""
        uploads = []
        replyTo = nil
        if !files.isEmpty { uploading = true }
        Task {
            do {
                try await client.send(text, channel: channelId, files: files, replyTo: reply, mentionReplied: ping)
            } catch {
                draft = text
                uploads = files
                replyTo = reply
                problem = error.localizedDescription
            }
            uploading = false
        }
    }
}

/// 입력 중 점 세 개
private struct DATypingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.2)) { ctx in
            let phase = Int(ctx.date.timeIntervalSinceReferenceDate * 3) % 3
            HStack(spacing: 3) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 5, height: 5)
                        .opacity(i == phase ? 1 : 0.35)
                }
            }
        }
    }
}
