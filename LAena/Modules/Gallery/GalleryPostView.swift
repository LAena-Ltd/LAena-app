import SwiftUI

/// 그림 한 장: 크게 보기 · 좋아요 · 태그 · Mac에 설명 부탁하기
struct GalleryPostView: View {
    let post: GalleryPost

    @Environment(GalleryStore.self) private var store
    @Environment(GalleryTaste.self) private var taste
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    @State private var viewer: DAViewerItem?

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
        .navigationTitle("\(post.source.title) #\(post.postID)")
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
                ShareLink(item: post.pageURL)
            }
        }
        .fullScreenCover(item: $viewer) { item in
            DAImageViewer(item: item)
        }
    }

    // MARK: 그림

    private var picture: some View {
        ZStack {
            Color.black.opacity(0.04)
            GalleryRemoteImage(url: post.previewURL, contentMode: .fit)
                .blur(radius: 6)
            GalleryRemoteImage(url: post.sampleURL, contentMode: .fit)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            viewer = DAViewerItem(url: post.fileURL, filename: post.fileName)
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("크게 보기")
    }

    // MARK: 정보

    private var details: some View {
        VStack(alignment: .leading, spacing: 24) {
            summary
            actions
            GalleryCommentSection(post: post)
            tags
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        HStack(spacing: 10) {
            if post.rating != .safe { GalleryRatingBadge(rating: post.rating) }
            Label("\(post.score)", systemImage: "arrow.up")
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

/// Mac이 만든 설명 + 페르소나 코멘트
private struct GalleryCommentSection: View {
    let post: GalleryPost
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(TigerHostBrowser.self) private var tiger

    @State private var result: PersonaResult?
    @State private var working = false
    @State private var problem: String?
    @State private var started: Date?

    var body: some View {
        @Bindable var caption = caption

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AI 코멘트", systemImage: "text.viewfinder")
                    .font(.headline)
                Spacer()
                if !caption.personas.isEmpty {
                    Picker("페르소나", selection: $caption.personaID) {
                        ForEach(caption.personas) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .disabled(working)
                }
            }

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
                content(mac: name)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassBackground(in: RoundedRectangle(cornerRadius: LAenaTheme.tileCorner, style: .continuous))
        .task(id: "\(post.id)|\(caption.personaID)|\(caption.baseURL?.absoluteString ?? "")") {
            // Mac에 이미 만든 코멘트가 있으면 모델을 켜지 않고 바로 보여 줌
            result = nil
            problem = nil
            result = try? await caption.comment(for: post, onlySaved: true)
        }
    }

    @ViewBuilder
    private func content(mac: String) -> some View {
        if let result {
            VStack(alignment: .leading, spacing: 8) {
                Text(result.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(footnote(result))
                    .font(.caption)
                    .foregroundStyle(result.refused ? .orange : .secondary)
                if !result.refused {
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
            }
        } else if working {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(mac)이(가) 그림을 보는 중…")
                    if let started {
                        Text("모델이 꺼져 있었으면 20초쯤 걸려요 · \(started, style: .timer)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .font(.subheadline)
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
                    Label("코멘트 받기", systemImage: "sparkles")
                }
                .laenaGlassButton(prominent: true)
                .tint(LAenaModule.gallery.color)
                Text("\(mac)의 로컬 모델이 그림을 영어로 설명하고, 안전 등급은 Gemini · 그 외는 Grok이 페르소나 말투로 다듬습니다. AI에는 그림이 아니라 설명 글만 갑니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func ask() async {
        working = true
        started = .now
        problem = nil
        defer { working = false }
        do {
            result = try await caption.comment(for: post)
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            problem = error.localizedDescription
        }
    }

    private func footnote(_ result: PersonaResult) -> String {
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
