import PhotosUI
import SwiftUI

/// 갤러리: booru 사이트 그림을 취향대로 추천·인기·최신 순으로 보고, Mac에 설명을 부탁합니다.
struct GalleryRootView: View {
    @Environment(GalleryStore.self) private var store
    @Environment(GalleryTaste.self) private var taste
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(TigerHostBrowser.self) private var tiger
    @Environment(GalleryMine.self) private var mine
    @Environment(LAenaRouter.self) private var router
    @AppStorage("gallery.blurSensitive") private var blurSensitive = false

    @State private var path = NavigationPath()
    @State private var picked: [PhotosPickerItem] = []

    @State private var showSettings = false
    @State private var showQueue = false
    @Environment(GalleryQueue.self) private var queue
    @State private var suggestions: [(name: String, count: Int)] = []

    private struct LoadKey: Hashable {
        let feed: GalleryFeed
        let source: GallerySource
        let rating: GalleryRatingFilter
        let period: GalleryPeriod
        let query: Int
    }

    private struct PostDestination: Hashable {
        let post: GalleryPost
        let fromArchive: Bool
    }

    var body: some View {
        @Bindable var store = store

        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    controls
                    notice
                    grid
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .refreshable { await store.reload() }
            .navigationTitle(LAenaModule.gallery.name)
            .navigationDestination(for: PostDestination.self) { destination in
                GalleryPostView(post: destination.post, fromArchive: destination.fromArchive)
            }
            .searchable(text: $store.searchText, prompt: searchPrompt)
            .searchSuggestions {
                ForEach(suggestions, id: \.name) { item in
                    Button {
                        complete(item.name)
                    } label: {
                        HStack {
                            Text(item.name)
                            Spacer()
                            Text(item.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            .onSubmit(of: .search) { store.submitSearch() }
            .onChange(of: store.searchText) { _, text in
                if text.isEmpty, !store.activeTags.isEmpty { store.submitSearch() }
            }
            .task(id: "\(store.source.rawValue)|\(store.searchText)") {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                let last = store.searchText.split(separator: " ").last.map(String.init) ?? ""
                suggestions = store.source == .joyreactor
                    ? await JoyReactorClient.suggestTags(prefix: last)
                    : await BooruClient.suggestTags(store.source, prefix: last)
            }
            .toolbar { toolbar }
            .sheet(isPresented: $showQueue) {
                GalleryQueueView()
                    .galleryLockCover()
            }
            .sheet(isPresented: $showSettings) {
                GallerySettingsView()
                    .galleryLockCover()
            }
        }
        .onChange(of: router.galleryOpen, initial: true) { _, post in
            // Tiger의 'Gallery에서 분석'으로 넘어온 사진을 바로 엶
            guard let post else { return }
            router.galleryOpen = nil
            store.feed = .mine
            path = NavigationPath()
            path.append(PostDestination(post: post, fromArchive: false))
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await mine.importPicked(items) }
        }
        .task(id: LoadKey(feed: store.feed, source: store.source, rating: store.rating,
                          period: store.period, query: store.queryVersion)) {
            await store.reload()
        }
        .task {
            tiger.start()
            await caption.locate(using: tiger)
        }
        .onChange(of: tiger.hosts) {
            if caption.baseURL == nil {
                Task { await caption.locate(using: tiger) }
            }
        }
    }

    // MARK: 위쪽

    @ViewBuilder
    private var controls: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 10) {
            Picker("목록", selection: $store.feed) {
                ForEach(GalleryFeed.allCases) { feed in
                    Label(feed.title, systemImage: feed.symbol).tag(feed)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 620)

            if store.feed == .mine {
                mineBar
            } else {
            HStack(spacing: 8) {
                Menu {
                    Picker("사이트", selection: $store.source) {
                        ForEach(GallerySource.sites) { source in
                            Text("\(source.title) — \(source.note)").tag(source)
                        }
                    }
                } label: {
                    Label(store.source.title, systemImage: "globe")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                }
                .accessibilityLabel("사이트: \(store.source.title)")

                Divider().frame(height: 20)

                ForEach(ContentRating.allCases, id: \.self) { rating in
                    GalleryRatingToggle(rating: rating, isOn: store.rating.allows(rating),
                                        disabled: store.source.safeOnly && rating != .safe) {
                        store.rating.toggle(rating)
                    }
                }

                Divider().frame(height: 20)

                Button {
                    showQueue = true
                } label: {
                    Label(queue.activeCount > 0 ? "대기열 \(queue.activeCount)" : "대기열",
                          systemImage: queue.activeCount > 0 ? "tray.full" : "tray")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(queue.activeCount > 0 ? .white : .primary)
                        .background(queue.activeCount > 0 ? LAenaModule.gallery.color : Color(.secondarySystemFill),
                                    in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("분석 대기열 \(queue.activeCount)개")
            }
            }
            if store.feed != .mine, store.source.safeOnly && !store.rating.allows(.safe) {
                Text("Konachan(konachan.net)은 Safe 그림만 있어요. Safe를 켜거나 yande.re를 고르세요.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                if store.feed == .popular && store.activeTags.isEmpty && store.source.hasPeriods {
                    Picker("기간", selection: $store.period) {
                        ForEach(GalleryPeriod.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                }
                if !store.activeTags.isEmpty {
                    ForEach(store.activeTags, id: \.self) { tag in
                        Text(tag)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(LAenaModule.gallery.color.opacity(0.18), in: Capsule())
                    }
                    Button("검색 지우기") {
                        store.searchText = ""
                        store.submitSearch()
                    }
                    .font(.subheadline)
                }
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var notice: some View {
        if store.feed == .forYou && store.recommendationFallback && store.activeTags.isEmpty {
            Label("아직 취향을 모릅니다. 마음에 드는 그림에 ♥를 누르면 그 태그로 추천을 만들어요. 지금은 이번 주 인기 그림이에요.",
                  systemImage: "sparkles")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassBackground(in: RoundedRectangle(cornerRadius: LAenaTheme.tileCorner, style: .continuous))
        }
    }

    private var searchPrompt: String {
        store.source == .joyreactor
            ? "태그 검색 (예: horo anime_ero · 띄어쓰기는 _)"
            : "태그 검색 (예: hatsune_miku blue_sky)"
    }

    // MARK: 그림 칸

    /// 내 사진 가져오기: 사진 앱에서 고르거나 Tiger(Mac 사진)로 가기
    private var mineBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PhotosPicker(selection: $picked, maxSelectionCount: 30, matching: .images) {
                    Label("사진 앱에서 가져오기", systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                        .background(LAenaModule.gallery.color, in: Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    router.tab = .tiger
                } label: {
                    Label("Tiger에서 가져오기", systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                if mine.importing > 0 {
                    ProgressView().controlSize(.small)
                    Text("\(mine.importing)장 가져오는 중")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = mine.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Text("Tiger에서는 Mac 사진을 연 뒤 위쪽 ✦ 버튼을 누르면 여기로 옵니다. 내 사진은 API 직접 분석(Gemini)으로 분석하고 대화해요.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var visiblePosts: [GalleryPost] {
        let list = switch store.feed {
        case .favorites: store.favoritePosts
        case .analyzed: store.analyzedPosts
        case .mine: mine.posts
        default: store.posts
        }
        return list.filter { !taste.isHidden($0) }
    }

    private var grid: some View {
        let posts = visiblePosts
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 6)], spacing: 6) {
            ForEach(posts) { post in
                NavigationLink(value: PostDestination(post: post, fromArchive: store.feed == .analyzed)) {
                    GalleryCell(post: post,
                                imageURL: archive.fileURL(for: post).map(GalleryImageCache.thumbnailURL) ?? post.previewURL,
                                liked: taste.isFavorite(post),
                                analyzed: archive.contains(post),
                                chatted: archive.hasChat(for: post),
                                queued: queue.isQueued(post),
                                blurred: blurSensitive && post.rating != .safe)
                }
                .buttonStyle(.plain)
                .contextMenu { menu(for: post) }
                .onAppear {
                    if post.id == posts.last?.id || post.id == posts.dropLast(8).last?.id {
                        Task { await store.loadMore() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for post: GalleryPost) -> some View {
        // 내 사진은 Mac이 받아 갈 수 없어서 늘 API 직접 분석
        let selection: GalleryCommentSelection = post.source == .mine
            ? .direct(caption.directPersona.id) : caption.selection
        if queue.activeJob(for: post, archiveKey: selection.archiveKey) != nil {
            Label("분석 대기열에 있음", systemImage: "tray.full")
        } else {
            Button {
                queue.add(post, selection: selection)
            } label: {
                Label("분석 대기열에 넣기 (\(selection.kind.title))",
                      systemImage: "tray.and.arrow.down")
            }
            .disabled(selection.kind == .direct && !caption.hasDirectAPIKey)
        }
        Button {
            taste.toggleFavorite(post)
        } label: {
            taste.isFavorite(post)
                ? Label("좋아요 취소", systemImage: "heart.slash")
                : Label("좋아요", systemImage: "heart")
        }
        if post.source == .mine {
            Button(role: .destructive) {
                mine.remove(post)
            } label: {
                Label("내 사진에서 지우기", systemImage: "trash")
            }
        } else {
            Button(role: .destructive) {
                taste.dislike(post)
            } label: {
                Label("별로예요 (숨기기)", systemImage: "hand.thumbsdown")
            }
            Link(destination: post.pageURL) {
                Label("\(post.source.title)에서 보기", systemImage: "safari")
            }
        }
        if archive.contains(post) {
            Button(role: .destructive) {
                archive.remove(post)
            } label: {
                Label("분석함에서 지우기", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = store.error {
            VStack(alignment: .leading, spacing: 10) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Button("다시 시도") { Task { await store.reload() } }
                    .laenaGlassButton()
            }
            .padding(.top, 20)
        } else if store.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        } else if visiblePosts.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: store.feed.symbol)
            } description: {
                Text(emptyDescription)
            }
            .padding(.top, 40)
        }
    }

    private var emptyTitle: String {
        switch store.feed {
        case .favorites: "좋아요한 그림이 없어요"
        case .analyzed: "분석한 그림이 없어요"
        case .mine: "가져온 사진이 없어요"
        default: "그림이 없어요"
        }
    }

    private var emptyDescription: String {
        switch store.feed {
        case .favorites: "그림을 길게 누르거나 열어서 ♥를 누르면 여기에 모입니다."
        case .analyzed: "그림을 열어 AI 코멘트를 받으면 그림과 코멘트가 이 iPad에 저장돼 여기에 모입니다. 인터넷 없이도 볼 수 있어요."
        case .mine: "위의 '사진 앱에서 가져오기'로 고르거나, Tiger에서 Mac 사진을 열고 ✦ 버튼을 누르세요. Gemini로 분석하고 이어서 대화할 수 있어요."
        default: "다른 태그나 사이트, 등급을 골라 보세요."
        }
    }

    // MARK: 도구 막대

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var store = store
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                blurSensitive.toggle()
            } label: {
                Label(blurSensitive ? "흐리게 끄기" : "Q·E 흐리게",
                      systemImage: blurSensitive ? "eye.slash" : "eye")
            }
            .accessibilityLabel(blurSensitive ? "수위 있는 그림 흐리게 끄기" : "수위 있는 그림 흐리게")

            Button {
                showSettings = true
            } label: {
                Label("설정", systemImage: "slider.horizontal.3")
            }
        }
    }

    private func complete(_ tag: String) {
        var words = store.searchText.split(separator: " ").map(String.init)
        if !words.isEmpty { words.removeLast() }
        words.append(tag)
        store.searchText = words.joined(separator: " ")
        store.submitSearch()
        suggestions = []
    }
}

// MARK: - 칸

private struct GalleryCell: View {
    let post: GalleryPost
    let imageURL: URL
    let liked: Bool
    let analyzed: Bool
    /// 이 그림을 두고 나눈 대화가 있음
    let chatted: Bool
    let queued: Bool
    let blurred: Bool

    var body: some View {
        Color.clear
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                GalleryRemoteImage(url: imageURL)
                    .blur(radius: blurred ? 22 : 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if queued {
                        Image(systemName: "clock")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    if analyzed {
                        Image(systemName: chatted ? "bubble.left.and.bubble.right.fill" : "text.viewfinder")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(LAenaModule.gallery.color, in: Circle())
                    }
                    if liked {
                        Image(systemName: "heart.fill")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.pink, in: Circle())
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if post.rating != .safe {
                    GalleryRatingBadge(rating: post.rating)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if post.isVideo {
                    Image(systemName: "play.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.55), in: Circle())
                        .padding(6)
                        .accessibilityLabel("움짤")
                }
            }
            .contentShape(Rectangle())
    }
}

/// 등급 하나 켜고 끄는 칩 (Safe 초록 · Questionable 주황 · Explicit 빨강)
private struct GalleryRatingToggle: View {
    let rating: ContentRating
    let isOn: Bool
    let disabled: Bool
    let action: () -> Void

    private var color: Color {
        switch rating {
        case .safe: .green
        case .questionable: .orange
        case .explicit: .red
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(rating.title)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(isOn ? .white : .primary)
            .background(isOn ? color : Color(.secondarySystemFill), in: Capsule())
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(rating.title) \(isOn ? "켜짐" : "꺼짐")")
    }
}

struct GalleryRatingBadge: View {
    let rating: ContentRating

    var body: some View {
        Text(rating.shortTitle)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(rating == .explicit ? Color.red : Color.orange, in: Capsule())
    }
}
