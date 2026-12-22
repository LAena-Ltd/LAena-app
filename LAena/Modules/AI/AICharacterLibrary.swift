import SwiftUI

struct AICharacterLibrary: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var open: ((UUID) -> Void)?
    var invite: ((UUID) -> Void)?
    var romanceOnly = false

    private var matches: [AICharacter] {
        AICharacter.all.filter { (!romanceOnly || $0.adult) && $0.matches(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(AICharacter.seriesNames, id: \.self) { series in
                    let items = matches.filter { $0.series == series }
                    if !items.isEmpty {
                        Section(series) {
                            ForEach(items) { item in
                                let saved = store.archive.profiles.first { $0.characterID == item.id }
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
                                        if !item.adult {
                                            Text("일반 대화").font(.caption2).foregroundStyle(.secondary)
                                                .padding(.horizontal, 7).padding(.vertical, 4)
                                                .background(.quaternary, in: Capsule()).fixedSize()
                                        }
                                    }.padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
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

    private var existing: AIProfile? { store.archive.profiles.first { $0.characterID == character.id } }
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
                Text(character.adult ? "비공식 팬 프로필입니다. 말투 예시는 실제 대화에 미리 삽입되지 않아요."
                     : "비공식 팬 프로필입니다. 이 캐릭터는 일반 대화와 일반 단체방에서 사용할 수 있어요.")
            }
            Section {
                if canStart {
                    Button("자유 대화", systemImage: "bubble.left.and.bubble.right") { select(romance: false) }
                    if character.adult {
                        Button("자유 로맨스", systemImage: "heart") { select(romance: true) }
                    }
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
