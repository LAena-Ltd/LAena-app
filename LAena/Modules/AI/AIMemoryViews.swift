import SwiftUI

struct AIMemoryHome: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var modal = false

    var body: some View {
        List {
            Section {
                AIMemorySwitch()
            } footer: {
                Text("취향, 약속, 함께한 일과 관계 변화를 이 기기에 저장해요. 답할 때 관련 기억을 Gemini에 보내요. 여러 AI가 있는 방에는 모두가 함께 들은 자동 기억만 가져와요.")
            }
            Section("캐릭터별 기억") {
                ForEach(store.profiles.filter { person in
                    query.isEmpty || person.name.localizedCaseInsensitiveContains(query) ||
                        person.mention.localizedCaseInsensitiveContains(query)
                }) { person in
                    NavigationLink {
                        AIMemoryDetail(person: person)
                    } label: {
                        HStack(spacing: 12) {
                            AIAvatar(profile: person, size: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(person.name).font(.headline)
                                Text(person.mention).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.memory.paused.contains(person.id) {
                                Text("꺼짐").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(store.memory.items.filter { $0.owner == person.id }.count)개")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 3)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "이름, 계정 검색")
        .navigationTitle("장기기억")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if modal { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
    }
}

private struct AIMemorySwitch: View {
    @Environment(AIChatStore.self) private var store
    @State private var error = ""
    var owner: UUID?

    var body: some View {
        Toggle(isOn: Binding(get: {
            if let owner { return !store.memory.paused.contains(owner) }
            return store.memory.enabled
        }, set: { on in
            do { try store.setMemory(on, for: owner) }
            catch { self.error = error.localizedDescription }
        })) {
            Label(owner == nil ? "장기기억 사용" : "이 AI의 장기기억", systemImage: "brain.head.profile")
        }
        .alert("설정을 저장할 수 없어요", isPresented: .constant(!error.isEmpty)) {
            Button("확인") { error = "" }
        } message: { Text(error) }
    }
}

struct AIMemoryDetail: View {
    @Environment(AIChatStore.self) private var store
    let person: AIProfile
    @State private var editing: AIMemory?
    @State private var query = ""
    @State private var clear = false
    @State private var error = ""

    private func active(_ item: AIMemory) -> Bool {
        !item.retired && store.archive.rooms.contains { $0.id == item.roomID && $0.memoryEnabled != false }
    }

    var body: some View {
        let items = store.memory.items.filter { $0.owner == person.id }
        let affinity = store.memory.affinity(for: person.id, rooms: store.archive.rooms)
        let results = items.reversed().filter {
            query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) || $0.kind.title.localizedCaseInsensitiveContains(query)
        }
        List {
            Section {
                HStack(spacing: 16) {
                    AIAvatar(profile: person, size: 58)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(person.mention).font(.subheadline.bold()).lineLimit(1)
                            Spacer()
                            Label("호감도 \(affinity)", systemImage: "heart.fill").font(.subheadline.weight(.medium)).foregroundStyle(.pink)
                        }
                        ProgressView(value: Double(affinity), total: 100).tint(.pink)
                    }
                }.padding(.vertical, 6)
                AIMemorySwitch(owner: person.id)
            } footer: {
                if !store.memory.enabled {
                    Text("전체 장기기억이 꺼져 있어요. AI 설정에서 다시 켤 수 있어요.")
                } else {
                    Text("호감도는 50에서 시작하고 이전 장면의 변화도 누적해요. 저장본에서 불러온 방은 그 방에서 따로 계산해요. 기억을 끄면 새 기억의 저장과 사용이 멈춰요.")
                }
            }
            Section {
                if items.isEmpty {
                    Label("기억할 만한 대화가 생기면 여기에 표시돼요.", systemImage: "text.bubble")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else if results.isEmpty {
                    Text("일치하는 기억이 없어요.").foregroundStyle(.secondary)
                }
                ForEach(results) { item in
                    Button { editing = item } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(item.kind.title, systemImage: item.kind.icon)
                                    .font(.caption.bold()).foregroundStyle(AIChatStyle.accent)
                                if item.affinity != 0 { Text(String(format: "%+d", item.affinity)).font(.caption.bold()).foregroundStyle(.pink) }
                                Spacer()
                                Text(item.date, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(item.text).multilineTextAlignment(.leading).foregroundStyle(.primary).lineSpacing(3)
                            HStack(spacing: 6) {
                                if item.edited { Image(systemName: "pencil") }
                                if item.unselected == true { Text("저장본에만 반영") }
                                else if item.retired { Text(item.affinity == 0 ? "이전 장면 · 보관만" : "이전 장면 · 호감도 유지") }
                                else if !active(item) { Text("방에서 사용 중지") }
                                else { Text(item.witnesses.count > 1 ? "함께 들은 기억" : "개인 기억") }
                                if let source = store.room(item.roomID) {
                                    Text("· " + store.title(source)).lineLimit(1)
                                }
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("삭제", role: .destructive) { remove(item.id) }
                    }
                }
            } header: { Text("자동 기억 \(items.count)개") }
            footer: { Text("눌러서 내용을 고칠 수 있어요. 기억을 삭제해도 채팅 기록과 프로필에 직접 적은 내용은 남아요.") }
            if !items.isEmpty {
                Button("자동 기억 전체 삭제", role: .destructive) { clear = true }
            }
        }
        .navigationTitle(person.name + "의 기억")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "내용, 분류 검색")
        .sheet(item: $editing) { AIMemoryEditor(entry: $0) }
        .confirmationDialog("이 AI의 자동 기억을 모두 지울까요?", isPresented: $clear, titleVisibility: .visible) {
            Button("기억 \(items.count)개 삭제", role: .destructive) { remove(nil) }
        }
        .alert("기억을 지울 수 없어요", isPresented: .constant(!error.isEmpty)) {
            Button("확인") { error = "" }
        } message: { Text(error) }
    }

    private func remove(_ id: UUID?) {
        do { try store.deleteMemory(for: person.id, id: id) }
        catch { self.error = error.localizedDescription }
    }
}

private struct AIMemoryEditor: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var entry: AIMemory
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("분류", selection: $entry.kind) {
                    ForEach(AIMemoryKind.allCases, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.icon).tag(kind)
                    }
                }
                Section {
                    TextField("기억할 내용", text: $entry.text, axis: .vertical).lineLimit(3...10)
                    if entry.kind == .relationship {
                        Stepper("호감도 변화 \(entry.affinity)", value: $entry.affinity, in: -3...3)
                    }
                } footer: { Text("\(entry.text.count) / 200자 · 수정한 내용은 다음 답장부터 반영돼요.") }
                Button("이 기억 삭제", role: .destructive) {
                    do { try store.deleteMemory(for: entry.owner, id: entry.id); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
            .navigationTitle("기억 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        do { try store.editMemory(entry); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.text.count > 200)
                }
            }
            .alert("기억을 변경할 수 없어요", isPresented: .constant(!error.isEmpty)) {
                Button("확인") { error = "" }
            } message: { Text(error) }
        }
    }
}
