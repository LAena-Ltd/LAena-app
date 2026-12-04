import SwiftUI

/// 메시지 한 줄에서 할 수 있는 동작 (채팅 화면이 채워 줌)
struct DAMessageActions {
    let myId: String?
    let openProfile: (DAUser) -> Void
    let reply: (DAMessage) -> Void
    let edit: (DAMessage) -> Void
    let delete: (DAMessage) -> Void
    let react: (DAEmoji, DAMessage) -> Void
    let pickReaction: (DAMessage) -> Void
    let openImage: (DAViewerItem) -> Void
    let jumpTo: (String) -> Void
}

/// 길게 눌렀을 때 바로 고를 수 있는 반응
private let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🔥"]

struct DAMessageRow: View {
    @Environment(DiscordAltClient.self) private var client
    let message: DAMessage
    let compact: Bool
    let highlighted: Bool
    let actions: DAMessageActions

    private var pending: Bool { message.nonce?.stringValue == message.id }
    private var mine: Bool { message.author?.id != nil && message.author?.id == actions.myId }
    private var mentionsMe: Bool {
        guard let my = actions.myId else { return false }
        return message.mentions?.contains { $0.id == my } == true || message.mentionEveryone == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if message.isReply {
                replyHeader
            }
            HStack(alignment: .top, spacing: 12) {
                if compact {
                    Color.clear.frame(width: 40, height: 1)
                } else {
                    Button { if let a = message.author { actions.openProfile(a) } } label: {
                        DAAvatar(user: message.author, size: 40)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 4) {
                    if !compact { nameLine }
                    content
                }
                .opacity(pending ? 0.5 : 1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, compact ? 2 : 12)
        .padding(.bottom, 2)
        .background {
            if highlighted {
                DAStyle.accent.opacity(0.12)
            } else if mentionsMe {
                Color.yellow.opacity(0.08)
                    .overlay(alignment: .leading) { Color.yellow.opacity(0.7).frame(width: 3) }
            }
        }
        .contentShape(Rectangle())
        .contextMenu { if !pending { menu } }
    }

    // MARK: 이름 줄

    private var nameLine: some View {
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

    // MARK: 답장 머리

    private var replyHeader: some View {
        Button {
            if let id = message.referencedMessage?.id ?? message.messageReference?.messageId { actions.jumpTo(id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.up.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 40, alignment: .trailing)
                if let ref = message.referencedMessage {
                    DAAvatar(user: ref.author, size: 16)
                    Text(ref.author?.displayName ?? "알 수 없음")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(replySummary(ref))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("원래 메시지가 삭제되었습니다.")
                        .font(.caption.italic())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func replySummary(_ ref: DAReplyPreview) -> String {
        let text = DAMarkup.plain(ref.content ?? "").replacingOccurrences(of: "\n", with: " ")
        if !text.isEmpty { return text }
        if let n = ref.attachments?.count, n > 0 { return "첨부 파일 \(n)개" }
        return "메시지"
    }

    // MARK: 본문

    @ViewBuilder
    private var content: some View {
        if let text = message.content, !text.isEmpty {
            DAMessageText(text: text, message: message)
        }

        ForEach(message.attachments ?? []) { att in
            DAAttachmentView(attachment: att, openImage: actions.openImage)
        }
        ForEach(Array((message.embeds ?? []).enumerated()), id: \.offset) { _, embed in
            DAEmbedView(embed: embed, openImage: actions.openImage)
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

        if let reactions = message.reactions, !reactions.isEmpty {
            reactionRow(reactions)
        }
    }

    private func reactionRow(_ reactions: [DAReaction]) -> some View {
        DAFlowLayout(spacing: 6) {
            ForEach(reactions, id: \.emoji.key) { r in
                Button {
                    actions.react(r.emoji, message)
                } label: {
                    HStack(spacing: 4) {
                        DAEmojiView(emoji: r.emoji, size: 18)
                        Text("\(r.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(r.me ? DAStyle.accent : .secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(r.me ? DAStyle.accent.opacity(0.15) : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(r.me ? DAStyle.accent.opacity(0.7) : .clear, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
            }
            Button {
                actions.pickReaction(message)
            } label: {
                Image(systemName: "face.smiling.inverse")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("반응 추가")
        }
        .padding(.top, 2)
    }

    // MARK: 길게 누르기 메뉴

    @ViewBuilder
    private var menu: some View {
        ControlGroup {
            ForEach(quickReactions, id: \.self) { e in
                Button(e) { actions.react(DAEmoji(name: e), message) }
            }
        }
        .controlGroupStyle(.compactMenu)

        Button { actions.pickReaction(message) } label: { Label("반응 추가", systemImage: "face.smiling") }
        Button { actions.reply(message) } label: { Label("답장", systemImage: "arrowshape.turn.up.left") }
        if let text = message.content, !text.isEmpty {
            Button { UIPasteboard.general.string = text } label: { Label("텍스트 복사", systemImage: "doc.on.doc") }
        }
        Button { UIPasteboard.general.string = message.id } label: { Label("메시지 ID 복사", systemImage: "number") }
        if let author = message.author {
            Button { actions.openProfile(author) } label: { Label("프로필 보기", systemImage: "person.crop.circle") }
        }
        if mine {
            Divider()
            if message.content?.isEmpty == false {
                Button { actions.edit(message) } label: { Label("수정", systemImage: "pencil") }
            }
            Button(role: .destructive) { actions.delete(message) } label: { Label("삭제", systemImage: "trash") }
        }
    }
}

// MARK: - 이모지 하나

/// 유니코드 이모지는 글자로, 커스텀 이모지는 이미지로
struct DAEmojiView: View {
    let emoji: DAEmoji
    var size: CGFloat = 20

    var body: some View {
        if emoji.isCustom {
            DARemoteImage(url: emoji.imageURL(size: Int(size * 3)), contentMode: .fit) {
                Text(":\(emoji.name ?? "")").font(.system(size: size * 0.5)).foregroundStyle(.secondary)
            }
            .frame(width: size, height: size)
        } else {
            Text(emoji.name ?? "")
                .font(.system(size: size * 0.85))
        }
    }
}

// MARK: - 첨부

struct DAAttachmentView: View {
    let attachment: DAAttachment
    let openImage: (DAViewerItem) -> Void

    var body: some View {
        let w = CGFloat(attachment.width ?? 400), h = CGFloat(attachment.height ?? 300)
        let scale = min(1, 360 / max(w, 1), 320 / max(h, 1))
        if attachment.isImage, let url = attachment.imageURL {
            Button {
                openImage(DAViewerItem(url: URL(string: attachment.url) ?? url, filename: attachment.filename))
            } label: {
                DARemoteImage(url: url, contentMode: .fit) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground))
                }
                .frame(width: w * scale, height: h * scale)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        } else if attachment.contentType?.hasPrefix("video/") == true, let url = URL(string: attachment.url) {
            DAVideoAttachment(url: url)
                .frame(width: w * scale, height: h * scale)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if let url = URL(string: attachment.url) {
            Link(destination: url) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill").font(.title2).foregroundStyle(DAStyle.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(attachment.filename).font(.subheadline.weight(.medium)).lineLimit(1)
                        if let size = attachment.size {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: 320, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

// MARK: - 링크 미리보기

struct DAEmbedView: View {
    let embed: DAEmbed
    let openImage: (DAViewerItem) -> Void

    var body: some View {
        let bar = embed.color.map { Color(rgb: $0) } ?? Color(.systemGray3)
        // GIF 링크(Tenor 등)는 mp4를 반복 재생
        if embed.type == "gifv", let url = embed.video?.displayURL {
            let w = CGFloat(embed.video?.width ?? 300), h = CGFloat(embed.video?.height ?? 200)
            let scale = min(1, 320 / max(w, 1), 280 / max(h, 1))
            DALoopingVideo(url: url)
                .frame(width: w * scale, height: h * scale)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if embed.title == nil, embed.description == nil, let media = embed.image ?? embed.thumbnail, let url = media.displayURL {
            // 이미지만 있는 미리보기는 이미지로만
            Button {
                openImage(DAViewerItem(url: URL(string: media.url ?? "") ?? url, filename: url.lastPathComponent))
            } label: {
                DARemoteImage(url: url, contentMode: .fit) { Color(.secondarySystemBackground) }
                    .frame(maxWidth: 360, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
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
                        Button {
                            openImage(DAViewerItem(url: url, filename: url.lastPathComponent))
                        } label: {
                            DARemoteImage(url: url, contentMode: .fit) { Color.clear }
                                .frame(maxWidth: 340, maxHeight: 260)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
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

// MARK: - 줄바꿈 배치

/// 공간이 모자라면 다음 줄로 넘기는 가로 배치 (반응 목록)
struct DAFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
