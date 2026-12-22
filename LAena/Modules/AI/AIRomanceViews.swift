import SwiftUI

struct AIStoryBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AIChatStore.self) private var store
    @State private var custom = false
    let open: (UUID) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(AIRomanceStory.all) { story in
                        NavigationLink {
                            AIStoryPreview(story: story, settings: story.settings, open: finish)
                        } label: {
                            HStack(spacing: 14) {
                                AIAvatar(profile: store.archive.profiles.first { $0.storyID == story.id } ?? story.profile, size: 58)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(story.title).font(.headline)
                                    Text("\(story.name) · \(story.age)세 · \(story.job)")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    Text(story.theme).font(.caption.weight(.medium)).foregroundStyle(story.profile.tint)
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                } header: {
                    Text("이야기를 선택하세요")
                } footer: {
                    Text("사용자와 등장인물이 모두 성인인 이야기입니다. 새 방에서 시작하며 기존 대화는 그대로 남아요.")
                }
                Section {
                    Button("내가 만든 AI와 시작", systemImage: "person.badge.plus") { custom = true }
                }
            }
            .navigationTitle("로맨스")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
            .sheet(isPresented: $custom) {
                AIRoomEditor(value: AIRoom(members: [], search: false, romance: AIRomance()), saved: finish)
            }
        }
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
        store.archive.profiles.first { $0.storyID == story.id } ?? story.profile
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

    var body: some View {
        Section {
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
            Picker("문체", selection: $value.style) {
                ForEach(AIWritingStyle.allCases, id: \.self) { style in Text(style.label).tag(style) }
            }.pickerStyle(.segmented)
        } header: { Text("로맨스 표현") }
        footer: { Text("선택한 단계는 이 방의 표현 상한이에요. 관계의 속도는 대화에 따라 달라져요. Gemini가 답할 수 없는 장면은 건너뜁니다.") }

        Section {
            field("두 사람의 관계", "예) 3개월 전 헤어진 연인", text: $value.relationship)
            if !isPreview || value.storyID == nil {
                field("첫 장면", "예) 마지막 기차가 끊긴 역에서 만났다", text: $value.scene)
            }
            field("내 역할", "호칭, 성격, 상대가 아는 나의 모습", text: $value.role)
            field("지켜 줬으면 하는 선", "예) 질투나 소유욕 표현은 빼 줘", text: $value.boundaries)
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

    var body: some View {
        Menu {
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
            Button("관계와 문체 설정", systemImage: "slider.horizontal.3", action: edit)
            if !room.messages.isEmpty {
                Menu("장면 넘기기", systemImage: "forward.end") {
                    Section("이전 장면의 기록은 기기에 남고 새 대화에 보내지 않아요.") {
                        ForEach(["잠시 뒤, 다시 둘러앉은 자리.", "다음 날 아침, 창가에 햇빛이 비친다.", "일주일 뒤, 기다리던 연락이 온다."], id: \.self) { line in
                            Button(line) { store.nextScene(room.id, description: line) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
                Text("\(options.level.rawValue)").font(.caption.bold())
            }
        }
        .accessibilityLabel("로맨스 수위 \(options.level.rawValue)단계 \(options.level.title)")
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
        }.frame(maxWidth: 520).padding(.vertical, 10)
    }
}
