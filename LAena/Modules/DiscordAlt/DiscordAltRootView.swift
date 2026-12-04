import SwiftUI

/// 디스코드 부계 탭의 최상위 화면
struct DiscordAltRootView: View {
    @Environment(DiscordAltClient.self) private var client
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if client.session == nil {
                DAWelcomeView()
            } else {
                DAMainView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 백그라운드에서 iOS가 연결을 끊으므로, 돌아오면 다시 붙음
            if phase == .active, client.session != nil { client.connect() }
        }
    }
}

// MARK: - 로그인 전

private struct DAWelcomeView: View {
    @Environment(DiscordAltClient.self) private var client
    @State private var showLogin = false

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(DAStyle.accent)
            VStack(spacing: 8) {
                Text("디스코드 부계정")
                    .font(.title.weight(.semibold))
                Text("공식 앱에는 본계정, 여기에는 부계정으로 동시에 로그인해 둡니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                showLogin = true
            } label: {
                Text("디스코드로 로그인")
                    .font(.headline)
                    .frame(maxWidth: 280, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .tint(DAStyle.accent)

            Text("비공식 클라이언트라 Discord 약관상 계정이 정지될 수 있습니다. 자동화나 대량 전송은 하지 마세요.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showLogin) {
            DALoginView { session in client.login(session) }
                .presentationSizing(.page)
        }
    }
}

// MARK: - 로그인 후

enum DASidebarItem: Hashable {
    case friends
    case directMessages
    case guild(String)
}

private struct DAMainView: View {
    @Environment(DiscordAltClient.self) private var client
    @State private var sidebar: DASidebarItem? = .friends
    @State private var channelId: String?
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var confirmLogout = false
    /// 사이드바를 바꾸면서 바로 열 채널
    @State private var pendingChannel: String?

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebarList
        } content: {
            switch sidebar {
            case .friends:
                DAFriendsView(openChannel: open)
            case .directMessages:
                DADirectMessagesView(selection: $channelId)
            case .guild(let id):
                DAGuildChannelsView(guildId: id, selection: $channelId)
            case nil:
                ContentUnavailableView("왼쪽에서 고르세요", systemImage: "sidebar.left")
            }
        } detail: {
            if let channelId {
                DAChatView(channelId: channelId)
                    .id(channelId)
            } else {
                ContentUnavailableView("채널이나 대화를 고르세요", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .tint(DAStyle.accent)
        .task { client.connect() }
        .onChange(of: sidebar) { _, _ in
            channelId = pendingChannel
            pendingChannel = nil
        }
    }

    private var sidebarList: some View {
        List(selection: $sidebar) {
            Section {
                Label("친구", systemImage: "person.2.fill").tag(DASidebarItem.friends)
                Label("메시지", systemImage: "bubble.left.fill").tag(DASidebarItem.directMessages)
            }
            Section("서버") {
                ForEach(client.guilds) { guild in
                    HStack(spacing: 12) {
                        DAGuildIcon(guild: guild, size: 32)
                        Text(guild.displayName).lineLimit(1)
                    }
                    .tag(DASidebarItem.guild(guild.id))
                }
            }
        }
        .navigationTitle(client.me?.displayName ?? "디스코드")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                DAStatusBar()
                if let me = client.me {
                    HStack(spacing: 10) {
                        DAAvatar(user: me, size: 32, status: client.status == .connected ? "online" : "offline")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(me.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(me.username).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button {
                            confirmLogout = true
                        } label: {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                        }
                        .accessibilityLabel("로그아웃")
                    }
                    .padding(12)
                }
            }
            .background(.bar)
        }
        .confirmationDialog("부계정에서 로그아웃할까요?", isPresented: $confirmLogout) {
            Button("로그아웃", role: .destructive) { client.logout() }
        }
    }

    /// 친구 탭에서 "메시지"를 누르면 DM으로 이동
    private func open(_ channel: DAChannel) {
        if sidebar == .directMessages {
            channelId = channel.id
        } else {
            pendingChannel = channel.id
            sidebar = .directMessages
        }
    }
}

// MARK: - DM 목록

private struct DADirectMessagesView: View {
    @Environment(DiscordAltClient.self) private var client
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(client.privateChannels) { ch in
                HStack(spacing: 12) {
                    if ch.kind == .dm, let user = ch.recipients?.first {
                        DAAvatar(user: user, size: 36, status: client.onlineStatus(of: user.id))
                    } else {
                        Image(systemName: "person.2.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(DAStyle.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ch.title).lineLimit(1)
                        if ch.kind == .dm, let user = ch.recipients?.first, let act = client.activity(of: user.id) {
                            Text(act).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .tag(ch.id)
            }
        }
        .overlay {
            if client.privateChannels.isEmpty {
                ContentUnavailableView("대화가 없습니다", systemImage: "bubble.left")
            }
        }
        .navigationTitle("메시지")
    }
}

// MARK: - 서버 채널 목록 (배너 포함)

private struct DAGuildChannelsView: View {
    @Environment(DiscordAltClient.self) private var client
    let guildId: String
    @Binding var selection: String?

    var body: some View {
        let guild = client.guild(guildId)
        List(selection: $selection) {
            if let guild {
                Section {
                    banner(guild)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(groups, id: \.category?.id) { group in
                Section(group.category?.name?.uppercased() ?? "") {
                    ForEach(group.channels) { ch in
                        Label(ch.name ?? "", systemImage: ch.symbol)
                            .foregroundStyle(ch.isTextLike ? .primary : .secondary)
                            .tag(ch.id)
                            .selectionDisabled(!ch.isTextLike)
                    }
                }
            }
        }
        .navigationTitle(guild?.displayName ?? "서버")
        .task(id: guildId) { await client.loadChannelsIfNeeded(guild: guildId) }
    }

    @ViewBuilder
    private func banner(_ guild: DAGuild) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            if let url = guild.bannerURL() {
                DARemoteImage(url: url) { DAStyle.accent.opacity(0.3) }
                    .frame(height: 140)
                    .frame(maxWidth: .infinity)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            } else {
                DAStyle.accent.opacity(0.18).frame(height: 84)
            }
            HStack(spacing: 10) {
                DAGuildIcon(guild: guild, size: 40)
                Text(guild.displayName)
                    .font(.headline)
                    .foregroundStyle(guild.bannerURL() != nil ? .white : .primary)
                    .lineLimit(1)
            }
            .padding(12)
        }
        .clipShape(shape)
        .padding(.vertical, 4)
    }

    private struct ChannelGroup {
        let category: DAChannel?
        let channels: [DAChannel]
    }

    /// 카테고리별로 묶고 position 순으로 정렬. 음성 채널은 텍스트 채널 뒤로 (공식 앱과 같음)
    private var groups: [ChannelGroup] {
        let all = client.channelsByGuild[guildId] ?? []
        let order: (DAChannel, DAChannel) -> Bool = { a, b in
            let av = [.voice, .stage].contains(a.kind), bv = [.voice, .stage].contains(b.kind)
            if av != bv { return !av }
            return (a.position ?? 0, a.id) < (b.position ?? 0, b.id)
        }
        let children = all.filter { $0.kind != .category && $0.kind != .thread }
        let categories = all.filter { $0.kind == .category }.sorted(by: order)
        var result = [ChannelGroup(category: nil, channels: children.filter { $0.parentId == nil }.sorted(by: order))]
        for cat in categories {
            result.append(ChannelGroup(category: cat, channels: children.filter { $0.parentId == cat.id }.sorted(by: order)))
        }
        return result.filter { !$0.channels.isEmpty }
    }
}
