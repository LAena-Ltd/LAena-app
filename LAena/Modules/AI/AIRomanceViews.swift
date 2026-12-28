import SwiftUI

struct AIStoryBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AIChatStore.self) private var store
    @State private var custom = false
    @State private var create = false
    @State private var error = ""
    let open: (UUID) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("AI 직접 만들기", systemImage: "person.crop.circle.badge.plus") { create = true }
                    Button("단체 스토리 만들기", systemImage: "person.2") { custom = true }
                    ForEach(store.profiles) { person in
                        Button {
                            beginFree(person.id)
                        } label: {
                            HStack(spacing: 12) {
                                AIAvatar(profile: person, size: 46)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(person.name).font(.headline)
                                    Text(person.bio.isEmpty ? person.mention : person.bio)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                                Image(systemName: person.playMode.symbol).foregroundStyle(.pink)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: {
                    Text("내 AI와 자유롭게 시작하기")
                } footer: {
                    Text("한 명을 고르면 개인 스토리가 열려요. 단체 스토리에서는 여러 인물이 같은 장소에서 서로의 말과 행동에 반응해요.")
                }
                Section {
                    DisclosureGroup("시나리오로 시작하기") {
                        ForEach(AIRomanceStory.all.filter { store.archive.enabled($0.profile.builtInKey) }) { story in
                            NavigationLink {
                                AIStoryPreview(story: story, settings: story.settings, open: finish)
                            } label: {
                                HStack(spacing: 14) {
                                    AIAvatar(profile: store.profiles.first { $0.storyID == story.id } ?? story.profile, size: 48)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(story.title).font(.headline)
                                        Text("\(story.name) · \(story.age)세 · \(story.job)")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                        Text(story.theme).font(.caption.weight(.medium)).foregroundStyle(story.profile.tint)
                                    }
                                }.padding(.vertical, 6)
                            }
                        }
                    }
                }
            }
            .navigationTitle("로맨스와 역할극")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
            .alert("대화를 시작할 수 없어요", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
            .sheet(isPresented: $create) {
                AIProfileEditor(value: AIProfile(), saved: { id in beginFree(id) })
            }
            .sheet(isPresented: $custom) {
                AIRoomEditor(value: AIRoom(members: [], search: false, romance: AIRomance()), saved: finish)
            }
        }
    }

    private func beginFree(_ id: UUID) {
        do { finish(try store.freeChat(with: id, romance: true)) }
        catch { self.error = error.localizedDescription }
    }

    private func finish(_ id: UUID) {
        dismiss()
        open(id)
    }
}

private struct AIStoryPreview: View {
    @Environment(AIChatStore.self) private var store
    let story: AIRomanceStory
    @State var settings: AIRomance
    let open: (UUID) -> Void
    @State private var failure = ""

    private var person: AIProfile {
        store.profiles.first { $0.storyID == story.id } ?? story.profile
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AIAvatar(profile: person, size: 64)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(person.name).font(.title3.bold())
                        Text(person.bio).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Text(settings.scene).font(.subheadline).lineSpacing(4)
                if settings.style == .scene {
                    Text("(\(story.action))").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("“\(story.opening)”").font(.body.weight(.medium)).lineSpacing(3)
                DisclosureGroup("페르소나 미리보기") {
                    Text(person.persona).font(.subheadline).lineSpacing(4).padding(.vertical, 6)
                }
            }
            AIRomanceForm(value: $settings, isPreview: true)
        }
        .navigationTitle(story.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                do {
                    let id = try store.beginStory(story, settings: settings)
                    open(id)
                } catch { failure = error.localizedDescription }
            } label: {
                Label("이야기 시작", systemImage: "heart.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .padding(.horizontal, 25).padding(.vertical, 12).background(.regularMaterial)
        }
        .alert("시작할 수 없어요", isPresented: .constant(!failure.isEmpty)) {
            Button("확인") { failure = "" }
        } message: { Text(failure) }
    }
}

struct AIRomanceForm: View {
    @Binding var value: AIRomance
    var isPreview = false
    var mode: AIPlayMode = .romance
    var isGroup = false

