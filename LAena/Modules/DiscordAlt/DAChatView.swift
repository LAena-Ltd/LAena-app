import SwiftUI
import PhotosUI

/// 채널·DM 채팅 화면
struct DAChatView: View {
    @Environment(DiscordAltClient.self) private var client
    let channelId: String

    @State private var draft = ""
    @State private var loading = false
    @State private var loadingOlder = false
    @State private var problem: String?
    @State private var profileUser: DAUser?
    @FocusState private var inputFocused: Bool
    @State private var uploads: [DAUpload] = []
    @State private var uploading = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false

    private var channel: DAChannel? { client.channel(channelId) }
    private var list: [DAMessage] { client.messages[channelId] ?? [] }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(Array(list.enumerated()), id: \.element.id) { index, message in
                    DAMessageRow(message: message,
                                 compact: isCompact(index),
                                 onTapAuthor: { profileUser = $0 })
                }
            }
            .padding(.bottom, 8)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { composer }
        .overlay {
            if loading && list.isEmpty { ProgressView() }
        }
        .navigationTitle(channel.map { $0.kind == .text || $0.kind == .announcement ? "# \($0.title)" : $0.title } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard list.isEmpty else { return }
            loading = true
            do { try await client.loadMessages(channel: channelId) } catch { problem = error.localizedDescription }
            loading = false
        }
        .sheet(item: $profileUser) { user in
            DAProfileView(user: user)
        }
        .alert("오류", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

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

    /// 같은 사람이 7분 안에 이어서 보낸 메시지는 이름·사진을 생략
    private func isCompact(_ index: Int) -> Bool {
        guard index > 0 else { return false }
        let prev = list[index - 1], cur = list[index]
        return prev.author?.id == cur.author?.id && cur.date.timeIntervalSince(prev.date) < 7 * 60
    }

    private var canSend: Bool {
        !uploading && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !uploads.isEmpty)
    }

    private var composer: some View {
        VStack(spacing: 0) {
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
            .disabled(uploading)

            TextField("\(channel.map { $0.kind == .dm ? "@" + $0.title : "#" + $0.title } ?? "")에 메시지 보내기",
                      text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
            }
            .disabled(!canSend)
            .accessibilityLabel("보내기")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func send() {
        guard canSend else { return }
        if let big = uploads.first(where: { $0.data.count > DAUpload.sizeLimit }) {
            problem = "\(big.filename)이(가) 10MB보다 큽니다 (\(big.sizeText)). 빼고 보내 주세요."
            return
        }
        let text = draft
        let files = uploads
        draft = ""
        uploads = []
        if !files.isEmpty { uploading = true }
        Task {
            do { try await client.send(text, channel: channelId, files: files) } catch {
                draft = text
                uploads = files
                problem = error.localizedDescription
            }
            uploading = false
        }
    }
}

// MARK: - 메시지 한 줄

private struct DAMessageRow: View {
    @Environment(DiscordAltClient.self) private var client
    let message: DAMessage
    let compact: Bool
    let onTapAuthor: (DAUser) -> Void

    private var pending: Bool { message.nonce?.stringValue == message.id }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if compact {
                Color.clear.frame(width: 40, height: 1)
            } else {
                Button { if let a = message.author { onTapAuthor(a) } } label: {
                    DAAvatar(user: message.author, size: 40)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                if !compact {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(message.author?.displayName ?? "알 수 없음")
                            .font(.subheadline.weight(.semibold))
                        if message.author?.bot == true {
                            Text("봇")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 4)
                                .background(DAStyle.accent, in: RoundedRectangle(cornerRadius: 3))
                                .foregroundStyle(.white)
                        }
                        Text(message.date, format: .dateTime.month().day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let text = message.content, !text.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(DAMarkup.render(text, message: message, client: client))
                            .font(.body)
                            .textSelection(.enabled)
                        if message.editedTimestamp != nil {
                            Text("(수정됨)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }

                ForEach(message.attachments ?? []) { att in
                    DAAttachmentView(attachment: att)
                }
                ForEach(Array((message.embeds ?? []).enumerated()), id: \.offset) { _, embed in
                    DAEmbedView(embed: embed)
                }
                ForEach(message.stickerItems ?? []) { sticker in
                    if let url = sticker.imageURL {
                        DARemoteImage(url: url, contentMode: .fit) { Color.clear }
                            .frame(width: 160, height: 160)
                    } else {
                        Label(sticker.name, systemImage: "face.smiling")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .opacity(pending ? 0.5 : 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, compact ? 2 : 12)
    }
}

private struct DAAttachmentView: View {
    let attachment: DAAttachment

    var body: some View {
        if attachment.isImage, let url = attachment.imageURL {
            let w = CGFloat(attachment.width ?? 400), h = CGFloat(attachment.height ?? 300)
            let scale = min(1, 360 / max(w, 1), 320 / max(h, 1))
            DARemoteImage(url: url, contentMode: .fit) {
                RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground))
            }
            .frame(width: w * scale, height: h * scale)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if let url = URL(string: attachment.url) {
            Link(destination: url) {
                Label(attachment.filename, systemImage: "doc")
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private struct DAEmbedView: View {
    let embed: DAEmbed

    var body: some View {
        let bar = embed.color.map { Color(rgb: $0) } ?? Color(.systemGray3)
        // 이미지만 있는 링크 미리보기(gifv/image)는 이미지로만 보여 줌
        if embed.title == nil, embed.description == nil, let media = embed.image ?? embed.thumbnail, let url = media.displayURL {
            DARemoteImage(url: url, contentMode: .fit) { Color(.secondarySystemBackground) }
                .frame(maxWidth: 360, maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if embed.title != nil || embed.description != nil {
            HStack(alignment: .top, spacing: 0) {
                bar.frame(width: 4)
                VStack(alignment: .leading, spacing: 6) {
                    if let name = embed.provider?.name ?? embed.author?.name {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                    }
                    if let title = embed.title {
                        if let s = embed.url, let url = URL(string: s) {
                            Link(title, destination: url).font(.subheadline.weight(.semibold))
                        } else {
                            Text(title).font(.subheadline.weight(.semibold))
                        }
                    }
                    if let d = embed.description {
                        Text(DAMarkup.plain(d)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let url = embed.image?.displayURL {
                        DARemoteImage(url: url, contentMode: .fit) { Color.clear }
                            .frame(maxWidth: 340, maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(10)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

// MARK: - 메시지 글자 변환

/// 멘션·채널·커스텀 이모지 표기를 읽을 수 있게 바꾸고, 기본 마크다운(굵게·기울임·코드·링크)을 적용
@MainActor
enum DAMarkup {
    static func render(_ text: String, message: DAMessage, client: DiscordAltClient) -> AttributedString {
        var s = text
        // <@id>, <@!id> → @이름
        s = replace(#"<@!?(\d+)>"#, in: s) { id in
            let user = message.mentions?.first { $0.id == id }
            return "**@\(user?.displayName ?? "알 수 없음")**"
        }
        // <#id> → #채널
        s = replace(#"<#(\d+)>"#, in: s) { id in "**#\(client.channel(id)?.name ?? "알 수 없음")**" }
        // <@&id> → @역할
        s = replace(#"<@&(\d+)>"#, in: s) { _ in "**@역할**" }
        s = plain(s)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(text)
    }

    /// 커스텀 이모지 <:이름:id> / <a:이름:id> → :이름:, 타임스탬프 <t:초:형식> → 날짜
    nonisolated static func plain(_ text: String) -> String {
        var s = replace(#"<a?:(\w+):\d+>"#, in: text) { ":\($0):" }
        s = replace(#"<t:(-?\d+)(?::\w)?>"#, in: s) { sec in
            guard let v = Double(sec) else { return sec }
            return Date(timeIntervalSince1970: v).formatted(date: .abbreviated, time: .shortened)
        }
        return s
    }

    /// 첫 번째 캡처 그룹을 받아 바꿀 글자를 돌려줌
    nonisolated private static func replace(_ pattern: String, in text: String, with transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            result += transform(ns.substring(with: m.range(at: 1)))
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
