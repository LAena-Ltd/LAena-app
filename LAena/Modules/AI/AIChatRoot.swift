import SwiftUI

struct AIChatRoot: View {
    @Environment(AIChatStore.self) private var store
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: UUID?
    @State private var editor: AIProfile?
    @State private var roomEditor: AIRoom?
    @State private var removing: AIRoom?
    @State private var settings = false
    @State private var stories = false
    @State private var characters = false
    @State private var managing = false
    @State private var query = ""
    @State private var column: NavigationSplitViewColumn = .sidebar
    @AppStorage("ai.lastRoom") private var lastRoom = ""

    private var rooms: [AIRoom] {
        store.rooms.filter { room in
            query.isEmpty || store.title(room).localizedCaseInsensitiveContains(query)
                || store.members(room).contains { $0.name.localizedCaseInsensitiveContains(query) }
                || room.messages.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            sidebar
                .navigationSplitViewColumnWidth(min: 300, ideal: 350, max: 440)
                .navigationTitle("AI 채팅")
                .searchable(text: $query, prompt: "채팅방, 친구, 메시지 검색")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("AI 설정", systemImage: "gearshape") { settings = true }
                        Button("새 채팅", systemImage: "square.and.pencil") { roomEditor = AIRoom(members: []) }
                    }
                }
        } detail: {
            if let selection, let room = store.room(selection) {
                AIConversation(room: room, editProfile: { editor = $0 }, editRoom: { roomEditor = $0 },
                               settings: { settings = true })
                    .id(selection)
            } else {
                ContentUnavailableView {
                    Label("누구와 이야기할까요?", systemImage: "bubble.left.and.text.bubble.right")
                } description: {
                    Text("AI 친구를 직접 만들거나 여러 명을 한 방에 초대하세요.")
                } actions: {
                    Button("AI 만들기") { editor = AIProfile() }.buttonStyle(.bordered)
                    Button("새 채팅") { roomEditor = AIRoom(members: []) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(LAenaModule.ai.color)
        .onAppear {
            if selection == nil, sizeClass == .regular {
                selection = store.rooms.first { $0.id.uuidString == lastRoom }?.id ?? store.rooms.first?.id
            }
        }
        .onChange(of: selection) { _, id in if let id { lastRoom = id.uuidString } }
        .sheet(isPresented: $stories) { AIStoryBrowser(open: open) }
        .onChange(of: store.rooms.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil; column = .sidebar }
        }
        .sheet(isPresented: $managing) { AIBuiltInManager() }
        .sheet(isPresented: $characters) { AICharacterLibrary(open: open) }
        .sheet(item: $editor) { person in
            AIProfileEditor(value: person, startChat: { id, romance in openDirect(id, romance: romance) })
        }
        .sheet(item: $roomEditor) { room in AIRoomEditor(value: room, saved: open) }
        .sheet(isPresented: $settings) { NavigationStack { AISettings(modal: true) } }
        .alert("채팅방 삭제", isPresented: .constant(removing != nil), presenting: removing) { room in
            Button("취소", role: .cancel) { removing = nil }
            Button("삭제", role: .destructive) {
                store.removeRoom(room.id)
                if selection == room.id { selection = nil }
                removing = nil
            }
        } message: { room in Text("‘\(store.title(room))’의 대화와 사진이 이 기기에서 삭제돼요.") }
        .alert("AI 채팅", isPresented: .constant(store.alert != nil)) {
            Button("확인") { store.alert = nil }
        } message: { Text(store.alert ?? "") }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            if query.isEmpty {
                Section {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            Button { editor = AIProfile() } label: {
                                VStack(spacing: 7) {
                                    Image(systemName: "plus")
                                        .font(.title2.weight(.semibold))
                                        .frame(width: 52, height: 52)
                                        .background(LAenaModule.ai.color.opacity(0.12), in: Circle())
                                        .foregroundStyle(LAenaModule.ai.color)
                                    Text("AI 만들기").font(.caption.weight(.medium))
                                }
                            }
                            ForEach(store.profiles) { p in
                                Button { openDirect(p.id) } label: {
                                    VStack(spacing: 7) {
                                        AIAvatar(profile: p, size: 52)
                                        Text(p.name).font(.caption).lineLimit(1).frame(width: 56)
                                    }
                                }.contextMenu {
                                    Button("프로필 편집", systemImage: "pencil") { editor = p }
                                    Button("자유 대화", systemImage: "bubble.left") { openDirect(p.id) }
                                    Button(p.playMode.title, systemImage: p.playMode.symbol) { openDirect(p.id, romance: true) }
                                    Menu("새 방에서 시작", systemImage: "plus.bubble") {
                                        Button("자유 대화") { openDirect(p.id, fresh: true) }
                                        Button(p.playMode.title) { openDirect(p.id, romance: true, fresh: true) }
                                    }
                                }
                            }
                        }.padding(.vertical, 4)
                    }.scrollIndicators(.hidden).buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                    Button { stories = true } label: {
                        Label {
                            Text("로맨스와 역할극").font(.subheadline.weight(.semibold))
                        } icon: { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                    }
                    Button("애니 캐릭터", systemImage: "person.crop.rectangle.stack") { characters = true }
                        .font(.subheadline)
                    Button("기본 캐릭터 관리", systemImage: "switch.2") { managing = true }
                        .font(.subheadline)
                    Menu("AI 프로필 관리", systemImage: "person.2") {
                        Button("AI 만들기", systemImage: "plus") { editor = AIProfile() }
                        ForEach(store.profiles) { p in
                            Button("\(p.name)  \(p.mention)") { editor = p }
                        }
                    }
                    .font(.subheadline)
                    .disabled(store.profiles.isEmpty)
                } header: { Text("AI 친구 \(store.profiles.count)") }
                if !caption.hasDirectAPIKey {
                    Button("Google API 키 설정", systemImage: "key.fill") { settings = true }
                }
            }
            Section {
                ForEach(rooms) { room in
                    NavigationLink(value: room.id) {
                        AIRoomRow(room: room)
                    }
                    .contextMenu {
                        Button("참여자 초대 및 방 설정", systemImage: "person.badge.plus") { roomEditor = room }
                        Button("채팅방 삭제", systemImage: "trash", role: .destructive) { removing = room }
                    }
                    .swipeActions {
                        Button("삭제", systemImage: "trash", role: .destructive) { removing = room }
                    }
                }
                if rooms.isEmpty {
                    if query.isEmpty {
                        Button("새 채팅 시작", systemImage: "plus.bubble") { roomEditor = AIRoom(members: []) }
                    } else { ContentUnavailableView.search(text: query) }
                }
            } header: { Text("채팅방 \(rooms.count)") }
        }
        .listStyle(.sidebar)
    }

    private func open(_ id: UUID) {
        query = ""
        selection = id
        column = .detail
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
        if let message = room.messages.last { return message.preview }
        let members = store.members(room)
        if members.count == 1, let person = members.first {
            return person.bio.isEmpty ? person.mention : person.bio
        }
        return members.map(\.name).joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 11) {
            AIGroupAvatar(people: store.members(room), size: 46)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if room.romance != nil {
                        Image(systemName: store.playMode(room).symbol + ".fill").font(.caption2).foregroundStyle(.pink)
                    }
                    Text(store.title(room)).font(.headline).lineLimit(1)
                    if let person = store.members(room).first, room.members.count == 1,
                       store.profiles.contains(where: { $0.id != person.id && $0.name == person.name }) {
                        Text(person.mention).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if store.members(room).count > 1 {
                        Text("\(store.members(room).count + 1)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let last = room.messages.last {
                        Text(last.date, format: .dateTime.hour().minute())
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let name = store.typing[room.id] {
                    Text("\(name) 작성 중…").font(.subheadline)
                } else if store.failures[room.id] != nil {
                    Label("답장 실패", systemImage: "exclamationmark.circle").font(.subheadline)
                } else {
                    Text(preview)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.vertical, 6)
    }
}