    var body: some View {
        Section {
            if mode == .romance {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("수위").font(.headline)
                        Spacer()
                        Text("\(value.level.rawValue) / 5  \(value.level.title)").font(.subheadline.weight(.medium))
                            .foregroundStyle(.pink)
                    }
                    HStack(spacing: 6) {
                        ForEach(AIRomanceLevel.allCases, id: \.self) { level in
                            let selected = value.level == level
                            Button {
                                value.level = level
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: level.rawValue <= value.level.rawValue ? "heart.fill" : "heart")
                                        .foregroundStyle(.pink)
                                    Text(level.title).font(.caption.weight(selected ? .semibold : .regular))
                                        .lineLimit(1).minimumScaleFactor(0.75)
                                }
                                .frame(maxWidth: .infinity, minHeight: 54)
                                .background(selected ? Color.pink.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("수위 \(level.rawValue)단계, \(level.title)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    Text(value.level.detail).font(.subheadline)
                    Text("“\(value.level.example)”").font(.subheadline.italic()).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }
            if !isGroup {
                Picker("문체", selection: $value.style) {
                    ForEach(AIWritingStyle.allCases, id: \.self) { style in Text(style.label).tag(style) }
                }.pickerStyle(.segmented)
                if value.style == .scene {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("(이어폰 한쪽을 빼서 내민다.)").foregroundStyle(.secondary)
                        Text("이 부분부터 같이 들을래?")
                    }.font(.subheadline)
                }
            }
        } header: {
            if !isGroup || mode == .romance { Text(mode.title) }
        }
        footer: {
            if mode == .romance {
                Text("선택한 단계는 이 방의 표현 상한이에요. 관계의 속도는 대화에 따라 달라져요. Gemini가 답할 수 없는 장면은 건너뜁니다.")
            }
        }

        Section {
            field("인물 간의 관계", isGroup ? "예) 나와 하루는 소꿉친구, 루카는 하루의 밴드 동료" : (mode == .romance ? "예) 3개월 전 헤어진 연인" : "예) 같은 팀의 오랜 동료"), text: $value.relationship)
            if !isPreview || value.storyID == nil {
                if isGroup && value.style == .chat {
                    field("채팅 배경", "예) 합주 시간을 정하는 동아리 단체방", text: $value.scene)
                } else {
                    field("첫 장면", isGroup ? "예) 공연을 앞두고 다 같이 연습실에 모였다" : "예) 마지막 기차가 끊긴 역에서 만났다", text: $value.scene)
                }
            }
            field("내 역할", "호칭, 성격, 상대가 아는 나의 모습", text: $value.role)
            field("지켜 줬으면 하는 선", "예) 내 행동은 내가 정할게", text: $value.boundaries)
        } header: { Text("이 방만의 설정") }
        footer: { Text("설정은 이 방의 답장에만 사용됩니다. 캐릭터의 말투와 성격은 AI 프로필에서 편집하세요.") }
    }

    private func field(_ name: String, _ placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            TextField(placeholder, text: text, axis: .vertical)
                .lineLimit(1...6)
                .onChange(of: text.wrappedValue) { _, new in
                    if new.count > 1500 { text.wrappedValue = String(new.prefix(1500)) }
                }
        }.padding(.vertical, 3)
    }
}

struct AIRomanceMenu: View {
    @Environment(AIChatStore.self) private var store
    let room: AIRoom
    let options: AIRomance
    let edit: () -> Void
    private var mode: AIPlayMode { store.playMode(room) }
    private var transitions: [String] {
        room.isGroup && !room.usesActions
            ? ["잠시 뒤, 채팅방에 다시 모였다.", "다음 날 아침, 단체방에 첫 알림이 울린다.", "일주일 뒤, 조용했던 채팅방이 다시 활기를 띤다."]
            : ["잠시 뒤, 다시 둘러앉은 자리.", "다음 날 아침, 창가에 햇빛이 비친다.", "일주일 뒤, 기다리던 연락이 온다."]
    }

    var body: some View {
        Menu {
            if mode == .romance {
                Section("수위 · 이 방에만 적용") {
                    ForEach(AIRomanceLevel.allCases, id: \.self) { level in
                        Button {
                            var draft = room
                            draft.romance?.level = level
                            do { try store.storeRoom(draft) } catch { store.alert = error.localizedDescription }
                        } label: {
                            if options.level == level {
                                Label("\(level.rawValue)  \(level.title)", systemImage: "checkmark")
                            } else { Text("\(level.rawValue)  \(level.title)") }
                        }
                    }
                }
            }
            Button(room.isGroup ? "대화 방식과 관계 설정" : "관계와 문체 설정", systemImage: "slider.horizontal.3", action: edit)
            if room.lastContent != nil {
                Menu("장면 넘기기", systemImage: "forward.end") {
                    Section("지난 이야기를 요약해 이어 가요. 원래 대화는 기기에 남아요.") {
                        ForEach(transitions, id: \.self) { line in
                            Button(line) { store.nextScene(room.id, description: line) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: mode.symbol + ".fill").foregroundStyle(.pink)
                if mode == .romance { Text("\(options.level.rawValue)").font(.caption.bold()) }
            }
        }
        .accessibilityLabel(mode == .romance ? "로맨스 수위 \(options.level.rawValue)단계 \(options.level.title)" : "역할극 설정")
    }
}

struct AIChapterBreak: View {
    let message: AIMessage
    var body: some View {
        VStack(spacing: 7) {
            if message.chapter == .unavailable {
                Text("Gemini가 답하지 않아 다음 장면으로 넘어왔어요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 9) {
                Rectangle().fill(.quaternary).frame(height: 1)
                Text("다음 장면").font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
                Rectangle().fill(.quaternary).frame(height: 1)
            }
            Text(message.text).italic().multilineTextAlignment(.center).font(.subheadline)
            if let recap = message.recap?.text, !recap.isEmpty {
                DisclosureGroup("지난 이야기") {
                    Text(verbatim: recap).font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }.font(.footnote.weight(.medium)).tint(.secondary)
            }
        }.frame(maxWidth: 520).padding(.vertical, 10)
    }
}
