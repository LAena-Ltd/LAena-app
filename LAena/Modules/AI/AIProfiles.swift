import SwiftUI

extension AIProfile {
    static let colors: [Color] = [.orange, .indigo, .green, .pink, .cyan, .purple, .brown, .teal]
    static let symbols = ["sun.max.fill", "headphones", "leaf.fill", "heart.fill", "moon.stars.fill",
                          "face.smiling.fill", "cat.fill", "camera.fill"]
    var tint: Color { Self.colors.indices.contains(color) ? Self.colors[color] : .teal }
}

struct AIAvatar: View {
    var profile: AIProfile
    var size: CGFloat = 44
    var preview: Data?

    var body: some View {
        Circle()
            .fill(profile.tint.opacity(0.17))
            .overlay {
                if let preview, let image = UIImage(data: preview) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let id = profile.avatar {
                    AILocalImage(id: id, size: 260).scaledToFill()
                } else if let id = profile.portraitID, let portrait = AICharacterPortrait(id: id, size: size) {
                    portrait
                } else {
                    Image(systemName: profile.symbol)
                        .font(.system(size: size * 0.45, weight: .medium)).foregroundStyle(profile.tint)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

struct AIGroupAvatar: View {
    var people: [AIProfile]
    var size: CGFloat = 48

    var body: some View {
        ZStack {
            if people.count == 1, let first = people.first {
                AIAvatar(profile: first, size: size)
            } else {
                let shown = Array(people.prefix(3))
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, p in
                    AIAvatar(profile: p, size: size * 0.63)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                        .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                        .offset(x: shown.count == 3 && i == 0 ? 0 : (i == shown.count - 1 ? size * 0.21 : -size * 0.21),
                                y: i == 0 ? -size * 0.2 : size * 0.2)
                }
            }
        }.frame(width: size, height: size)
    }
}

struct AIProfileEditor: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var value: AIProfile
    var saved: (UUID) -> Void = { _ in }
    var startChat: ((UUID, Bool) -> Void)?
    @State private var romanceOnCreate = false
    @State private var photo: Data?
    @State private var error = ""
    @State private var confirm = false
    @Environment(GalleryCaptionClient.self) private var caption

    private var exists: Bool { store.profile(value.id) != nil }
    private var cleanName: String { value.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var handle: String {
        let proposed = value.handle.isEmpty
            ? String(cleanName.filter { $0.isLetter || $0.isNumber || $0 == "_" }.prefix(24)) : value.handle
        return exists ? proposed : store.availableHandle(proposed)
    }

    private var warning: String? {
        if cleanName.isEmpty { return "이름을 적어 주세요." }
        if handle.isEmpty || handle.count > 24 || !handle.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            return "계정은 한글, 영문, 숫자, 밑줄 등으로 24자까지 쓸 수 있어요."
        }
        if store.archive.profiles.contains(where: { $0.id != value.id && $0.handle.lowercased() == handle.lowercased() }) {
            return "이미 쓰는 계정이에요. 다른 계정 이름을 지정해 주세요."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        AIAvatar(profile: value, size: 94, preview: photo)
                        HStack {
                            AIPhotoMenu(data: $photo, avatar: true) {
                                Label("사진 선택", systemImage: "camera.fill")
                            }
                            if value.characterID != nil && (photo != nil || value.portraitID == nil) {
                                Button("기본 프사로 복원") {
                                    photo = nil
                                    value.avatar = nil
                                    value.useSymbol = nil
                                }
                            } else if photo != nil || value.avatar != nil {
                                Button("사진 지우기", role: .destructive) { photo = nil; value.avatar = nil }
                            }
                        }.buttonStyle(.borderless)
                        if value.avatar == nil && photo == nil {
                            HStack(spacing: 6) {
                                ForEach(AIProfile.symbols.indices, id: \.self) { i in
                                    Button {
                                        value.useSymbol = true
                                        value.color = i
                                        value.symbol = AIProfile.symbols[i]
                                    } label: {
                                        Image(systemName: AIProfile.symbols[i])
                                            .frame(maxWidth: .infinity, minHeight: 32)
                                            .foregroundStyle(AIProfile.colors[i])
                                            .background(AIProfile.colors[i].opacity(value.portraitID == nil && value.color == i ? 0.2 : 0), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }.frame(maxWidth: 350)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    TextField("이름", text: $value.name)
                    HStack {
                        Text("@").foregroundStyle(.secondary)
                        TextField(handle.isEmpty ? "계정 이름" : handle, text: $value.handle)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    TextField("한 줄 소개", text: $value.bio)
                } footer: {
                    if let warning { Text(warning) }
                    else { Text("이 기기에 저장되는 AI 계정이에요. 방에서 @\(handle) 로 부를 수 있어요.") }
                }

                if !exists && startChat != nil {
                    Section {
                        Toggle("만들고 바로 자유 로맨스 시작", isOn: $romanceOnCreate).tint(.pink)
                    } footer: {
                        Text("성인 캐릭터와의 대화에 사용하세요. 상황이나 관계를 미리 정하지 않아도 돼요.")
                    }
                }
                Section {
                    TextField("나를 부르는 호칭 (선택)", text: Binding(
                        get: { value.nickname ?? "" }, set: { value.nickname = String($0.prefix(40)) }))
                    TextField("말투 예시 한두 줄 (선택)", text: Binding(
                        get: { value.voice ?? "" }, set: { value.voice = String($0.prefix(600)) }), axis: .vertical)
                        .lineLimit(1...4)
                    TextField("어떤 성격이고 어떻게 말하나요?", text: $value.persona, axis: .vertical)
                        .lineLimit(4...12)
                    if !caption.directCustomPersonas.isEmpty {
                        Menu("Gallery 페르소나 불러오기", systemImage: "person.text.rectangle") {
                            ForEach(caption.directCustomPersonas) { item in
                                Button(item.name) {
                                    value.persona = item.instruction
                                    if cleanName.isEmpty { value.name = item.name }
                                }
                            }
                        }
                    }
                } header: { Text("페르소나") }
                Section {
                    Picker("답변 길이", selection: Binding(get: { value.replyLength ?? .normal }, set: { value.replyLength = $0 })) {
                        ForEach(AIReplyLength.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("적극성", selection: Binding(get: { value.initiative ?? .normal }, set: { value.initiative = $0 })) {
                        ForEach(AIInitiative.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } header: { Text("대화 스타일") }
                footer: { Text("적극적인 AI는 새 화제를 자주 제안하고 단체방 선톡에 더 자주 참여해요. 선톡은 방마다 따로 켤 수 있어요.") }
                Section {
                    TextField("예를 들어 내 취미, 함께 정한 약속이나 세계관", text: $value.knowledge, axis: .vertical)
                        .lineLimit(3...10)
                } header: {
                    Text("기억할 내용")
                } footer: {
                    Text("직접 적은 내용은 장기기억이 켜진 모든 방에서 참고해요. 메시지를 길게 눌러 추가할 수 있어요.")
                }
                if exists {
                    Section {
                        NavigationLink {
                            AIMemoryDetail(person: value)
                        } label: {
                            Label("장기기억과 호감도", systemImage: "brain.head.profile")
                        }
                    }
                    Section {
                        if startChat != nil {
                            Button("저장하고 자유 대화", systemImage: "bubble.left") { save(open: true) }
                                .disabled(warning != nil)
                            Button("저장하고 \(value.playMode.title)", systemImage: value.playMode.symbol) {
                                save(open: true, romance: true)
                            }.disabled(warning != nil)
                        }
                        if let key = value.builtInKey {
                            Button("기본 캐릭터 끄기", systemImage: "power") {
                                do { try store.setEnabled(false, keys: [key]); dismiss() }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                        Button("AI 계정을 휴지통으로 이동", role: .destructive) { confirm = true }
                    }
                }
            }
            .navigationTitle(exists ? "AI 프로필" : "AI 만들기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(exists ? "저장" : "만들기") { save(open: false) }.disabled(warning != nil)
                }
            }
            .confirmationDialog("이 AI를 휴지통으로 옮길까요?", isPresented: $confirm, titleVisibility: .visible) {
                Button("휴지통으로 이동", role: .destructive) {
                    do { try store.removeProfile(value); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            } message: {
                Text(store.deletionNotice(value))
            }
            .alert("프로필을 변경할 수 없어요", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }

    private func save(open: Bool, romance: Bool = false) {
        let isNew = !exists
        guard warning == nil else { return }
        var p = value
        p.name = String(cleanName.prefix(30))
        p.handle = handle
        if p.bio.count > 150 || p.persona.count > 4000 || p.knowledge.count > 6000 || cleanName.count > 30 {
            error = "이름은 30자, 소개는 150자, 페르소나는 4,000자, 기억은 6,000자까지 입력할 수 있어요."
            return
        }
        do {
            try store.storeProfile(p, photo: photo)
            dismiss()
            saved(p.id)
            if open || isNew { startChat?(p.id, romance || (isNew && romanceOnCreate)) }
        } catch { self.error = error.localizedDescription }
    }
}

struct AIRoomEditor: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var value: AIRoom
    var saved: (UUID) -> Void
    @State private var create = false
    @State private var characters = false
    @State private var error = ""
    private var exists: Bool { store.room(value.id) != nil }
    @State private var previousRomance: AIRomance?
    @State private var previousSearch: Bool?

    private var mode: AIPlayMode { store.playMode(value) }

    private var groupStyle: Binding<AIWritingStyle> {
        Binding(get: { value.romance?.style ?? .chat }, set: { style in
            if style == .scene && value.romance == nil { romanceEnabled.wrappedValue = true }
            value.romance?.style = style
        })
    }

    private var romanceEnabled: Binding<Bool> {
        Binding(get: { value.romance != nil }, set: { enabled in
            if enabled {
                previousSearch = value.search
                value.romance = previousRomance ?? AIRomance(style: value.isGroup ? .chat : .scene)
                value.search = false
            } else {
                previousRomance = value.romance
                value.romance = nil
                if let previousSearch { value.search = previousSearch }
            }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("채팅방 이름 (선택)", text: $value.title)
                }
                AIContactSection(interval: Binding(get: { value.contact ?? .off }, set: { value.contact = $0 }))
                if value.isGroup {
                    Section {
                        Picker("대화 방식", selection: groupStyle) {
                            Text("온라인 채팅").tag(AIWritingStyle.chat)
                            Text("단체 스토리").tag(AIWritingStyle.scene)
                        }.pickerStyle(.segmented)
                    } header: { Text("대화 방식") }
                    footer: {
                        Text(value.usesActions
                             ? "한 공간에서 각자 (행동)과 대사로 장면을 이어 가요. @로 한 명만 부를 수도 있어요."
                             : "멤버들이 각자 접속해 메시지로만 대화해요.")
                    }
                }
                Section {
                    Button("AI 만들기", systemImage: "person.crop.circle.badge.plus") { create = true }
                    Button("애니 캐릭터에서 초대", systemImage: "person.crop.rectangle.stack") { characters = true }
                    ForEach(store.profiles) { person in
                        let included = value.members.contains(person.id)
                        Button {
                            if included { value.members.removeAll { $0 == person.id } }
                            else { value.members.append(person.id) }
                        } label: {
                            HStack(spacing: 12) {
                                AIAvatar(profile: person)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(person.name).font(.headline).foregroundStyle(.primary)
                                    Text(person.mention)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                    .font(.title2).foregroundStyle(included ? Color.teal : Color.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: { Text("참여할 AI \(store.members(value).count)명") }
                footer: {
                    Text("두 명 이상 고르면 온라인 채팅과 단체 스토리를 선택할 수 있어요. 초대된 AI는 이 방의 최근 대화와 사진을 참고할 수 있어요.")
                    if mode == .roleplay, let old = store.room(value.id), old.romance != nil,
                       store.playMode(old) == .romance, old.lastContent != nil {
                        Text("새 멤버와 새 장면에서 시작합니다. 이전 장면의 대화와 사진은 기기에 남아요.")
                    }
                }
                if !value.isGroup || !value.usesActions {
                    Section {
                        Toggle(isOn: romanceEnabled) {
                            Label(mode.title, systemImage: mode.symbol + ".fill")
                        }.tint(.pink)
                    } footer: {
                        Text("관계와 배경을 설정할 수 있어요. 켜면 Google 검색이 꺼지고 원할 때 다시 켤 수 있어요.")
                    }
                }
                if let romance = Binding($value.romance) {
                    AIRomanceForm(value: romance, mode: mode, isGroup: value.isGroup)
                }
                Section {
                    Toggle("이 방에서 장기기억 사용", isOn: Binding(
                        get: { value.memoryEnabled != false }, set: { value.memoryEnabled = $0 }
                    ))
                } footer: {
                    Text("끄면 새 기억을 만들거나 불러오지 않아요. 이 방에서 만든 자동 기억은 다른 방에서도 사용을 멈춰요. 원래 대화는 유지돼요.")
                }
                Section {
                    Toggle("Google 검색", isOn: $value.search)
                    if store.members(value).count > 1 {
                        Stepper("한 차례에 최대 \(value.limit)명 답장", value: $value.limit, in: 1...3)
                    }
                } footer: {
                    Text("메시지를 보내거나 대화 이어가기를 누르면 한 번만 요청해요. 검색을 사용하면 별도 비용이 들 수 있어요.")
                }
            }
            .navigationTitle(exists ? "참여자 초대 및 방 설정" : (value.usesActions ? "새 스토리" : "새 채팅"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(exists ? "저장" : "시작") {
                        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        do { try store.storeRoom(value); dismiss(); saved(value.id) }
                        catch { self.error = error.localizedDescription }
                    }.disabled(store.members(value).isEmpty)
                }
            }
            .sheet(isPresented: $characters) {
                AICharacterLibrary(invite: { id in
                    if !value.members.contains(id) { value.members.append(id) }
                })
            }
            .sheet(isPresented: $create) {
                AIProfileEditor(value: AIProfile(), saved: { value.members.append($0) })
            }
            .alert("채팅방을 저장하지 못했어요", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }
}

struct AISettings: View {
    @Environment(AIChatStore.self) private var store
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ai.username") private var username = ""
    @AppStorage("ai.model") private var model = "gemini-3.8-flash"
    @State private var key = ""
    @State private var failed = false
    @State private var confirm = false
    var modal = false

    var body: some View {
        Form {
            Section("내 프로필") {
                TextField("내 이름", text: $username)
                NavigationLink {
                    AITrashView()
                } label: {
                    Label("휴지통 및 복구", systemImage: "trash")
                    Spacer()
                    Text("\(store.trash.count)").foregroundStyle(.secondary)
                }
                NavigationLink {
                    AIMemoryHome()
                } label: {
                    HStack {
                        Label("장기기억", systemImage: "brain.head.profile")
                        Spacer()
                        Text(store.memory.enabled ? "켜짐" : "꺼짐").foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Label(caption.hasDirectAPIKey ? "키체인에 저장됨" : "API 키가 필요해요",
                      systemImage: caption.hasDirectAPIKey ? "checkmark.shield.fill" : "key")
                SecureField(caption.hasDirectAPIKey ? "교체할 Google API 키" : "Google API 키", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(caption.hasDirectAPIKey ? "키 교체" : "키 저장") {
                    if caption.saveDirectAPIKey(key) { key = ""; failed = false }
                    else { failed = true }
                }.disabled(key.isEmpty)
                if failed { Text("공백 없이 키를 입력해 주세요.").foregroundStyle(.red) }
                Link("Google AI Studio에서 키 받기", destination: URL(string: "https://aistudio.google.com/apikey")!)
                if caption.hasDirectAPIKey {
                    Button("공유 키 삭제", role: .destructive) { confirm = true }
                }
            } header: { Text("Gemini API") }
            footer: { Text("Gallery, Python과 키를 함께 사용합니다. 키를 교체하거나 삭제하면 세 앱 모두에 적용돼요.") }
            Section {
                Picker("답장 모델", selection: $model) {
                    ForEach(GalleryDirectAnalysis.Model.allCases, id: \.rawValue) { item in
                        Text(item.pickerTitle).tag(item.rawValue)
                    }
                }
            } footer: {
                Text("대화를 요청하면 이 방의 최근 메시지 최대 32개와 사진 최대 2장, 답할 AI의 프로필을 Google에 보냅니다. 장기기억을 켜면 프로필에 적은 기억과 관련 자동 기억도 최대 24개까지 포함됩니다. 장면을 넘긴 뒤 첫 요청에는 지난 장면을 요약하는 요청이 한 번 추가되고, ‘내 대답 추천’은 누를 때마다 한 번 요청해요. 검색은 채팅방마다 켜고 끌 수 있어요. API와 검색 사용료가 발생할 수 있습니다.")
            }
        }
        .navigationTitle("AI 설정")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if modal { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .confirmationDialog("세 앱에서 쓰는 Gemini 키를 삭제할까요?", isPresented: $confirm, titleVisibility: .visible) {
            Button("공유 키 삭제", role: .destructive) { caption.removeDirectAPIKey() }
        }
    }
}
