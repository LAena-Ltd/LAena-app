import SwiftUI

struct AIConversation: View {
    @Environment(AIChatStore.self) private var store
    @Environment(GalleryCaptionClient.self) private var caption
    let room: AIRoom
    let editProfile: (AIProfile) -> Void
    let editRoom: (AIRoom) -> Void
    let restored: () -> Void
    let open: (UUID) -> Void
    let settings: () -> Void
    let compact: Bool
    let collapsed: Bool
    let back: () -> Void

    @State private var showMembers = false
    @State private var afterMemberSheet: (() -> Void)?

    @State private var text = ""
    @State private var photo: Data?
    @State private var viewer: AIPhoto?
    @State private var gallery = false
    @State private var returning: AIStoryReturn?
    @State private var showSaves = false
    @State private var saveThrough: UUID?
    @State private var showWorld = false
    @State private var lifeEditor: AIStoryLifeEditor.Page?
    @State private var showTime = false
    @State private var showNotes = true
    @State private var noteSheet = false
    @State private var rewind: AIWorld?
    @State private var branchAt: AIMessage?
    @State private var suggestedText: String?
    @State private var showHistory = false
    @State private var historyTarget: UUID?
    @State private var highlighted: UUID?
    @FocusState private var focused: Bool

    private var people: [AIProfile] { store.members(room) }
    private var story: AIRomanceStory? {
        guard let id = room.romance?.storyID, store.archive.enabled("story." + id) else { return nil }
        return AIRomanceStory.all.first { $0.id == id }
    }
    private var group: Bool { room.isGroup }
    private var subtitle: String {
        if group && room.usesActions { return "단체 스토리 · 나 포함 \(people.count + 1)명" }
        if group { return "단체 채팅 · \(people.count + 1)명 온라인" }
        let handle = people.first?.mention ?? ""
        if room.romance != nil && store.playMode(room) == .romance { return "\(handle) · 로맨스" }
        return room.usesActions ? "\(handle) · 개인 스토리" : handle
    }
    private var placeholder: String {
        if room.usesActions { return "대사 또는 (행동) 입력" }
        if compact { return "메시지 보내기" }
        return group ? "그룹에 메시지 보내기" : "\(people.first?.name ?? "")에게 메시지 보내기"
    }
    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photo != nil }

    var body: some View {
        GeometryReader { geometry in
            let fitsNotes = collapsed && !compact && geometry.size.width >= 810
            let notebook = room.usesStoryTime && fitsNotes && showNotes
            VStack(spacing: 0) {
                header(fitsNotes: fitsNotes)
                Divider()
                if room.usesStoryTime && !notebook {
                    compactScene
                } else if !room.usesStoryTime && group {
                    AIWorldBar(room: room, open: { showWorld = true }, history: { showHistory = true })
                }
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if room.lastContent == nil { introduction } else { history }
                        composer(showSceneTools: room.usesStoryTime && !notebook)
                    }.frame(maxWidth: .infinity)
                    if notebook {
                        Divider()
                        notes(inSheet: false).frame(width: min(320, max(265, geometry.size.width * 0.255)))
                    } else if !room.usesStoryTime && geometry.size.width >= 820 && showMembers {
                        Divider()
                        membersPanel(inSheet: false).frame(width: 248)
                    }
                }
            }
            .background(AIChatStyle.canvas.ignoresSafeArea())
            .sheet(isPresented: Binding(get: { (geometry.size.width < 820 || room.usesStoryTime) && showMembers },
                                        set: { if !$0 { showMembers = false } }), onDismiss: {
                let action = afterMemberSheet
                afterMemberSheet = nil
                action?()
            }) {
                membersPanel(inSheet: true).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
        }
        .fullScreenCover(item: $viewer) { AIPhotoViewer(photo: $0) }
        .sheet(isPresented: $gallery) { AIPhotoGrid(room: room) }
        .sheet(isPresented: $showSaves, onDismiss: { saveThrough = nil }) {
            AIChatSaves(roomID: room.id, through: saveThrough, open: open)
        }
        .sheet(isPresented: $showWorld) {
            AIWorldEditor(room: room, people: people)
        }
        .sheet(item: $lifeEditor) { page in
            AIStoryLifeEditor(room: room, people: people, page: page)
        }
        .sheet(isPresented: $showTime) {
            AIWorldEditor(room: room, people: people, clockOnly: true)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $noteSheet, onDismiss: {
            let action = afterMemberSheet
            afterMemberSheet = nil
            action?()
        }) {
            notes(inSheet: true).presentationDetents([.medium, .large])
        }
        .alert("이 시각으로 되돌릴까요?", isPresented: Binding(get: { rewind != nil }, set: { if !$0 { rewind = nil } }),
               presenting: rewind) { previous in
            Button("취소", role: .cancel) {}
            Button("시간만 복원") {
                var changed = room.state
                changed.copyClock(from: previous)
                do { try store.editWorld(changed, roomID: room.id) }
                catch { store.alert = error.localizedDescription }
            }
        } message: { previous in
            Text("\(room.state.storyStamp) → \(previous.storyStamp)\n대화와 현재 장소, 관계는 그대로 유지해요.")
        }
        .alert("마지막 대화 전부터 이어갈까요?", isPresented: Binding(get: { branchAt != nil }, set: { if !$0 { branchAt = nil } }),
               presenting: branchAt) { end in
            Button("취소", role: .cancel) {}
            Button("새 방에서 이어가기") {
                do {
                    let point = try store.savePoint(in: room.id, name: "이전 대화", through: end.id)
                    open(try store.loadPoint(point, from: room.id))
                } catch { store.alert = error.localizedDescription }
            }
        } message: { end in
            Text("‘\(String(end.preview.prefix(70)))’까지 복사해요. 원래 방은 그대로 남아요.")
        }
        .alert("작성 중인 내용이 있어요", isPresented: Binding(get: { suggestedText != nil }, set: { if !$0 { suggestedText = nil } }),
               presenting: suggestedText) { line in
            Button("뒤에 붙이기") { insertReply(text + " " + line) }
            Button("추천으로 바꾸기") { insertReply(line) }
            Button("취소", role: .cancel) {}
        } message: { line in Text(verbatim: line) }
        .sheet(isPresented: $showHistory, onDismiss: {
            highlighted = historyTarget
            historyTarget = nil
        }) {
            AIHistoryView(entries: room.history(profiles: store.archive.profiles, memories: store.memory.items)) {
                historyTarget = $0
            }
        }
        .alert("초대 직전으로 돌아갈까요?", isPresented: Binding(
            get: { returning != nil }, set: { if !$0 { returning = nil } }
        ), presenting: returning) { point in
            Button("취소", role: .cancel) {}
            Button("돌아가기") {
                do {
                    try store.restoreStory(room.id, before: point.id)
                    showMembers = false
                    restored()
                } catch { store.alert = error.localizedDescription }
            }
        } message: { point in
            let note = point.activeMemories == nil ? "\n구버전 대화라 관계와 수위는 현재 설정을 사용해요." : ""
            Text("참여 AI · \(previousNames(point))\n초대 직전의 장면을 이어갑니다. 초대 후 대화는 별도 방에 남아요.\(note)")
        }
    }

    private func previousNames(_ point: AIStoryReturn) -> String {
        point.members.map { store.profile($0)?.name ?? "사용할 수 없는 AI" }.joined(separator: ", ")
    }

    private func returnTitle(_ point: AIStoryReturn) -> String {
        point.members.allSatisfy { store.profile($0)?.isAdult == true }
            ? "초대 전 로맨스로 돌아가기" : "초대 전 스토리로 돌아가기"
    }

    @ViewBuilder private var returnMenu: some View {
        if let points = room.returnPoints, let latest = points.last {
            if points.count == 1 {
                Button(returnTitle(latest), systemImage: "arrow.uturn.backward") { returning = latest }
            } else {
                Menu("초대 전으로 돌아가기", systemImage: "arrow.uturn.backward") {
                    ForEach(points.reversed()) { point in
                        Button { returning = point } label: {
                            Text("\(returnTitle(point)) · \(previousNames(point))")
                            if let invite = room.messages.first(where: { $0.id == point.id }) {
                                Text(invite.date, format: .dateTime.month().day().hour().minute())
                            }
                        }
                    }
                }
            }
        }
    }

    private func header(fitsNotes: Bool) -> some View {
        HStack(spacing: 2) {
            AIIconButton(compact || collapsed ? "채팅 목록 보기" : "채팅 목록 접기",
                         compact ? "chevron.left" : "sidebar.left", action: back)
                .padding(.trailing, compact ? 0 : 6)
            Button { editRoom(room) } label: {
                HStack(spacing: 11) {
                    if !compact { AIGroupAvatar(people: people, size: 34) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.title(room)).font(.headline).lineLimit(1)
                        HStack(spacing: 5) {
                            if group && room.usesActions {
                                Image(systemName: "theatermasks.fill").font(.caption).foregroundStyle(AIChatStyle.accent).accessibilityHidden(true)
                            } else if group {
                                Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true)
                            }
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer(minLength: 2)
            if !compact && !room.usesStoryTime {
                AIIconButton("저장 및 불러오기", (room.saves ?? []).isEmpty ? "bookmark" : "bookmark.fill") { showSaves = true }
            }
            if let romance = room.romance {
                AIRomanceMenu(room: room, options: romance) { editRoom(room) }.frame(minWidth: 44, minHeight: 42)
            }
            if !compact && !room.usesStoryTime && room.messages.contains(where: { $0.photo != nil }) {
                AIIconButton("채팅방 사진", "photo.on.rectangle") { gallery = true }
            }
            if room.usesStoryTime {
                if !fitsNotes || !showNotes {
                    Button {
                        if fitsNotes { withAnimation(.snappy) { showNotes = true } } else { noteSheet = true }
                    } label: {
                        Label("노트", systemImage: "book").font(.subheadline.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("스토리 노트 열기")
                }
            } else {
                AIIconButton("참여자 목록", "person.2.fill", active: showMembers) {
                    withAnimation(.easeInOut(duration: 0.2)) { showMembers.toggle() }
                }
            }
            Menu {
                returnMenu
                Section {
                    Button("저장 및 불러오기", systemImage: "bookmark") { showSaves = true }
                    if room.usesStoryTime || group {
                        Button(room.usesStoryTime ? "장면과 관계" : "캐릭터 관계", systemImage: "point.3.connected.trianglepath.dotted") { showWorld = true }
                    }
                    Button("변화 기록", systemImage: "clock.arrow.circlepath") { showHistory = true }
                    Button("선톡 설정", systemImage: "bell.badge") { editRoom(room) }
                }
                Section("참여자 프로필") {
                    if room.usesStoryTime {
                        Button("참여자 목록", systemImage: "person.2") { showMembers = true }
                    }
                    ForEach(people) { p in
                        Button("\(p.name)  \(p.mention)", systemImage: "person.crop.circle") { editProfile(p) }
                    }
                }
                Section {
                    Button("채팅방 사진", systemImage: "photo.on.rectangle") { gallery = true }
                        .disabled(!room.messages.contains { $0.photo != nil })
                    Button("참여자 초대 및 방 설정", systemImage: "person.2") { editRoom(room) }
                    if group {
                        Button(room.usesActions ? "단체 스토리 설정" : "단체 스토리로 전환", systemImage: "theatermasks") {
                            var draft = room
                            if draft.romance == nil { draft.romance = AIRomance(); draft.search = false }
                            draft.romance?.style = .scene
                            editRoom(draft)
                        }
                    } else if room.romance == nil {
                        let mode = store.playMode(room)
                        Button("\(mode.title) 설정", systemImage: mode.symbol) { editRoom(room) }
                    }
                    Button("AI 설정", systemImage: "gearshape") { settings() }
                }
            } label: {
                Image(systemName: "ellipsis").font(.headline).foregroundStyle(.primary)
                    .frame(width: 40, height: 42).contentShape(Rectangle())
            }.accessibilityLabel("채팅방 메뉴")
        }.padding(.horizontal, compact ? 4 : 12).frame(minHeight: 60)
            .background(AIChatStyle.canvas.ignoresSafeArea(edges: .top))
    }

    private func membersPanel(inSheet: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("참여 AI \(people.count)").font(.headline)
                Spacer()
                AIIconButton("닫기", "xmark") { showMembers = false }
            }
            ScrollView {
                VStack(spacing: 18) {
                    ForEach(people) { p in
                        Button {
                            if inSheet {
                                afterMemberSheet = { editProfile(p) }
                                showMembers = false
                            } else { editProfile(p) }
                        } label: {
                            HStack(spacing: 10) {
                                AIAvatar(profile: p, size: 43)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(p.name).font(.subheadline.bold()).lineLimit(1)
                                    Text(p.mention).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .contextMenu {
                            if people.count > 1 {
                                Button("이 방에서 내보내기", systemImage: "person.badge.minus", role: .destructive) {
                                    guard var draft = store.room(room.id) else { return }
                                    draft.members.removeAll { $0 == p.id }
                                    do { try store.storeRoom(draft) } catch { store.alert = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
            }
            Button {
                if inSheet {
                    afterMemberSheet = { editRoom(room) }
                    showMembers = false
                } else { editRoom(room) }
            } label: {
                Label("초대 및 방 설정", systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.bordered)
        }.padding(16).background(AIChatStyle.sidebar.ignoresSafeArea())
    }

    private var introduction: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    ZStack {
                        Circle().fill(AIChatStyle.accent.opacity(0.08)).frame(width: 178, height: 178)
                        Circle().stroke(AIChatStyle.accent.opacity(0.17), lineWidth: 1).frame(width: 210, height: 210)
                        Image(systemName: "sparkle").font(.title).foregroundStyle(AIChatStyle.brand).offset(x: -84, y: -68)
                        Image(systemName: "sparkle").font(.title2).foregroundStyle(AIChatStyle.accent).offset(x: 86, y: 63)
                        HStack(spacing: -18) {
                            ForEach(Array(people.prefix(3).enumerated()), id: \.element.id) { i, person in
                                Button { editProfile(person) } label: {
                                    AIAvatar(profile: person, size: group ? 86 : 118)
                                        .background(AIChatStyle.surface, in: Circle())
                                        .overlay(Circle().stroke(AIChatStyle.sidebar, lineWidth: 4))
                                        .shadow(color: .black.opacity(0.13), radius: 8, y: 5)
                                }
                                .offset(y: group && i == 1 ? -15 : 0).zIndex(i == 1 ? 1 : 0)
                                .accessibilityLabel("\(person.name) 프로필")
                            }
                        }
                    }
                    VStack(spacing: 8) {
                        Text(store.title(room)).font(.title2.bold()).multilineTextAlignment(.center)
                        Text(group ? people.map(\.name).joined(separator: " · ") : people.first?.bio ?? "")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if !caption.hasDirectAPIKey {
                        Button { settings() } label: {
                            Label("Google API 키 설정", systemImage: "key.fill").foregroundStyle(.white).padding(.vertical, 4)
                        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(AIChatStyle.brand)
                    }
                    if let romance = room.romance, !romance.scene.isEmpty {
                        Text(romance.scene).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 400)
                    }
                    if !room.messages.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(room.messages) { membershipNotice($0) }
                        }
                    }
                    if caption.hasDirectAPIKey && store.typing[room.id] == nil && store.failures[room.id] == nil {
                        Button {
                            if caption.hasDirectAPIKey { store.resume(room.id) } else { settings() }
                        } label: {
                            Label(group && room.usesActions ? "첫 장면 시작" : "AI가 먼저 말 걸기", systemImage: "bubble.left.and.text.bubble.right")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 18).padding(.vertical, 12)
                                .background(AIChatStyle.surface, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: max(0, proxy.size.height - 54))
                .padding(24)
            }
        }
    }

    private func suggestion(_ title: String, icon: String) -> some View {
        Button {
            text = title
            focused = true
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline).foregroundStyle(.primary)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(AIChatStyle.surface, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func grouped(_ index: Int) -> Bool {
        guard index > 0 else { return false }
        let now = room.messages[index]
        let previous = room.messages[index - 1]
        return previous.membership == nil && now.membership == nil &&
            previous.chapter == nil && now.chapter == nil &&
            previous.author == now.author && previous.name == now.name &&
            (room.usesStoryTime ? previous.worldAfter?.storyStamp == now.worldAfter?.storyStamp :
             (now.date.timeIntervalSince(previous.date) < 300 && Calendar.current.isDate(previous.date, inSameDayAs: now.date)))
    }

    @ViewBuilder private func membershipNotice(_ message: AIMessage) -> some View {
        let invited = message.membership == .invited
        HStack(spacing: 7) {
            Image(systemName: invited ? "person.badge.plus" : "rectangle.portrait.and.arrow.right")
                .foregroundStyle(invited ? AIChatStyle.author : Color.secondary)
                .accessibilityHidden(true)
            Text(verbatim: message.text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .font(.subheadline)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(AIChatStyle.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity).padding(.top, 12)
        if invited, let point = room.returnPoints?.first(where: { $0.id == message.id }) {
            Button(returnTitle(point), systemImage: "arrow.uturn.backward") { returning = point }
                .font(.footnote.weight(.medium)).padding(.vertical, 9)
        }
    }

    private var beginning: some View {
        VStack(alignment: .leading, spacing: 9) {
            AIGroupAvatar(people: people, size: 64)
            Text(store.title(room)).font(.title.bold())
            Text(group ? people.map(\.name).joined(separator: " · ") :
                    (people.first?.bio.isEmpty == false ? people.first?.bio ?? "" : people.first?.mention ?? ""))
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 18)
    }

    @ViewBuilder private var messageRows: some View {
        if !room.usesStoryTime { beginning }
        ForEach(Array(room.messages.enumerated()), id: \.element.id) { i, message in
            if room.usesStoryTime, let moment = message.worldAfter, moment.day > 1 || !moment.time.isEmpty,
               i == 0 || moment.storyStamp != room.messages[i - 1].worldAfter?.storyStamp {
                Label(moment.storyStamp, systemImage: "clock").font(.caption.weight(.semibold))
                    .foregroundStyle(AIChatStyle.accent).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.top, 16)
            } else if !room.usesStoryTime && (i == 0 || !Calendar.current.isDate(room.messages[i - 1].date, inSameDayAs: message.date)) {
                HStack(spacing: 14) {
                    Rectangle().fill(AIChatStyle.line).frame(height: 1)
                    Text(message.date, format: .dateTime.year().month().day().weekday())
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
                    Rectangle().fill(AIChatStyle.line).frame(height: 1)
                }.padding(.vertical, 12)
            }
            if message.chapter == .opening, let options = room.romance {
                VStack(spacing: 6) {
                    Text(options.relationship).font(.subheadline.weight(.medium))
                    Text(options.scene).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 460).multilineTextAlignment(.center).padding(.vertical, 12)
            }
            Group {
                if message.membership != nil {
                    membershipNotice(message)
                } else if message.chapter?.isCut == true {
                    AIChapterBreak(message: message)
                } else if message.outOfScene == true {
                    DisclosureGroup {
                        Text(verbatim: message.text).font(.body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                    } label: {
                        Label("이전 장면의 답변 · 대화에서 제외됨", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.top, 18)
                } else {
                    AIMessageRow(message: message, profile: message.author.flatMap(store.profile),
                                 romance: room.romance != nil, storyTime: room.usesStoryTime, grouped: grouped(i),
                                 openPhoto: { viewer = AIPhoto(id: $0) }, edit: editProfile)
                        .contextMenu {
                            Button("이 시점 저장", systemImage: "bookmark") {
                                saveThrough = message.id
                                showSaves = true
                            }
                            if message.id == room.messages.last?.id && room.allowReroll {
                                Button("다른 답변 받기", systemImage: "arrow.triangle.2.circlepath") { store.reroll(room.id) }
                            }
                            if !message.text.isEmpty {
                                Button("복사", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                                Menu("AI의 기억에 추가", systemImage: "bookmark") {
                                    ForEach(people) { p in
                                        Button(p.name) {
                                            var draft = p
                                            if !draft.knowledge.isEmpty { draft.knowledge += "\n" }
                                            draft.knowledge += message.text
                                            editProfile(draft)
                                        }
                                    }
                                }
                            }
                        }
                }
            }
            .background(highlighted == message.id ? AIChatStyle.accent.opacity(0.17) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10))
            .id(message.id)
            if i == room.messages.count - 1 && room.allowReroll && store.typing[room.id] == nil,
               let author = message.author, store.profile(author) != nil {
                AIRerollControls(room: room).padding(.leading, message.outOfScene == true ? 0 : 53)
            }
            if message.chapter == .opening, !group, room.messages.count == 1, let story {
                VStack(spacing: 8) {
                    ForEach(story.choices, id: \.self) { choice in
                        suggestion(choice, icon: "arrow.turn.down.right")
                    }
                }.padding(.vertical, 10)
            }
        }
        Color.clear.frame(height: 16).id("end")
    }

    private var history: some View {
        ScrollViewReader { scroll in
            ScrollView {
                Group {
                    // 짧은 대화는 높이를 먼저 계산해 첫 진입 때 불필요한 스크롤을 피한다.
                    if room.messages.count <= 40 {
                        VStack(spacing: 0) { messageRows }
                    } else {
                        LazyVStack(spacing: 0) { messageRows }
                    }
                }
                .padding(.horizontal, compact ? 16 : (room.usesStoryTime ? 32 : 22))
                .padding(.top, 24).frame(maxWidth: room.usesStoryTime ? 790 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(room.usesStoryTime ? .top : .bottom, for: .alignment)
            .onChange(of: highlighted) { _, target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(target, anchor: .center) }
            }
            .task(id: highlighted) {
                guard highlighted != nil else { return }
                do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
                withAnimation { highlighted = nil }
            }
            .onChange(of: room.messages.last?.id) {
                withAnimation(.easeOut(duration: 0.22)) { scroll.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: room.choices?.selected) {
                scroll.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: focused) {
                if focused { scroll.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private var canPass: Bool {
        room.lastContent != nil && store.canResume(room) && room.lastContent?.mine == false &&
            store.typing[room.id] == nil && store.failures[room.id] == nil && !focused && !ready
    }

    @ViewBuilder private func inputActions(_ scene: Bool) -> some View {
        if store.canSuggest(room) || room.usesStoryTime {
            let opened = store.ideas(for: room) != nil
            Button {
                if opened { store.hideIdeas(room.id) }
                else if caption.hasDirectAPIKey { store.suggestReplies(room.id) }
                else { settings() }
            } label: {
                Label(opened ? "추천 닫기" : "내 답장 추천", systemImage: opened ? "xmark" : "text.bubble")
                    .frame(minHeight: 44)
            }.disabled(!opened && !store.canSuggest(room))
        }
        if scene {
            Button { showTime = true } label: {
                Label("시간 변경", systemImage: "clock").frame(minHeight: 44)
            }
            undoMenu
        }
        if canPass {
            Button(room.lastContent?.chapter?.isCut == true ? "새 장면 시작" : (room.usesActions ? "다른 인물로 이어가기" : "다른 멤버에게 넘기기"),
                   systemImage: "arrow.turn.up.right") {
                if caption.hasDirectAPIKey { store.resume(room.id) } else { settings() }
            }.frame(minHeight: 44)
        }
    }

    private var compactScene: some View {
        Button { showTime = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock")
                Text(room.state.storyStamp).layoutPriority(1)
                if !room.state.place.isEmpty { Text(room.state.place).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.footnote.weight(.medium)).lineLimit(1).padding(.horizontal, 16)
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).background(AIChatStyle.sidebar)
    }

    private var branchEnd: AIMessage? {
        guard let start = room.messages.lastIndex(where: \.mine), start > 0,
              !room.messages[start...].contains(where: { $0.membership != nil || $0.chapter?.isCut == true }) else { return nil }
        let end = room.messages[start - 1]
        return end.membership == nil ? end : nil
    }

    private var undoMenu: some View {
        Menu {
            if let previous = room.previousStoryMoment {
                Button("시간만 복원 · \(previous.storyStamp)", systemImage: "clock.arrow.circlepath") { rewind = previous }
            }
            if let selected = room.choices?.selected, selected > 0 {
                Button("이전 AI 답변", systemImage: "arrow.uturn.backward") {
                    do { try store.selectAnswer(selected - 1, in: room.id) }
                    catch { store.alert = error.localizedDescription }
                }
            }
            if let end = branchEnd {
                Button("마지막 대화 전부터 새 방에서 이어가기", systemImage: "arrow.triangle.branch") { branchAt = end }
            }
            returnMenu
            Button("저장본 불러오기", systemImage: "bookmark") { showSaves = true }
        } label: {
            Label("되돌리기", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
        }.disabled(store.typing[room.id] != nil)
    }

    private func notes(inSheet: Bool) -> some View {
        AIStoryNotes(room: room, people: people, close: {
            if inSheet { noteSheet = false } else { withAnimation(.snappy) { showNotes = false } }
        }, choose: { page in
            let action = {
                switch page {
                case .time: showTime = true
                case .history: showHistory = true
                case .details: showWorld = true
                case .life(let id): lifeEditor = .person(id)
                case .plans: lifeEditor = .plans
                case .saves: showSaves = true
                case .members: showMembers = true
                }
            }
            if inSheet {
                afterMemberSheet = action
                noteSheet = false
            } else { action() }
        }) {
            if !inSheet { undoMenu }
        }
    }
    private func insertReply(_ line: String) {
        store.hideIdeas(room.id)
        text = line
        focused = true
    }

    private func reunite() {
        var world = room.state
        for p in people {
            var life = world.life(p.id)
            life.together = true
            life.awayPlace = ""
            world.setLife(life, for: p.id)
        }
        do { try store.editWorld(world, roomID: room.id) }
        catch { store.alert = error.localizedDescription }
    }

    private func composer(showSceneTools: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let failure = store.failures[room.id] {
                HStack {
                    Text(failure).foregroundStyle(.secondary)
                    Spacer()
                    Button("설정", action: settings)
                    Button("재시도") { store.resume(room.id) }
                }
                .font(.footnote)
            } else if let name = store.typing[room.id] {
                HStack(spacing: 8) {
                    AITypingDots()
                    Text("\(name) 작성 중…").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button("중지", systemImage: "stop.circle") { store.stop(room.id) }.font(.footnote)
                }
            } else if room.usesActions && room.audience.isEmpty {
                HStack {
                    Label("지금은 혼자예요. 입력한 내용은 나만 봐요.", systemImage: "person")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("다시 만나기") { reunite() }.frame(minHeight: 44)
                }.font(.footnote)
            } else if let last = room.lastContent, last.mine && !last.read && store.canResume(room) {
                Button("다시 답장 받기", systemImage: "arrow.clockwise") { store.resume(room.id) }.font(.footnote)
            }
            if let ideas = store.ideas(for: room) {
                AIReplyIdeasPanel(room: room, ideas: ideas) { line in
                    if text.isEmpty { insertReply(line) } else { suggestedText = line }
                }
            }
            if showSceneTools || canPass || store.canSuggest(room) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { inputActions(showSceneTools) }.fixedSize()
                    ScrollView(.horizontal) { HStack(spacing: 16) { inputActions(showSceneTools) } }.scrollIndicators(.hidden)
                }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
            }
            if let photo, let image = UIImage(data: photo) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 84, height: 84).clipShape(RoundedRectangle(cornerRadius: 13))
                    .overlay(alignment: .topTrailing) {
                        Button { self.photo = nil } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.65)).font(.title3).padding(4)
                        }.accessibilityLabel("첨부 취소")
                    }
            }
            HStack(alignment: .bottom, spacing: 4) {
                AIPhotoMenu(data: $photo) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 23))
                        .foregroundStyle(.secondary).frame(width: 40, height: 44)
                }.accessibilityLabel("사진 첨부")
                HStack(alignment: .bottom, spacing: 7) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .focused($focused)
                        .lineLimit(1...6)
                        .padding(.leading, 2).padding(.vertical, 12)
                        .onSubmit(send)
                        .layoutPriority(1)
                    if group {
                        Menu {
                            ForEach(people) { p in
                                Button("\(p.name)  \(p.mention)") {
                                    if !text.isEmpty && !text.hasSuffix(" ") { text += " " }
                                    text += p.mention + " "
                                    focused = true
                                }
                            }
                        } label: { Image(systemName: "at").frame(width: 30, height: 43) }
                        .accessibilityLabel("AI 부르기")
                    }
                    Button {
                        var next = room
                        next.search.toggle()
                        do { try store.storeRoom(next) } catch { store.alert = error.localizedDescription }
                    } label: {
                        Image(systemName: "globe")
                            .foregroundStyle(room.search ? AIChatStyle.accent : Color.secondary)
                            .frame(width: 30, height: 43)
                    }
                    .accessibilityLabel("Google 검색 \(room.search ? "켜짐" : "꺼짐")")
                    .help(room.search ? "Google 검색 끄기" : "Google 검색 켜기")
                    .padding(.trailing, 5)
                }

                Button(action: send) {
                    Image(systemName: "paperplane.fill").font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(ready ? AIChatStyle.accent : Color.secondary)
                        .frame(width: 44, height: 44)
                }.disabled(!ready || text.count > 6000).accessibilityLabel("보내기")
            }.padding(.horizontal, 6).padding(.vertical, 4)
                .background(AIChatStyle.input, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(focused ? AIChatStyle.accent.opacity(0.55) : .clear))
            if text.count > 6000 {
                Text("메시지는 6,000자까지 보낼 수 있어요.").foregroundStyle(.red).font(.footnote)
            }
        }
        .padding(.horizontal, compact ? 10 : 16).padding(.bottom, 14).padding(.top, 4)
        .frame(maxWidth: room.usesStoryTime ? 800 : .infinity)
    }

    private func send() {
        guard ready, text.count <= 6000 else { return }
        guard caption.hasDirectAPIKey else { settings(); return }
        if store.send(text, photo: photo, to: room.id) {
            text = ""
            photo = nil
        }
    }
}

private struct AITypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduced)) { tick in
            HStack(spacing: 3) {
                ForEach(0..<3) { i in
                    let phase = tick.date.timeIntervalSinceReferenceDate * 6 - Double(i) * 1.2
                    Circle().fill(AIChatStyle.accent).frame(width: 5, height: 5)
                        .offset(y: reduced ? 0 : -3 * max(0, sin(phase)))
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct AIMessageRow: View {
    let message: AIMessage
    let profile: AIProfile?
    let romance: Bool
    let storyTime: Bool
    let grouped: Bool
    let openPhoto: (UUID) -> Void
    let edit: (AIProfile) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            if grouped {
                Color.clear.frame(width: 40, height: 1)
            } else if message.mine {
                AIMyAvatar(size: 40)
            } else if let profile {
                Button { edit(profile) } label: { AIAvatar(profile: profile, size: 40) }
                    .accessibilityLabel("\(profile.name) 프로필")
            } else {
                Image(systemName: "person.crop.circle.fill").resizable()
                    .foregroundStyle(.secondary).frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !grouped {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if storyTime, let profile {
                            Button(profile.name) { edit(profile) }
                                .font(.subheadline.weight(.semibold)).buttonStyle(.plain)
                                .foregroundStyle(AIChatStyle.accent)
                        } else {
                            Text(profile?.name ?? message.name).font(storyTime ? .subheadline.weight(.semibold) : .body.bold()).lineLimit(1)
                                .foregroundStyle(message.mine ? AIChatStyle.author : AIChatStyle.accent)
                        }
                        if !message.mine && !storyTime {
                            Text("AI").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).padding(.vertical, 2)
                                .background(AIChatStyle.brand, in: RoundedRectangle(cornerRadius: 4))
                                .accessibilityLabel("AI")
                        }
                        if !storyTime {
                            Text(message.date, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                        }
                        if message.proactive == true {
                            Text("선톡").font(.caption.bold()).foregroundStyle(AIChatStyle.author)
                        }
                        if message.mine { receipt }
                    }
                }
                if !message.text.isEmpty {
                    messageBody.font(.body).textSelection(.enabled).lineSpacing(storyTime ? 6 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let id = message.photo {
                    Button { openPhoto(id) } label: {
                        AILocalImage(id: id, size: 760)
                            .scaledToFit().frame(maxWidth: 320, maxHeight: 300, alignment: .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }.accessibilityLabel("사진 크게 보기")
                }
                if grouped && message.mine { receipt }
                if let refs = message.references { AIReferenceView(references: refs) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, grouped ? 4 : (storyTime ? 22 : 16))
    }

    private var receipt: some View {
        let alone = message.witnesses?.isEmpty == true
        return Label(alone ? "나만 보기" : (message.read ? "읽음" : "보냄"),
                     systemImage: alone ? "lock" : (message.read ? "checkmark.circle.fill" : "checkmark"))
            .font(.caption2).foregroundStyle(message.read ? AIChatStyle.author : Color.secondary)
    }

    private var messageBody: Text {
        guard romance else { return Text(verbatim: message.text) }
        if storyTime, message.text.hasPrefix("("),
           let end = message.text.firstIndex(of: ")") {
            let rest = message.text[message.text.index(after: end)...].trimmingCharacters(in: .whitespacesAndNewlines)
            var value = AttributedString(String(message.text[...end]))
            value.font = .subheadline
            value.foregroundColor = .secondary
            if !rest.isEmpty { value.append(AttributedString("\n" + rest)) }
            return Text(value)
        }
        let first = message.text.prefix { !$0.isNewline }
        if first.hasPrefix("("), first.hasSuffix(")") {
            var action = AttributedString(String(first))
            action.font = .subheadline
            action.foregroundColor = .secondary
            action.append(AttributedString(String(message.text[first.endIndex...])))
            return Text(action)
        }
        // 구버전 별표 지문도 기존처럼 표시한다.
        guard !message.mine, message.text.contains("*") else { return Text(verbatim: message.text) }
        let parts = message.text.components(separatedBy: "*")
        guard parts.count % 2 == 1 else { return Text(verbatim: message.text) }
        var result = AttributedString()
        for (i, part) in parts.enumerated() {
            var span = AttributedString(part)
            if i % 2 == 1 {
                span.font = .body.italic()
                span.foregroundColor = .secondary
            }
            result.append(span)
        }
        return Text(result)
    }
}
