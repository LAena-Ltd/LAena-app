import SwiftUI

struct AIChatRoot: View {
    @Environment(AIChatStore.self) private var store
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
    @State private var memory = false
    @State private var query = ""
    @AppStorage("ai.lastRoom") private var lastRoom = ""

    private var rooms: [AIRoom] {
        store.rooms.filter { room in
            switch filter {
            case .direct where store.members(room).count != 1: return false
            case .group where store.members(room).count < 2: return false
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
            let wide = geometry.size.width >= 780
            HStack(spacing: 0) {
                if wide || !showRoom {
                    HStack(spacing: 0) {
                        rail
                        sidebar
                    }
                    .frame(width: wide ? min(422, max(346, geometry.size.width * 0.37)) : nil)
                    if wide { Divider() }
                }
                if wide || showRoom {
                    if let selection, let room = store.room(selection) {
                        AIConversation(room: room, editProfile: { editor = $0 }, editRoom: { roomEditor = $0 },
                                       settings: { settings = true }, compact: !wide, back: { showRoom = false })
                            .id(selection)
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
                }
            }
        }
        .tint(AIChatStyle.accent)
        .onChange(of: selection) { _, id in if let id { lastRoom = id.uuidString } }
        .sheet(isPresented: $stories) { AIStoryBrowser(open: open) }
        .onChange(of: store.rooms.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil; showRoom = false }
        }
        .sheet(isPresented: $memory) {
            NavigationStack { AIMemoryHome(modal: true) }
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
        } message: { room in Text("‘\(store.title(room))’의 대화, 사진, 이 방에서 생긴 자동 기억이 삭제돼요.") }
        .alert("AI 채팅", isPresented: .constant(store.alert != nil)) {
            Button("확인") { store.alert = nil }
        } message: { Text(store.alert ?? "") }
    }

    private var rail: some View {
        ScrollView {
            VStack(spacing: 10) {
                railButton("채팅", "bubble.left.and.bubble.right.fill", selected: !friends) {
                    friends = false; query = ""; filter = .all
                }
                railButton("친구", "person.2.fill", selected: friends) {
                    friends = true; query = ""
                }
                Capsule().fill(.white.opacity(0.14)).frame(width: 28, height: 1).padding(.vertical, 4)
                railButton("스토리", "heart.fill", color: .pink) { stories = true }
                railButton("캐릭터", "rectangle.stack.person.crop.fill", color: .cyan) { characters = true }
                railButton("기억", "brain.head.profile", color: Color(red: 0.77, green: 0.7, blue: 1)) { memory = true }
                railButton("만들기", "plus") { editor = AIProfile() }
            }.padding(.top, 13)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                railButton("관리", "slider.horizontal.3") { managing = true }
                railButton("설정", "gearshape.fill") { settings = true }
            }.padding(.vertical, 10).background(AIChatStyle.rail)
        }
        .frame(width: 72)
        .background(AIChatStyle.rail.ignoresSafeArea())
    }

    private func railButton(_ title: String, _ icon: String, selected: Bool = false,
                            color: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? .black : color.opacity(0.9))
                    .frame(width: 44, height: 44)
                    .background(selected ? AIChatStyle.yellow : Color.white.opacity(0.075),
                                in: RoundedRectangle(cornerRadius: selected ? 15 : 22))
                Text(title).font(.caption2.weight(.semibold))
                    .foregroundStyle(selected ? AIChatStyle.yellow : Color.white.opacity(0.78))
            }.frame(width: 72).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text(friends ? "AI 친구" : "채팅").font(.title2.bold())
                    Text("\(friends ? store.profiles.count : rooms.count)")
                        .font(.subheadline.bold()).foregroundStyle(AIChatStyle.accent)
                    Spacer()
                    Button {
                        if friends { editor = AIProfile() } else { roomEditor = AIRoom(members: []) }
                    } label: {
                        Image(systemName: friends ? "person.badge.plus" : "square.and.pencil")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(AIChatStyle.accent)
                            .frame(width: 38, height: 38)
                            .background(AIChatStyle.selected, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel(friends ? "AI 만들기" : "새 채팅")
                }
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(friends ? "이름 또는 계정 검색" : "채팅방, 친구, 메시지 검색", text: $query)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button("검색 초기화", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
                    }
                }.font(.subheadline).padding(.horizontal, 12).frame(minHeight: 41)
                    .background(AIChatStyle.input, in: RoundedRectangle(cornerRadius: 13))
                if !friends {
                    HStack(spacing: 4) {
                        ForEach(Filter.allCases, id: \.self) { item in
                            Button {
                                filter = item
                            } label: {
                                Text(item.rawValue).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    .foregroundStyle(filter == item ? AIChatStyle.accent : .secondary)
                                    .frame(maxWidth: .infinity, minHeight: 34)
                                    .background(filter == item ? AIChatStyle.selected : .clear, in: Capsule())
                                    .contentShape(Capsule())
                            }.buttonStyle(.plain).accessibilityAddTraits(filter == item ? .isSelected : [])
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            List {
                if friends { friendList } else { roomList }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            if !caption.hasDirectAPIKey {
                Button { settings = true } label: {
                    HStack {
                        Label("Google API 키 설정", systemImage: "key.fill")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.font(.subheadline.weight(.medium)).padding(16).contentShape(Rectangle())
                }.overlay(alignment: .top) { Divider() }
            }
        }.frame(maxWidth: .infinity).background(AIChatStyle.sidebar.ignoresSafeArea())
    }

    @ViewBuilder private var friendList: some View {
        let matches = store.profiles.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.mention.localizedCaseInsensitiveContains(query)
        }
        ForEach(matches) { p in
            HStack(spacing: 10) {
                Button { openDirect(p.id) } label: {
                    HStack(spacing: 11) {
                        AIAvatar(profile: p, size: 48)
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
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(selection == room.id ? AIChatStyle.selected : .clear, in: RoundedRectangle(cornerRadius: 16))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .contextMenu {
                Button("참여자 초대 및 방 설정", systemImage: "person.badge.plus") { roomEditor = room }
                Button("채팅방 삭제", systemImage: "trash", role: .destructive) { removing = room }
            }
            .swipeActions {
                Button("삭제", systemImage: "trash", role: .destructive) { removing = room }
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 9, bottom: 2, trailing: 9))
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
                    Text(store.title(room)).font(.system(.body, weight: .semibold)).lineLimit(1)
                    if let person = store.members(room).first, room.members.count == 1,
                       store.profiles.contains(where: { $0.id != person.id && $0.name == person.name }) {
                        Text(person.mention).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if store.members(room).count > 1 {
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
                    Text(preview)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.vertical, 6)
    }
}
