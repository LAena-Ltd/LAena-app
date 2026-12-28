import SwiftUI

struct AIContactSection: View {
    @Binding var interval: AIContactInterval

    var body: some View {
        Section {
            Picker(selection: $interval) {
                ForEach(AIContactInterval.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Label("AI 선톡", systemImage: "bell.badge")
            }
        } footer: {
            if interval == .off {
                Text("한 번 대화한 뒤 조용해지면 AI가 먼저 연락할 수 있어요.")
            } else {
                Text("마지막 답장 후 선택한 시간이 지나면 한 번만 먼저 말을 걸어요. 앱 사용 중 오전 8시~밤 11시 사이에 전체 방을 합쳐 하루 최대 3회예요. Gemini 이용료가 발생할 수 있어요.")
            }
        }
    }
}

struct AIRerollControls: View {
    @Environment(AIChatStore.self) private var store
    let room: AIRoom
    private var current: Int { room.choices?.selected ?? 0 }
    private var count: Int { room.choices?.versions.count ?? 1 }

    private func move(_ delta: Int) {
        let index = current + delta
        guard (0..<count).contains(index) else { return }
        do { try store.selectAnswer(index, in: room.id) } catch { store.alert = error.localizedDescription }
    }

    var body: some View {
        HStack(spacing: 2) {
            if count > 1 {
                Button { move(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 32, height: 36)
                }.disabled(current == 0).accessibilityLabel("이전 답변")
                Text("\(current + 1) / \(count)").monospacedDigit().foregroundStyle(.secondary)
                Button { move(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 32, height: 36)
                }.disabled(current == count - 1).accessibilityLabel("다음 답변")
                Divider().frame(height: 14).padding(.horizontal, 7)
            }
            Button { store.reroll(room.id) } label: {
                Label("다른 답변", systemImage: "arrow.triangle.2.circlepath").frame(minHeight: 36)
            }
            .accessibilityHint("Gemini에 새 답변 한 개를 요청합니다.")
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.medium)).buttonStyle(.borderless)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { event in
            if abs(event.translation.width) > abs(event.translation.height) * 1.5 {
                move(event.translation.width < 0 ? 1 : -1)
            }
        })
    }
}

