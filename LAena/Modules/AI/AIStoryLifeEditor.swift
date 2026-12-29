import SwiftUI

struct AIStoryLifeEditor: View {
    enum Page: Identifiable {
        case person(UUID), plans
        var id: String {
            switch self {
            case .person(let id): id.uuidString
            case .plans: "plans"
            }
        }
        var title: String {
            switch self {
            case .person: "일과와 감정"
            case .plans: "약속과 일정"
            }
        }
    }

    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let room: AIRoom
    let people: [AIProfile]
    let page: Page
    @State private var initial: AIWorld
    @State private var world: AIWorld
    @State private var draft: AIStoryPlan?
    @State private var error = ""

    init(room: AIRoom, people: [AIProfile], page: Page) {
        self.room = room
        self.people = people
        self.page = page
        _initial = State(initialValue: room.state)
        _world = State(initialValue: room.state)
    }

    var body: some View {
        NavigationStack {
            Form {
                switch page {
                case .person(let id):
                    if let person = people.first(where: { $0.id == id }) { settings(person) }
                case .plans: calendar
                }
            }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { save() }.disabled(store.typing[room.id] != nil || initial == world)
                }
            }
            .sheet(item: $draft) { plan in
                AIPlanEditor(plan: plan, people: people, day: world.day, previouslyPrompted: plan.prompted) { edited in
                    world.plans?.removeAll { $0.id == plan.id }
                    world.addPlan(edited)
                }
            }
            .alert("스토리 노트", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }

    private func save() {
        guard let current = store.room(room.id), current.state == initial, current.members == room.members else {
            error = "장면이나 참여자가 바뀌었어요. 닫고 다시 열어 주세요."
            return
        }
        do {
            try store.editWorld(world, roomID: room.id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func shortField(_ label: String, _ value: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("자동", text: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = String($0.prefix(24)) }))
                .multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private func settings(_ person: AIProfile) -> some View {
        let life = Binding(get: { world.life(person.id) }, set: { world.setLife($0, for: person.id) })
        Section {
            HStack(spacing: 12) {
                AIAvatar(profile: person, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(person.name).font(.headline)
                    Text(world.storyStamp).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if room.usesActions {
                Toggle("나와 같은 장소에 있음", isOn: life.together)
                if !life.wrappedValue.together { shortField("따로 있는 장소", life.awayPlace) }
            }
            LabeledContent("현재", value: life.wrappedValue.status(at: world, scene: room.usesActions))
        } footer: {
            if room.usesActions {
                Text("떨어져 있는 동안에는 대화와 사진을 보지 못해요. ‘(혼자 집에 도착한다)’와 ‘(다시 만난다)’로도 바꿀 수 있어요.")
            }
        }
        Section {
            Picker("생활 패턴", selection: life.routine) {
                ForEach(AIStoryLife.Routine.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented)
            if life.wrappedValue.routine != .free { shortField("일과 장소", life.workplace) }
            if room.usesActions && life.wrappedValue.together {
                LabeledContent("평소 이 시간", value: life.wrappedValue.status(at: world, scene: false))
            }
        } header: { Text("일과") } footer: {
            Text("극중 시각에 맞춰 수면, 식사, 출퇴근이 바뀌어요. 함께 있을 때는 현재 장면을 우선해요.")
        }
        Section {
            ForEach(AIStoryLife.Feeling.allCases, id: \.self) { key in
                HStack {
                    Text(key.rawValue).frame(minWidth: 56, alignment: .leading)
                    Slider(value: Binding(get: { Double(world.life(person.id)[key]) }, set: { value in
                        var next = world.life(person.id)
                        next[key] = Int(value)
                        world.setLife(next, for: person.id)
                    }), in: 0...100, step: 1).accessibilityLabel(key.rawValue)
                    Text("\(life.wrappedValue[key])").monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)
                }
            }
        } header: { Text("나를 향한 감정") } footer: {
            Text("이 이야기에서 캐릭터가 표현한 감정에 따라 조금씩 달라져요. 호감도는 따로 유지돼요.")
        }
    }

    @ViewBuilder private var calendar: some View {
        Section {
            LabeledContent("현재", value: world.storyStamp)
            if let first = people.first {
                Button("약속 추가", systemImage: "plus") {
                    draft = AIStoryPlan(owner: first.id, day: world.day + 1, title: "", audience: Set(room.members))
                }.disabled(world.schedule.count >= AIStoryPlan.capacity)
            }
        } footer: {
            Text("‘내일 오후 3시에 카페에서 만나자’처럼 정한 약속을 기억해요. 당일이 되면 해당 인물이 답변하거나 선톡할 때 한 번 알려 줘요. 시간을 지정하면 그 시각부터예요.")
        }
        Section {
            ForEach(world.schedule) { plan in
                Button { draft = plan } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(store.profile(plan.owner)?.name ?? "이전 참여자")
                            Text(plan.label)
                            Spacer()
                            if plan.prompted { Text("반영함") }
                            else if plan.day < world.day { Text("지남") }
                            else if plan.due(in: world) { Text("오늘").foregroundStyle(Color.accentColor) }
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(plan.title).multilineTextAlignment(.leading)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.onDelete { offsets in
                let ids = Set(offsets.map { world.schedule[$0].id })
                world.plans?.removeAll { ids.contains($0.id) }
            }
        } footer: {
            if !world.schedule.isEmpty { Text("목록에서 약속을 눌러 수정할 수 있어요. 변경을 마치면 위의 저장을 누르세요.") }
        }
    }
}

private struct AIPlanEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var plan: AIStoryPlan
    let people: [AIProfile]
    let day: Int
    let previouslyPrompted: Bool
    let apply: (AIStoryPlan) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("무슨 약속인가요?", text: $plan.title, axis: .vertical).lineLimit(1...3)
                    Picker("함께할 사람", selection: $plan.owner) {
                        ForEach(people.filter { plan.audience.contains($0.id) }) { Text($0.name).tag($0.id) }
                    }
                    Stepper("\(plan.day)일차", value: $plan.day, in: 1...max(plan.day, day + 365))
                    Toggle("시각 지정", isOn: Binding(get: { plan.minutes != nil }, set: { plan.minutes = $0 ? 720 : nil }))
                    if let minutes = plan.minutes {
                        DatePicker("시각", selection: Binding(get: {
                            Date(timeIntervalSinceReferenceDate: Double(minutes * 60))
                        }, set: { value in
                            let cal = AIStoryClock.calendar
                            plan.minutes = cal.component(.hour, from: value) * 60 + cal.component(.minute, from: value)
                        }), displayedComponents: .hourAndMinute)
                            .environment(\.timeZone, AIStoryClock.calendar.timeZone)
                    }
                } footer: { Text("현재 \(day)일차 · 약속은 80자까지 적을 수 있어요.") }
                if previouslyPrompted { Toggle("다시 알려 주기", isOn: Binding(get: { !plan.prompted }, set: { plan.prompted = !$0 })) }
            }
            .navigationTitle("약속")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("적용") { apply(plan); dismiss() }
                        .disabled(plan.title.count > 80 || !AIMemoryNote.eligible(plan.title))
                }
            }
        }
    }
}
