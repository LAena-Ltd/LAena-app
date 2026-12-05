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
                // 계정마다 열어 둔 탭·선택이 따로 (계정을 바꾸면 화면을 새로 만듦)
                DAMainView(accountID: client.accountID)
                    .id(client.accountID ?? "legacy")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 백그라운드에서 iOS가 연결을 끊으므로, 돌아오면 다시 붙음
            client.appActive = phase == .active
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
            DALoginView { session, user in client.login(session, user: user) }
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
    @State private var showAddAccount = false
    /// 사이드바를 바꾸면서 바로 열 채널
    @State private var pendingChannel: String?
    /// 열어 둔 채팅 탭 (채널 ID). 앱을 다시 켜도 유지, 계정마다 따로
    @AppStorage private var savedTabs: String
    @State private var tabs: [String] = []
    @State private var editingCustomStatus = false
    @State private var customStatusDraft = ""

    init(accountID: String?) {
        _savedTabs = AppStorage(wrappedValue: "", DAAccounts.key("discordAlt.openTabs", for: accountID))
    }

    /// 채팅만 보기 (서버·채널 목록과 LAena 탭 막대를 숨김)
    private var focused: Bool { columns == .detailOnly }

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
            VStack(spacing: 0) {
                if !tabs.isEmpty {
                    DAChatTabBar(tabs: tabs, selection: $channelId, onClose: close)
                }
                if let channelId {
                    DAChatView(channelId: channelId)
                        .id(channelId)
                } else {
                    ContentUnavailableView("채널이나 대화를 고르세요", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation { columns = focused ? .all : .detailOnly }
                    } label: {
                        Label(focused ? "목록 보기" : "채팅만 보기",
                              systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                }
            }
        }
        .tint(DAStyle.accent)
        .toolbarVisibility(focused ? .hidden : .automatic, for: .tabBar)
        .task { client.connect() }
        .onChange(of: client.requestedChannel) { _, _ in consumeRequest() }
        .onAppear {
            consumeRequest()
            if tabs.isEmpty {
                tabs = savedTabs.split(separator: ",").map(String.init)
                if channelId == nil { channelId = tabs.last }
            }
        }
        .onChange(of: sidebar) { _, _ in
            // 열린 채팅은 그대로 두고, 친구 탭에서 DM으로 넘어온 경우만 그 채팅을 엶
            if let pendingChannel { channelId = pendingChannel }
            pendingChannel = nil
        }
        .onChange(of: channelId) { _, id in
            if let id, !tabs.contains(id) { tabs.append(id) }
        }
        .onChange(of: tabs) { _, list in
            savedTabs = list.joined(separator: ",")
        }
        .background {
            // ⌘W: 지금 탭 닫기
            Button("탭 닫기") { if let channelId { close(channelId) } }
                .keyboardShortcut("w", modifiers: .command)
                .hidden()
        }
    }

    private func close(_ id: String) {
        guard let index = tabs.firstIndex(of: id) else { return }
        tabs.remove(at: index)
        if channelId == id {
            channelId = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
        }
    }

    private var sidebarList: some View {
        List(selection: $sidebar) {
            Section {
                Label("친구", systemImage: "person.2.fill").tag(DASidebarItem.friends)
                Label("메시지", systemImage: "bubble.left.fill")
                    .badge(client.directMessageMentions)
                    .tag(DASidebarItem.directMessages)
            }
            Section("서버") {
                ForEach(client.guilds) { guild in
                    let badge = client.guildBadge(guild.id)
                    HStack(spacing: 12) {
                        DAGuildIcon(guild: guild, size: 32)
                        Text(guild.displayName)
                            .fontWeight(badge.unread || badge.mentions > 0 ? .semibold : .regular)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        DAUnreadBadge(unread: badge.unread, mentions: badge.mentions)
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
                        Menu {
                            statusMenu
                        } label: {
                            HStack(spacing: 10) {
                                DAAvatar(user: me, size: 32, status: client.onlineStatus(of: me.id))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(me.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(client.myPresence.customStatus ?? DAStyle.statusText(client.myPresence.status))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("내 상태 바꾸기")
                        Spacer()
                        Menu {
                            accountMenu
                        } label: {
                            Image(systemName: "person.2.circle")
                                .font(.title3)
                        }
                        .accessibilityLabel("계정 바꾸기")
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
        .confirmationDialog(logoutTitle, isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("로그아웃", role: .destructive) { client.logout() }
        }
        .sheet(isPresented: $showAddAccount) {
            DALoginView { session, user in client.login(session, user: user) }
                .presentationSizing(.page)
        }
        .alert("사용자 지정 상태", isPresented: $editingCustomStatus) {
            TextField("무슨 일이 있나요?", text: $customStatusDraft)
            Button("저장") {
                client.setPresence(status: client.myPresence.status, customStatus: customStatusDraft)
            }
            Button("지우기", role: .destructive) {
                client.setPresence(status: client.myPresence.status, customStatus: nil)
            }
            Button("취소", role: .cancel) {}
        }
    }

    private var logoutTitle: String {
        let name = client.me?.displayName ?? "이"
        return client.accounts.count > 1
            ? "\(name) 계정에서 로그아웃할까요? 다른 계정으로 바뀌고, 저장한 다른 계정은 남습니다."
            : "\(name) 계정에서 로그아웃할까요?"
    }

    /// 저장한 계정 사이를 오감. 한 번에 한 계정만 접속하므로 바꾸면 그 계정으로 다시 연결
    @ViewBuilder
    private var accountMenu: some View {
        Section("계정 바꾸기") {
            ForEach(client.accounts) { account in
                Button {
                    client.switchAccount(to: account.id)
                } label: {
                    if account.id == client.accountID {
                        Label(account.user.displayName, systemImage: "checkmark")
                    } else {
                        Text(account.user.displayName)
                    }
                }
                .disabled(account.id == client.accountID)
            }
        }
        Section {
            Button {
                showAddAccount = true
            } label: {
                Label("계정 추가", systemImage: "person.badge.plus")
            }
        }
    }

    @ViewBuilder
    private var statusMenu: some View {
        let options: [(String, String, String)] = [
            ("online", "온라인", "circle.fill"),
            ("idle", "자리 비움", "moon.fill"),
            ("dnd", "방해 금지", "minus.circle.fill"),
            ("invisible", "오프라인 표시", "circle.dashed"),
        ]
        Section("상태") {
            ForEach(options, id: \.0) { option in
                Button {
                    client.setPresence(status: option.0, customStatus: client.myPresence.customStatus)
                } label: {
                    if client.myPresence.status == option.0 {
                        Label(option.1, systemImage: "checkmark")
                    } else {
                        Label(option.1, systemImage: option.2)
                    }
                }
            }
        }
        Section {
            Button {
                customStatusDraft = client.myPresence.customStatus ?? ""
                editingCustomStatus = true
            } label: {
                Label(client.myPresence.customStatus == nil ? "사용자 지정 상태 설정" : "사용자 지정 상태 바꾸기",
                      systemImage: "face.smiling")
            }
        }
    }

    /// 알림을 눌렀을 때 그 채팅으로 이동
    private func consumeRequest() {
        guard let id = client.requestedChannel else { return }
        client.requestedChannel = nil
        let target: DASidebarItem = client.channel(id)?.guildId.map { .guild($0) } ?? .directMessages
        if sidebar == target {
            channelId = id
        } else {
            pendingChannel = id
            sidebar = target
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
                        Text(ch.title)
                            .fontWeight(client.isUnread(ch) ? .semibold : .regular)
                            .lineLimit(1)
                        if ch.kind == .dm, let user = ch.recipients?.first, let act = client.activity(of: user.id) {
                            Text(act).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    DAUnreadBadge(unread: client.isUnread(ch), mentions: client.mentionCount(ch.id))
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
                        let unread = client.isUnread(ch)
                        HStack {
                            Label(ch.name ?? "", systemImage: ch.symbol)
                                .fontWeight(unread ? .semibold : .regular)
                                .foregroundStyle(ch.isTextLike && (unread || !client.isMuted(ch)) ? .primary : .secondary)
                            Spacer(minLength: 0)
                            DAUnreadBadge(unread: false, mentions: client.mentionCount(ch.id))
                        }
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

// MARK: - 채팅 탭 막대

/// 열어 둔 채팅을 브라우저 탭처럼 보여 줌. 눌러서 이동, ✕로 닫기
private struct DAChatTabBar: View {
    @Environment(DiscordAltClient.self) private var client
    let tabs: [String]
    @Binding var selection: String?
    let onClose: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabs, id: \.self) { id in
                        tab(id)
                            .id(id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .onChange(of: selection) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tab(_ id: String) -> some View {
        let selected = selection == id
        let channel = client.channel(id)
        return HStack(spacing: 6) {
            Button {
                selection = id
            } label: {
                HStack(spacing: 6) {
                    icon(channel)
                    Text(title(channel))
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                    if !selected, let channel {
                        DAUnreadBadge(unread: client.isUnread(channel), mentions: client.mentionCount(id))
                    }
                }
                .frame(maxWidth: 200, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation { onClose(id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title(channel)) 탭 닫기")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? DAStyle.accent.opacity(0.18) : Color(.secondarySystemBackground))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? DAStyle.accent.opacity(0.6) : .clear, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func icon(_ channel: DAChannel?) -> some View {
        if let channel, channel.kind == .dm, let user = channel.recipients?.first {
            DAAvatar(user: user, size: 20)
        } else if let channel, let gid = channel.guildId, let guild = client.guild(gid) {
            DAGuildIcon(guild: guild, size: 20)
        } else {
            Image(systemName: channel?.symbol ?? "bubble.left")
                .font(.caption)
                .frame(width: 20, height: 20)
        }
    }

    private func title(_ channel: DAChannel?) -> String {
        guard let channel else { return "불러오는 중…" }
        switch channel.kind {
        case .dm, .groupDM: return channel.title
        default: return "#" + channel.title
        }
    }
}
