import SwiftUI

enum AIStoryPage { case time, details, members, history, saves, life(UUID), plans }

/// 스토리의 곁에 두는 읽기 패널. 좁은 창에서는 같은 내용을 시트로 연다.
struct AIStoryNotes<UndoMenu: View>: View {
    @Environment(AIChatStore.self) private var store
    let room: AIRoom
    let people: [AIProfile]
    let close: () -> Void
    let choose: (AIStoryPage) -> Void
    @ViewBuilder let undo: () -> UndoMenu

    private var promises: [String] {
        guard room.memoryEnabled != false, store.memory.enabled else { return [] }
        let excluded = Set(room.messages.lazy.filter { $0.outOfScene == true }.flatMap { $0.replyMemoryIDs ?? [] })
        let visible = store.memory.visibleIDs(in: room, rooms: store.archive.rooms)
        var result: [String] = []
        for item in store.memory.items.sorted(by: { $0.date > $1.date }) where
            item.kind == .promise && !store.memory.paused.contains(item.owner) &&
            (item.roomID == room.id || room.inheritedMemories?.contains(item.id) == true) &&
            visible.contains(item.id) && !excluded.contains(item.id) && !result.contains(item.text) {
            result.append(item.text)
            if result.count == 2 { break }
        }
        return result
    }

    private func row(_ name: String, _ icon: String, _ page: AIStoryPage) -> some View {
        Button { choose(page) } label: {
            HStack {
                Label(name, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("스토리 노트").font(.headline)
                Spacer()
                AIIconButton("노트 닫기", "sidebar.right", action: close)
            }.padding(.leading, 20).padding(.trailing, 8).frame(minHeight: 60)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("현재 장면").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        if room.usesActions && !room.state.place.isEmpty {
                            Text(room.state.place).font(.headline).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(room.state.storyStamp).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    HStack(spacing: 16) {
                        Button { choose(.time) } label: {
                            Label("시간 변경", systemImage: "clock").frame(minHeight: 44)
                        }
                        undo()
                    }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("등장인물").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(people) { person in
                            Button { choose(.life(person.id)) } label: {
                                HStack(spacing: 10) {
                                    AIAvatar(profile: person, size: 38)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(person.name).font(.subheadline.weight(.semibold))
                                        let score = store.memory.affinity(for: person.id, in: room, rooms: store.archive.rooms)
                                        let life = room.state.life(person.id)
                                        Text("호감도 \(score) · \(life.status(at: room.state, scene: room.usesActions))")
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        row("약속과 일정", "calendar", .plans)
                        let upcoming = room.state.schedule.filter { !$0.prompted && $0.day >= room.state.day }
                        ForEach(upcoming.prefix(2)) { plan in
                            Button { choose(.plans) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(plan.label + " · " + (store.profile(plan.owner)?.name ?? ""))
                                        .font(.caption).foregroundStyle(plan.due(in: room.state) ? Color.accentColor : .secondary)
                                    Text(plan.title).lineLimit(2).multilineTextAlignment(.leading)
                                }.frame(minHeight: 44)
                            }.buttonStyle(.plain)
                        }
                        if room.state.schedule.isEmpty {
                            ForEach(promises, id: \.self) { Text($0).font(.subheadline).lineSpacing(3) }
                        }
                    }
                    Divider()
                    VStack(spacing: 0) {
                        row("변화 기록", "clock.arrow.circlepath", .history)
                        row("저장 및 불러오기", "bookmark", .saves)
                        row("장면과 관계", "slider.horizontal.3", .details)
                        row("참여자 관리", "person.2", .members)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.background(AIChatStyle.sidebar.ignoresSafeArea()).font(.subheadline)
    }
}

struct AIStoryClockControls: View {
    @Binding var world: AIWorld
    @State private var manual = false
    @State private var label = ""
    @State private var error = ""
    private var stamp: AIStoryClock.Stamp? { AIStoryClock.Stamp(world.time) }
    private var minutes: Int? { AIStoryClock.minutes(stamp?.clock ?? world.localTime) }

    // 날짜 미정이면 시간만 표시한다. 임시 기준일은 극중 날짜로 저장하지 않는다.
    private var date: Binding<Date> {
        Binding(get: {
            let day = stamp?.date ?? Date(timeIntervalSinceReferenceDate: 0)
            return day.addingTimeInterval(Double(minutes ?? 0) * 60)
        }, set: { selected in
            let calendar = AIStoryClock.calendar
            let day = calendar.startOfDay(for: selected)
            let delta = stamp.map { calendar.dateComponents([.day], from: $0.date, to: day).day ?? 0 } ?? 0
            let time = AIStoryClock.clockLabel(calendar.component(.hour, from: selected) * 60 +
                                                calendar.component(.minute, from: selected))
            let value = stamp?.label(adding: delta, clock: time) ?? time
            world.moveClock(.init(time: value, days: delta, newScene: delta != 0))
        })
    }

    var body: some View {
        Text(world.storyStamp).font(.headline).monospacedDigit()
        if minutes != nil {
            DatePicker("극중 시각", selection: date, displayedComponents: stamp == nil ? [.hourAndMinute] : [.date, .hourAndMinute])
                .environment(\.calendar, AIStoryClock.calendar)
                .environment(\.timeZone, AIStoryClock.calendar.timeZone)
                .environment(\.locale, Locale(identifier: "ko_KR"))
                .datePickerStyle(.compact)
        }
        HStack(spacing: 8) {
            ForEach([1, 5, 10, 30], id: \.self) { n in
                Button("+\(n)분") { world.advanceMinutes(n) }.frame(maxWidth: .infinity)
            }
        }.buttonStyle(.bordered)
        HStack {
            Button("하루 뒤", systemImage: "sunrise") { world.shiftDays(1) }
            Spacer()
            Button("날짜·시각 직접 입력") { label = ""; manual = true }
        }.buttonStyle(.borderless)
        .alert("극중 시간 입력", isPresented: $manual) {
            TextField("예시 2026년 4월 1일 오전 9:00", text: $label)
            Button("취소", role: .cancel) {}
            Button("적용") {
                let text = String(label.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let move = AIStoryClock.editedTime(text, from: world.time) {
                    world.moveClock(move)
                } else {
                    error = "날짜와 시각을 확인해 주세요. ‘하루 뒤’나 ‘오후 3시’도 입력할 수 있어요."
                }
            }
        } message: { Text("날짜와 시각, 또는 ‘이틀 뒤 오전 9시’처럼 적어 주세요.") }
        .alert("시간 확인", isPresented: .constant(!error.isEmpty)) {
            Button("확인") { error = "" }
        } message: { Text(error) }
    }
}