/// 내가 보낼 말 3개. 고르면 입력창에 채워지고, 고친 뒤 직접 보낸다.
struct AIReplyIdeasPanel: View {
    @Environment(AIChatStore.self) private var store
    let room: AIRoom
    let ideas: AIReplyIdeas
    @Binding var text: String
    let picked: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Label("내 대답 추천", systemImage: "text.bubble").foregroundStyle(.secondary)
                Spacer()
                if !ideas.loading {
                    Button("다시 추천", systemImage: "arrow.clockwise") { store.suggestReplies(room.id) }
                        .accessibilityHint("Gemini에 새 추천 3개를 요청합니다.")
                }
                Button("추천 닫기", systemImage: "xmark") { store.hideIdeas(room.id) }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width: 32, height: 30)
            }
            .font(.footnote.weight(.medium)).buttonStyle(.borderless)
            if let failure = ideas.failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            } else if ideas.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("대답 3개를 고르는 중…").font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            } else {
                ForEach(ideas.lines, id: \.self) { line in
                    let selected = text == line
                    Button {
                        text = line
                        picked()
                    } label: {
                        Text(verbatim: line).font(.subheadline).lineLimit(3).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 13).padding(.vertical, 9)
                            .background(AIChatStyle.surface, in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).stroke(selected ? AIChatStyle.accent : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("입력창에 넣습니다. 고친 뒤 보낼 수 있어요.")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

struct AIChatSaves: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AIChatStore.self) private var store
    let roomID: UUID
    let through: UUID?
    let open: (UUID) -> Void
    @State private var title = ""
    @State private var error = ""
    @State private var removal: AIChatSave?
    @State private var saved = false
    private var room: AIRoom? { store.room(roomID) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let message = through.flatMap({ id in room?.messages.first { $0.id == id } }) ?? room?.lastContent {
                        Text(message.preview).lineLimit(3).font(.subheadline).foregroundStyle(.secondary)
                    }
                    TextField("저장 이름 (선택)", text: $title)
                    Button {
                        do {
                            try store.savePoint(in: roomID, name: title, through: through)
                            title = ""
                            saved = true
                        } catch { self.error = error.localizedDescription }
                    } label: {
                        Label(saved ? "저장됨" : "이 시점 저장", systemImage: saved ? "checkmark.circle.fill" : "bookmark.fill")
                    }.disabled(saved || store.typing[roomID] != nil)
                } header: { Text(through == nil ? "현재 대화" : "선택한 메시지까지") }
                footer: {
                    Text("불러오면 원래 대화는 그대로 두고 저장 시점에서 새 방이 열려요. 새 방의 선톡은 꺼져 있어요.")
                }
                Section("저장 목록") {
                    if (room?.saves ?? []).isEmpty {
                        ContentUnavailableView("아직 저장한 대화가 없어요", systemImage: "bookmark")
                    }
                    ForEach(room?.saves ?? []) { entry in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.name).font(.headline)
                                Text(entry.snapshot.lastContent?.preview ?? "대화 시작 전").font(.subheadline).lineLimit(2)
                                    .foregroundStyle(.secondary)
                                Text(entry.date, format: .dateTime.year().month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("불러오기") {
                                do {
                                    let id = try store.loadPoint(entry.id, from: roomID)
                                    dismiss()
                                    open(id)
                                } catch { self.error = error.localizedDescription }
                            }.buttonStyle(.bordered)
                            Button { removal = entry } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                                .buttonStyle(.plain).accessibilityLabel("저장본 삭제")
                        }.padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("저장 및 불러오기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
            .alert("저장본을 삭제할까요?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { entry in
                Button("취소", role: .cancel) {}
                Button("삭제", role: .destructive) {
                    do { try store.removePoint(entry.id, from: roomID) } catch { self.error = error.localizedDescription }
                }
            } message: { Text("‘\($0.name)’ 저장본만 삭제합니다. 불러온 방은 그대로 남아요.") }
            .alert("저장 및 불러오기", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }
}

struct AIWorldBar: View {
    let room: AIRoom
    let open: () -> Void
    let history: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if room.usesStoryTime {
                        Label(room.state.place.isEmpty ? "현재 장면" : room.state.place, systemImage: "mappin.and.ellipse")
                            .lineLimit(1)
                        Text(room.state.storyStamp).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if room.isGroup {
                        if room.usesActions { Divider().frame(height: 13) }
                        Label("관계 \(room.state.bonds.count)", systemImage: "person.2")
                            .fixedSize()
                    }
                    Spacer(minLength: 2)
                    Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).frame(minHeight: 42).contentShape(Rectangle())
            }
            Divider().frame(height: 16)
            Button(action: history) {
                Label("기록", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(AIChatStyle.accent).fixedSize()
                    .padding(.horizontal, 16).frame(minHeight: 42).contentShape(Rectangle())
            }.accessibilityLabel("변화 기록")
        }
        .font(.footnote.weight(.medium))
        .background(AIChatStyle.sidebar.opacity(0.8)).buttonStyle(.plain)
    }
}

struct AIWorldEditor: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let room: AIRoom
    let people: [AIProfile]
    @State private var world: AIWorld
    @State private var selected: UUID?
    @State private var error = ""

    init(room: AIRoom, people: [AIProfile]) {
        self.room = room
        self.people = people
        _world = State(initialValue: room.state)
        _selected = State(initialValue: people.first?.id)
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("미정", text: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = String($0.prefix(160)) }), axis: .vertical)
                .multilineTextAlignment(.trailing).lineLimit(1...4)
        }
    }

    @ViewBuilder private func actorSection(_ person: AIProfile) -> some View {
        let actor = Binding(get: { world.actors[person.id] ?? AIActorState() },
                            set: { world.actors[person.id] = $0 })
        Section {
            field("복장", actor.clothing)
            field("소지품", actor.items)
            field("위치와 동작", actor.pose)
        } header: { Text("\(person.name)의 현재 모습") }
    }

    @ViewBuilder private func relationshipSection(_ person: AIProfile) -> some View {
        Section {
            ForEach(people.filter { $0.id != person.id }) { target in
                let bond = Binding(get: { world.bond(from: person.id, to: target.id) }, set: { world.set($0) })
                DisclosureGroup {
                    Picker("관계", selection: bond.kind) {
                        ForEach(AIBondKind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                    }
                    Stepper("친밀도 \(bond.wrappedValue.affinity) / 100", value: bond.affinity, in: 0...100)
                    field("이유", bond.reason)
                } label: {
                    HStack {
                        AIAvatar(profile: target, size: 34)
                        Text(target.name).foregroundStyle(.primary)
                        Spacer()
                        Text("\(bond.wrappedValue.kind.rawValue) · \(bond.wrappedValue.affinity)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("\(person.name) · 다른 인물과의 관계") }
        footer: { Text("서로 다른 감정을 가질 수 있어요. 친밀도는 50부터 시작하고 답변마다 최대 5씩 바뀌어요.") }
    }

    var body: some View {
        NavigationStack {
            Form {
                if room.usesStoryTime {
                    Section {
                        LabeledContent("극중 날짜") {
                            Text("\(world.day)일차").monospacedDigit()
                            Button("다음 날", systemImage: "sunrise") {
                                world.nextDay()
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        }
                        field("극중 시간", Binding(get: { world.time == room.state.time ? world.localTime : world.time },
                                                set: { world.time = $0 }))
                        HStack {
                            ForEach([1, 5, 10, 30], id: \.self) { minutes in
                                Button("+\(minutes)분") {
                                    world.advanceMinutes(minutes)
                                }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        if let previous = room.previousStoryMoment {
                            Button {
                                world.copyClock(from: previous)
                            } label: {
                                Label("이전 시각으로 되돌리기 · \(previous.storyStamp)", systemImage: "clock.arrow.circlepath")
                            }.disabled(previous.storyStamp == world.storyStamp)
                        }
                        if room.usesActions { field("장소", $world.place) }
                    } header: { Text("현재 장면") }
                    footer: { Text("예를 들어 2026년 4월 1일 오전 9:00처럼 적으면 요일을 계산해요. 대화만으로는 시간이 흐르지 않아요. ‘다음 날’은 장소와 동작을 비우고 관계와 추억을 유지해요.") }
                }
                if people.count > 1 {
                    Section {
                        Picker("기준 캐릭터", selection: $selected) {
                            ForEach(people) { p in Text("\(p.name)  \(p.mention)").tag(Optional(p.id)) }
                        }
                    }
                }
                if let person = people.first(where: { $0.id == selected }) {
                    Section {
                        let score = store.memory.affinity(for: person.id, in: room, rooms: store.archive.rooms)
                        LabeledContent("나에 대한 호감도") {
                            Label("\(score) / 100", systemImage: "heart.fill").foregroundStyle(.pink)
                        }
                    } header: { Text(person.name) }
                    if room.usesActions { actorSection(person) }
                    if people.count > 1 { relationshipSection(person) }
                }
                if world != AIWorld() {
                    Section {
                        Button("이 방의 상태 초기화", role: .destructive) { world = AIWorld() }
                    } footer: {
                        Text("저장해야 변경 사항이 적용돼요. 이 방에서만 사용되며 캐릭터의 장기기억과 별도로 관리해요.")
                    }
                }
            }
            .navigationTitle(room.usesStoryTime ? "장면과 관계" : "캐릭터 관계")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        do {
                            guard store.room(room.id)?.state == room.state else {
                                error = "새 답변으로 상태가 바뀌었어요. 닫고 다시 열어 주세요."
                                return
                            }
                            try store.editWorld(world, roomID: room.id)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(store.typing[room.id] != nil || world == room.state)
                }
            }
            .alert("장면과 관계", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }
}
