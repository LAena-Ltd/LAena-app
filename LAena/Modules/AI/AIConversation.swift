import SwiftUI

struct AIConversation: View {
    @Environment(AIChatStore.self) private var store
    @Environment(GalleryCaptionClient.self) private var caption
    let room: AIRoom
    let editProfile: (AIProfile) -> Void
    let editRoom: (AIRoom) -> Void
    let settings: () -> Void

    @State private var text = ""
    @State private var photo: Data?
    @State private var viewer: AIPhoto?
    @State private var gallery = false
    @FocusState private var focused: Bool

    private var people: [AIProfile] { store.members(room) }
    private var story: AIRomanceStory? {
        guard let id = room.romance?.storyID, store.archive.enabled("story." + id) else { return nil }
        return AIRomanceStory.all.first { $0.id == id }
    }
    private var group: Bool { people.count > 1 }
    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photo != nil }

    var body: some View {
        VStack(spacing: 0) {
            if room.messages.isEmpty {
                introduction
            } else {
                history
            }
            composer
        }
        .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
        .navigationTitle(store.title(room))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { editRoom(room) } label: {
                    VStack(spacing: 1) {
                        Text(store.title(room)).font(.headline).lineLimit(1).foregroundStyle(.primary)
                        Text(group ? "나와 AI \(people.count)명" : (people.first?.mention ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if let romance = room.romance {
                    AIRomanceMenu(room: room, options: romance) { editRoom(room) }
                } else {
                    Button("참여자 초대", systemImage: "person.badge.plus") { editRoom(room) }
                }
                Menu {
                    Section("참여자 프로필") {
                        ForEach(people) { p in
                            Button("\(p.name)  \(p.mention)", systemImage: "person.crop.circle") { editProfile(p) }
                        }
                    }
                    Section {
                        Button("채팅방 사진", systemImage: "photo.on.rectangle") { gallery = true }
                            .disabled(!room.messages.contains { $0.photo != nil })
                        Button("참여자 초대 및 방 설정", systemImage: "person.2") { editRoom(room) }
                        if room.romance == nil {
                            let mode = store.playMode(room)
                            Button("\(mode.title) 설정", systemImage: mode.symbol) { editRoom(room) }
                        }
                        Button("AI 설정", systemImage: "gearshape") { settings() }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("채팅방 메뉴")
            }
        }
        .fullScreenCover(item: $viewer) { AIPhotoViewer(photo: $0) }
        .sheet(isPresented: $gallery) { AIPhotoGrid(room: room) }
    }

    private var introduction: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 22) {
                    HStack(spacing: -8) {
                        ForEach(people.prefix(4)) { person in
                            Button { editProfile(person) } label: {
                                AIAvatar(profile: person, size: 74)
                                    .background(Color(uiColor: .systemBackground), in: Circle())
                                    .overlay(Circle().stroke(Color(uiColor: .secondarySystemBackground), lineWidth: 3))
                            }
                            .accessibilityLabel("\(person.name) 프로필")
                        }
                    }
                    VStack(spacing: 8) {
                        Text(store.title(room)).font(.title2.bold()).multilineTextAlignment(.center)
                        Text(group ? people.map(\.name).joined(separator: " · ") : people.first?.bio ?? "")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if !caption.hasDirectAPIKey {
                        Button { settings() } label: {
                            Label("Google API 키 설정", systemImage: "key.fill").padding(.vertical, 4)
                        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    }
                    if let romance = room.romance, !romance.scene.isEmpty {
                        Text(romance.scene).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 400)
                    }
                    if store.typing[room.id] == nil && store.failures[room.id] == nil {
                        Button {
                            if caption.hasDirectAPIKey { store.resume(room.id) } else { settings() }
                        } label: {
                            Label("AI가 먼저 말 걸기", systemImage: "bubble.left.and.text.bubble.right")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 18).padding(.vertical, 12)
                                .background(Color(uiColor: .systemBackground), in: Capsule())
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
                .background(Color(uiColor: .systemBackground), in: Capsule())
        }.buttonStyle(.plain)
    }

    private var history: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 15) {
                    ForEach(Array(room.messages.enumerated()), id: \.element.id) { i, message in
                        if i == 0 || !Calendar.current.isDate(room.messages[i - 1].date, inSameDayAs: message.date) {
                            Text(message.date, format: .dateTime.year().month().day().weekday())
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.quaternary, in: Capsule())
                        }
                        if message.chapter == .opening, let options = room.romance {
                            VStack(spacing: 6) {
                                Text(options.relationship).font(.subheadline.weight(.medium))
                                Text(options.scene).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 460).multilineTextAlignment(.center).padding(.vertical, 12)
                        }
                        if message.chapter?.isCut == true {
                            AIChapterBreak(message: message)
                        } else {
                            AIMessageRow(message: message, profile: message.author.flatMap(store.profile),
                                         romance: room.romance != nil,
                                         openPhoto: { viewer = AIPhoto(id: $0) }, edit: editProfile)
                                .contextMenu {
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
                        if message.chapter == .opening, room.messages.count == 1, let story {
                            VStack(spacing: 8) {
                                ForEach(story.choices, id: \.self) { choice in
                                    suggestion(choice, icon: "arrow.turn.down.right")
                                }
                            }.padding(.vertical, 10)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 18).padding(.top, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onChange(of: room.messages.last?.id) {
                withAnimation(.easeOut(duration: 0.22)) { scroll.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: focused) {
                if focused { scroll.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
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
            } else if let last = room.messages.last, last.mine && !last.read {
                Button("다시 답장 받기", systemImage: "arrow.clockwise") { store.resume(room.id) }.font(.footnote)
            } else if (group || room.romance != nil) && !room.messages.isEmpty && !focused {
                Button(room.romance == nil ? "대화 이어가기" : "장면 이어가기", systemImage: "bubble.left.and.bubble.right") {
                    if caption.hasDirectAPIKey { store.resume(room.id) } else { settings() }
                }.font(.footnote.weight(.medium))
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
            HStack(alignment: .bottom, spacing: 10) {
                AIPhotoMenu(data: $photo) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 28))
                        .frame(width: 34, height: 42)
                }.accessibilityLabel("사진 첨부")
                HStack(alignment: .bottom, spacing: 7) {
                    TextField("메시지 보내기", text: $text, axis: .vertical)
                        .focused($focused)
                        .lineLimit(1...6)
                        .padding(.leading, 14).padding(.vertical, 11)
                        .onSubmit(send)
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
                            .foregroundStyle(room.search ? LAenaModule.ai.color : Color.secondary)
                            .frame(width: 30, height: 43)
                    }
                    .accessibilityLabel("Google 검색 \(room.search ? "켜짐" : "꺼짐")")
                    .help(room.search ? "Google 검색 끄기" : "Google 검색 켜기")
                    .padding(.trailing, 5)
                }
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 22))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 35))
                        .frame(width: 38, height: 43)
                }.disabled(!ready || text.count > 6000).accessibilityLabel("보내기")
            }
            if text.count > 6000 {
                Text("메시지는 6,000자까지 보낼 수 있어요.").foregroundStyle(.red).font(.footnote)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial)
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
                    Circle().fill(LAenaModule.ai.color).frame(width: 5, height: 5)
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
    let openPhoto: (UUID) -> Void
    let edit: (AIProfile) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            if message.mine {
                Spacer(minLength: 42)
            } else if let profile {
                Button { edit(profile) } label: { AIAvatar(profile: profile, size: 38) }
                    .accessibilityLabel("\(profile.name) 프로필")
            }
            VStack(alignment: message.mine ? .trailing : .leading, spacing: 5) {
                if !message.mine {
                    Text(profile?.name ?? message.name).font(.subheadline.weight(.semibold))
                }
                HStack(alignment: .bottom, spacing: 6) {
                    if message.mine { timestamp }
                    VStack(alignment: message.mine ? .trailing : .leading, spacing: 5) {
                        if let id = message.photo {
                            Button { openPhoto(id) } label: {
                                AILocalImage(id: id, size: 680)
                                    .scaledToFit().frame(maxWidth: 240, maxHeight: 260)
                                    .clipShape(RoundedRectangle(cornerRadius: 15))
                            }.accessibilityLabel("사진 크게 보기")
                        }
                        if !message.text.isEmpty {
                            messageBody
                                .textSelection(.enabled).multilineTextAlignment(.leading)
                                .foregroundStyle(message.mine ? Color.black : Color.primary)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(message.mine ? Color(red: 1, green: 0.86, blue: 0.31) : Color(uiColor: .systemBackground),
                                            in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        }
                    }
                    if !message.mine { timestamp }
                }
                if let refs = message.references { AIReferenceView(references: refs) }
            }.frame(maxWidth: 530, alignment: message.mine ? .trailing : .leading)
            if !message.mine { Spacer(minLength: 24) }
        }
    }

    private var messageBody: Text {
        guard romance, !message.mine, message.text.contains("*") else { return Text(verbatim: message.text) }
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

    private var timestamp: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if message.mine {
                Text(message.read ? "읽음" : "보냄")
                    .foregroundStyle(message.read ? LAenaModule.ai.color : Color.secondary)
            }
            Text(message.date, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
        }.font(.caption2).fixedSize().padding(.bottom, 2)
    }
}
