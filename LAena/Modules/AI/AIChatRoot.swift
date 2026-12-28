import SwiftUI

struct AIChatRoot: View {
    @Environment(AIChatStore.self) private var store
    @Environment(LAenaRouter.self) private var router
    @AppStorage("ai.username") private var username = ""
    @AppStorage("ai.chatAppearance") private var theme: LAenaAppearance = .system
    @Environment(\.colorScheme) private var parentScheme
    @State private var collapsed = false
    @Environment(GalleryCaptionClient.self) private var caption
    private enum Filter: String, CaseIterable {
        case all = "전체", direct = "1:1", group = "단체", role = "역할극"
    }
    @State private var filter: Filter = .all
    @State private var friends = false
    @State private var showRoom = false
    @State private var selection: UUID?
    @State private var editor: AIProfile?
    @State private var roomEditor: AIRoom?
    @State private var removing: AIRoom?
    @State private var settings = false
    @State private var stories = false
    @State private var characters = false
    @State private var managing = false
    @State private var trashOpen = false
    @State private var recentDeletion: UUID?
    @State private var memory = false
    @State private var query = ""
    @AppStorage("ai.lastRoom") private var lastRoom = ""

    private var rooms: [AIRoom] {
        store.rooms.filter { room in
            switch filter {
            case .direct where room.isGroup: return false
            case .group where !room.isGroup: return false
            case .role where room.romance == nil: return false
            default: break
            }
            return query.isEmpty || store.title(room).localizedCaseInsensitiveContains(query)
                || store.members(room).contains { $0.name.localizedCaseInsensitiveContains(query) || $0.mention.localizedCaseInsensitiveContains(query) }
                || room.messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 736
            HStack(spacing: 0) {
                if wide ? (!collapsed || selection == nil) : !showRoom {
                    sidebar.frame(width: wide ? min(322, max(265, geometry.size.width * 0.255)) : nil)
                    if wide { Divider() }
                }
                if wide || showRoom {
                    if let selection, let room = store.room(selection) {
                        AIConversation(room: room, editProfile: { editor = $0 }, editRoom: { roomEditor = $0 }, restored: { open(selection) }, open: open,
                                       settings: { settings = true }, compact: !wide, collapsed: collapsed, back: {
                            if wide { collapsed.toggle() } else { showRoom = false }
                        }).id(selection)
                    } else {
                        ContentUnavailableView {
                            Label("누구와 이야기할까요?", systemImage: "bubble.left.and.text.bubble.right.fill")
                        } actions: {
                            Button("AI 만들기") { editor = AIProfile() }.buttonStyle(.bordered)
                            Button("새 채팅") { roomEditor = AIRoom(members: []) }.buttonStyle(.borderedProminent)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(AIChatStyle.canvas.ignoresSafeArea())
            .onAppear {
                if selection == nil {
                    selection = store.rooms.first { $0.id.uuidString == lastRoom }?.id ?? store.rooms.first?.id
                    if let selection { collapsed = store.room(selection)?.usesStoryTime == true }
                }
            }
        }
        .tint(AIChatStyle.accent)
        .environment(\.colorScheme, theme.colorScheme ?? parentScheme)
        .onChange(of: selection) { _, id in if let id { lastRoom = id.uuidString } }
        .onChange(of: store.trash.count) { before, after in
            recentDeletion = after > before ? store.trash.first?.id : nil
        }
        .task(id: recentDeletion) {
            guard let current = recentDeletion else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if recentDeletion == current { recentDeletion = nil }
        }
        .sheet(isPresented: $stories) { AIStoryBrowser(open: open) }
        .onChange(of: store.rooms.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil; showRoom = false }
        }
        .sheet(isPresented: $memory) {
            NavigationStack { AIMemoryHome(modal: true) }
        }
        .sheet(isPresented: $managing) { AIBuiltInManager() }
        .sheet(isPresented: $trashOpen) { NavigationStack { AITrashView(modal: true) } }
        .sheet(isPresented: $characters) { AICharacterLibrary(open: open) }
        .sheet(item: $editor) { person in
            AIProfileEditor(value: person, startChat: { id, romance in openDirect(id, romance: romance) })
        }
        .sheet(item: $roomEditor) { room in AIRoomEditor(value: room, saved: open) }
        .sheet(isPresented: $settings) { NavigationStack { AISettings(modal: true) } }
        .alert("채팅방을 휴지통으로 옮길까요?", isPresented: .constant(removing != nil), presenting: removing) { room in
            Button("취소", role: .cancel) { removing = nil }
            Button("휴지통으로 이동", role: .destructive) {
                store.removeRoom(room.id)
                if selection == room.id { selection = nil }
                removing = nil
            }
        } message: { room in Text("‘\(store.title(room))’의 대화, 사진, 저장본과 이 방에서 생긴 기억을 보관해요. 휴지통에서 다시 복구할 수 있어요.") }
        .alert("AI 채팅", isPresented: .constant(store.alert != nil)) {
            Button("확인") { store.alert = nil }
        } message: { Text(store.alert ?? "") }
    }

    private var appMenu: some View {
        Menu {
            Button("LAena 홈", systemImage: "house") { router.tab = .home }
            ForEach(LAenaModule.all.filter { $0.tab != .ai }) { module in
                Button(module.name, systemImage: module.symbol) { router.open(module) }
            }
            Button("LAena 설정", systemImage: "gearshape") { router.tab = .settings }
            Section {
                Picker("AI 화면", selection: $theme) {
                    Text("앱 설정 따름").tag(LAenaAppearance.system)
                    Text("다크").tag(LAenaAppearance.dark)
                    Text("라이트").tag(LAenaAppearance.light)
                }
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "square.grid.2x2.fill").foregroundStyle(AIChatStyle.accent)
                Text("LAena AI").font(.system(.headline, design: .rounded, weight: .bold)).foregroundStyle(.primary)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("LAena 앱 전환 및 화면 모드")
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                appMenu
                Spacer()
                AIIconButton("휴지통 및 복구", store.trash.isEmpty ? "trash" : "trash.fill") { trashOpen = true }
                Menu {
                    Button("새 채팅", systemImage: "square.and.pencil") { roomEditor = AIRoom(members: []) }
                    Button("AI 만들기", systemImage: "person.badge.plus") { editor = AIProfile() }
                } label: {
                    Image(systemName: "square.and.pencil").font(.title3).foregroundStyle(.primary)
                        .frame(width: 40, height: 44)
                }.accessibilityLabel("새 채팅 또는 AI 만들기")
            }.padding(.leading, 17).padding(.trailing, 8).frame(height: 60)
            Divider()
            if let recentDeletion, let entry = store.trash.first(where: { $0.id == recentDeletion }) {
                HStack(spacing: 8) {
                    Text("‘\(entry.name)’ 휴지통으로 이동").lineLimit(2)
                    Spacer(minLength: 0)
                    Button("실행 취소") {
                        do { try store.restoreTrash(entry.id) }
                        catch { store.alert = error.localizedDescription }
                    }.fontWeight(.semibold).fixedSize().frame(minHeight: 44)
                }.font(.subheadline).padding(.horizontal, 13)
                    .background(AIChatStyle.accent.opacity(0.10))
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(friends ? "이름 또는 계정 검색" : "친구나 메시지 찾기", text: $query)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button("검색 초기화", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
                }
            }.font(.subheadline).padding(.horizontal, 12).frame(minHeight: 38)
                .background(AIChatStyle.line, in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 12).padding(.top, 13)
            HStack(spacing: 0) {
                shortcut(friends ? "채팅" : "친구", friends ? "bubble.left.and.bubble.right.fill" : "person.2.fill") {
                    friends.toggle(); query = ""
                }
                shortcut("캐릭터", "rectangle.stack.person.crop.fill") { characters = true }
                shortcut("스토리", "heart.fill") { stories = true }
                shortcut("기억", "brain.head.profile") { memory = true }
            }.padding(.horizontal, 7).padding(.vertical, 10)
            Divider().padding(.horizontal, 13)
            HStack(spacing: 6) {
                if friends {
                    Button { friends = false; query = "" } label: {
                        Label("친구", systemImage: "chevron.left")
                    }.buttonStyle(.plain)
                } else {
                    Menu {
                        Picker("채팅 필터", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(filter == .all ? "전체 대화" : "\(filter.rawValue) 대화")
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                    }.buttonStyle(.plain)
                }
                Text("\(friends ? store.profiles.count : rooms.count)").font(.caption.monospacedDigit())
                Spacer()
                AIIconButton(friends ? "AI 만들기" : "새 채팅", "plus") {
                    if friends { editor = AIProfile() } else { roomEditor = AIRoom(members: []) }
                }
            }.font(.subheadline.bold()).foregroundStyle(.secondary)
                .padding(.leading, 17).padding(.trailing, 6).padding(.top, 3)
            List {
                if friends { friendList } else { roomList }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            HStack(spacing: 4) {
                Button { settings = true } label: {
                    HStack(spacing: 9) {
                        AIMyAvatar(size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(username.isEmpty ? "나" : username).font(.subheadline.bold()).lineLimit(1)
                            Text(caption.hasDirectAPIKey ? "내 프로필" : "API 키 설정").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(.plain)
                Spacer(minLength: 2)
                AIIconButton("기본 캐릭터 관리", "slider.horizontal.3") { managing = true }
                AIIconButton("AI 설정", "gearshape.fill") { settings = true }
            }.padding(.leading, 15).padding(.trailing, 9).padding(.vertical, 10)
                .background(AIChatStyle.bottom.ignoresSafeArea(edges: .bottom))
        }.frame(maxWidth: .infinity).background(AIChatStyle.sidebar.ignoresSafeArea())
    }

    private func shortcut(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(height: 21)
                Text(name).font(.caption.weight(.medium)).lineLimit(1)
            }.foregroundStyle(Color.primary.opacity(0.78)).frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var friendList: some View {
        let matches = store.profiles.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.mention.localizedCaseInsensitiveContains(query)
        }
        ForEach(matches) { p in
            HStack(spacing: 10) {
                Button { openDirect(p.id) } label: {
                    HStack(spacing: 11) {
                        AIAvatar(profile: p, size: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.name).font(.headline).lineLimit(1)
                            Text(p.mention).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                AIIconButton("프로필 편집", "pencil") { editor = p }
            }.contextMenu {
                Button("프로필 편집", systemImage: "pencil") { editor = p }
                Button("자유 대화", systemImage: "bubble.left") { openDirect(p.id) }
                Button(p.playMode.title, systemImage: p.playMode.symbol) { openDirect(p.id, romance: true) }
                Menu("새 방에서 시작", systemImage: "plus.bubble") {
                    Button("자유 대화") { openDirect(p.id, fresh: true) }
                    Button(p.playMode.title) { openDirect(p.id, romance: true, fresh: true) }
                }
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        if matches.isEmpty { Text("친구가 없어요").foregroundStyle(.secondary).listRowBackground(Color.clear) }
    }

    @ViewBuilder private var roomList: some View {
        ForEach(rooms) { room in
            Button { open(room.id) } label: {
                AIRoomRow(room: room)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(selection == room.id ? AIChatStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .contextMenu {
                Button("참여자 초대 및 방 설정", systemImage: "person.badge.plus") { roomEditor = room }
                Button("채팅방 삭제", systemImage: "trash", role: .destructive) { removing = room }
            }
            .swipeActions {
                Button("삭제", systemImage: "trash", role: .destructive) { removing = room }
            }
            .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        if rooms.isEmpty {
            VStack(spacing: 12) {
                Text(query.isEmpty ? "아직 대화가 없어요" : "검색 결과가 없어요").font(.subheadline).foregroundStyle(.secondary)
                Button("새 채팅 시작") { roomEditor = AIRoom(members: []) }.buttonStyle(.bordered)
            }.frame(maxWidth: .infinity).padding(.top, 24)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    private func open(_ id: UUID) {
        if friends || !rooms.contains(where: { $0.id == id }) { query = ""; filter = .all }
        collapsed = store.room(id)?.usesStoryTime == true
        selection = id
        friends = false
        showRoom = true
    }

    private func openDirect(_ id: UUID, romance: Bool = false, fresh: Bool = false) {
        do { open(try store.freeChat(with: id, romance: romance, fresh: fresh)) }
        catch { store.alert = error.localizedDescription }
    }
}

private struct AIRoomRow: View {
    @Environment(AIChatStore.self) private var store
    let room: AIRoom

    private var preview: String {
        if room.messages.last?.outOfScene == true {
            return room.messages.last(where: { $0.outOfScene != true })?.preview ?? "현재 장면에서 다시 받기"
        }
        if let message = room.messages.last { return message.preview }
        let members = store.members(room)
        if members.count == 1, let person = members.first {
            return person.bio.isEmpty ? person.mention : person.bio
        }
        return members.map(\.name).joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 11) {
            AIGroupAvatar(people: store.members(room), size: 40)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if room.romance != nil {
                        Image(systemName: store.playMode(room).symbol + ".fill").font(.caption2).foregroundStyle(.pink)
                    }
                    Text(store.title(room)).font(.system(.subheadline, weight: .semibold)).lineLimit(1)
                    if let person = store.members(room).first, room.members.count == 1,
                       store.profiles.contains(where: { $0.id != person.id && $0.name == person.name }) {
                        Text(person.mention).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if room.isGroup {
                        Text("\(store.members(room).count + 1)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let last = room.messages.last {
                        Text(last.date, format: Calendar.current.isDateInToday(last.date) ? .dateTime.hour().minute() : .dateTime.month().day())
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let name = store.typing[room.id] {
                    Text("\(name) 작성 중…").font(.subheadline)
                } else if store.failures[room.id] != nil {
                    Label("답장 실패", systemImage: "exclamationmark.circle").font(.subheadline)
                } else {
                    if room.messages.last?.proactive == true {
                        Text("선톡").font(.caption.bold()).foregroundStyle(AIChatStyle.author)
                    }
                    Text(preview)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.vertical, 4)
    }
}
