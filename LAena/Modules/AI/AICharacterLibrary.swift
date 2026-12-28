import SwiftUI

struct AICharacterLibrary: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var open: ((UUID) -> Void)?
    var invite: ((UUID) -> Void)?

    private var matches: [AICharacter] {
        AICharacter.all.filter { store.archive.enabled($0.profile.builtInKey) && $0.matches(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(AICharacter.seriesNames, id: \.self) { series in
                    let items = matches.filter { $0.series == series }
                    if !items.isEmpty {
                        Section(series) {
                            ForEach(items) { item in
                                let saved = store.profiles.first { $0.characterID == item.id }
                                NavigationLink {
                                    AICharacterDetail(character: item, canStart: open != nil) { id in
                                        dismiss()
                                        (open ?? invite)?(id)
                                    }
                                } label: {
                                    HStack(spacing: 13) {
                                        AIAvatar(profile: saved ?? item.profile, size: 48)
                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack {
                                                Text(item.name).font(.headline)
                                                if saved != nil {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundStyle(LAenaModule.ai.color)
                                                        .accessibilityLabel("내 AI에 추가됨")
                                                }
                                            }
                                            Text(item.bio).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }.padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty && query.isEmpty {
                    ContentUnavailableView("표시할 캐릭터가 없어요", systemImage: "person.2",
                                           description: Text("AI 탭의 기본 캐릭터 관리에서 꺼 둔 캐릭터를 켜세요."))
                } else if matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "작품, 이름, 별명 검색")
            .navigationTitle("애니 캐릭터")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
    }
}

private struct AICharacterDetail: View {
    @Environment(AIChatStore.self) private var store
    @State private var error = ""
    @State private var editing: AIProfile?
    let character: AICharacter
    let canStart: Bool
    let finish: (UUID) -> Void

    private var existing: AIProfile? { store.profiles.first { $0.characterID == character.id } }
    private var person: AIProfile { existing ?? character.profile }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 9) {
                    AIAvatar(profile: person, size: 84)
                    Text(person.name).font(.title2.bold())
                    Text(person.bio).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
                Text(person.persona).font(.subheadline).lineSpacing(4)
                if let voice = person.voice, !voice.isEmpty {
                    Text("“\(voice)”").italic().foregroundStyle(.secondary)
                }
            } footer: {
                Text("비공식 팬 프로필입니다. 말투 예시는 실제 대화에 미리 삽입되지 않아요.")
            }
            Section {
                if canStart {
                    Button("자유 대화", systemImage: "bubble.left.and.bubble.right") { select(romance: false) }
                    Button(person.playMode.title, systemImage: person.playMode.symbol) { select(romance: true) }
                } else {
                    Button("참여자에 추가", systemImage: "person.badge.plus") { select(romance: false) }
                }
                if let existing {
                    Button("내 프로필 편집", systemImage: "pencil") { editing = existing }
                } else {
                    Button("내 AI에 추가", systemImage: "plus.circle") {
                        do { _ = try store.addCharacter(character) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            } footer: {
                Text("처음 선택할 때 내 AI로 저장합니다. 프사, 이름, 말투, 기억을 원하는 대로 편집할 수 있어요.")
            }
        }
        .navigationTitle(character.series)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { AIProfileEditor(value: $0) }
        .alert("저장할 수 없어요", isPresented: .constant(!error.isEmpty)) {
            Button("확인") { error = "" }
        } message: { Text(error) }
    }

    private func select(romance: Bool) {
        do {
            let profile = try store.addCharacter(character)
            let id = canStart ? try store.freeChat(with: profile.id, romance: romance) : profile.id
            finish(id)
        } catch { self.error = error.localizedDescription }
    }
}

struct AIBuiltInManager: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var pending: AIProfile?
    @State private var error = ""
    @State private var query = ""

    private var catalog: [AIProfile] {
        let saved = store.archive.profiles
        let originals = AICharacter.all.map(\.profile) + AIRomanceStory.all.map(\.profile)
        let examples = saved.filter { $0.exampleID != nil }
        return (originals + examples).compactMap { item in
            guard let key = item.builtInKey, store.archive.deletedBuiltIns?.contains(key) != true else { return nil }
            return saved.first { $0.builtInKey == key } ?? item
        }
    }

    var body: some View {
        NavigationStack {
            let all = catalog
            let keys = Set(all.compactMap(\.builtInKey))
            let shown = all.filter { p in
                query.isEmpty || p.name.localizedCaseInsensitiveContains(query) ||
                    p.mention.localizedCaseInsensitiveContains(query) ||
                    AICharacter.all.contains { $0.id == p.characterID && $0.matches(query) }
            }
            List {
                NavigationLink {
                    AITrashView()
                } label: {
                    Label("휴지통 및 복구", systemImage: "trash")
                }
                Section {
                    HStack {
                        Text("\(keys.filter { store.archive.enabled($0) }.count) / \(keys.count) 사용 중")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Button("모두 켜기") { change(true, keys) }
                        Divider()
                        Button("모두 끄기") { change(false, keys) }
                    }.buttonStyle(.borderless).disabled(keys.isEmpty)
                } footer: {
                    Text("끄면 목록과 초대에서 숨기고 답장을 멈춰요. 다시 켜면 프로필과 대화가 돌아옵니다. 직접 만든 AI는 그대로 유지돼요.")
                }
                rows("애니 캐릭터", shown.filter { $0.characterID != nil })
                rows("시나리오 캐릭터", shown.filter { $0.storyID != nil })
                rows("기본 친구", shown.filter { $0.exampleID != nil })
                if shown.isEmpty { Text("표시할 기본 캐릭터가 없어요.").foregroundStyle(.secondary) }
            }
            .navigationTitle("기본 캐릭터 관리")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "이름, 계정, 작품 검색")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .alert("‘\(pending?.name ?? "")’ 휴지통으로 이동", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { p in
                Button("취소", role: .cancel) {}
                Button("휴지통으로 이동", role: .destructive) {
                    guard let key = p.builtInKey else { return }
                    do { try store.deleteBuiltIn(key) }
                    catch { self.error = error.localizedDescription }
                }
            } message: { p in
                Text(store.deletionNotice(p))
            }
            .alert("변경할 수 없어요", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }

    @ViewBuilder private func rows(_ title: String, _ items: [AIProfile]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items, id: \.builtInKey) { p in
                    if let key = p.builtInKey {
                        HStack(spacing: 14) {
                            Toggle(isOn: Binding(get: { store.archive.enabled(key) }, set: { change($0, [key]) })) {
                                HStack {
                                    AIAvatar(profile: p)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(p.name).font(.headline)
                                        Text(store.archive.profiles.contains { $0.id == p.id } ? p.mention : "기본 목록")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Button("삭제", systemImage: "trash", role: .destructive) { pending = p }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .accessibilityLabel("\(p.name) 삭제")
                        }
                    }
                }
            }
        }
    }

    private func change(_ enabled: Bool, _ keys: Set<String>) {
        do { try store.setEnabled(enabled, keys: keys) }
        catch { self.error = error.localizedDescription }
    }
}
