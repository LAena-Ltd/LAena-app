import SwiftUI

struct AITrashView: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var purge: AITrashItem?
    @State private var error = ""
    @State private var restored = ""
    var modal = false

    private var disabled: [AIProfile] {
        store.archive.profiles.filter {
            guard let key = $0.builtInKey else { return false }
            return store.archive.disabledBuiltIns?.contains(key) == true
        }
    }

    private func perform(_ name: String, _ operation: () throws -> Void) {
        do {
            try operation()
            restored = name
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        List {
            if !restored.isEmpty {
                Label(restored, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).accessibilityAddTraits(.isStaticText)
            }
            Section {
                if store.trash.isEmpty {
                    ContentUnavailableView("휴지통이 비어 있어요", systemImage: "trash",
                                           description: Text("앞으로 삭제한 AI와 채팅방이 여기에 보관돼요."))
                }
                ForEach(store.trash) { entry in
                    item(entry)
                }
            } header: {
                Text("휴지통 · \(store.trash.count)")
            } footer: {
                Text("영구 삭제하기 전까지 이 기기에 보관해요. AI를 복구하면 프로필, 사진, 기억과 개인 채팅방이 돌아와요. 퇴장 후 대화가 이어진 단체방에는 직접 다시 초대해 주세요.")
            }
            if !disabled.isEmpty {
                Section {
                    ForEach(disabled) { person in
                        HStack {
                            account(person)
                            Spacer()
                            Button("다시 켜기") {
                                guard let key = person.builtInKey else { return }
                                perform("\(person.name) 계정을 다시 켰어요.") {
                                    try store.setEnabled(true, keys: [key])
                                }
                            }.buttonStyle(.bordered)
                        }
                    }
                } header: { Text("꺼져 있는 AI") }
                footer: { Text("다시 켜면 숨겨진 계정과 채팅방을 그대로 사용할 수 있어요.") }
            }
            let originals = store.recoverableDefaults
            if !originals.isEmpty {
                Section {
                    ForEach(originals, id: \.builtInKey) { person in
                        HStack {
                            account(person)
                            Spacer()
                            Button("기본값 복원") {
                                guard let key = person.builtInKey else { return }
                                perform("\(person.name) 기본 프로필을 추가했어요.") {
                                    try store.resetDefault(key)
                                }
                            }.buttonStyle(.bordered)
                        }
                    }
                } header: { Text("삭제된 기본 캐릭터") }
                footer: { Text("원래 제공된 프로필만 다시 만들 수 있어요. 영구 삭제된 대화, 사진, 편집 내용과 기억은 돌아오지 않아요.") }
            }
        }
        .navigationTitle("휴지통 및 복구")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if modal { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .alert("영구 삭제할까요?", isPresented: Binding(get: { purge != nil }, set: { if !$0 { purge = nil } }),
               presenting: purge) { entry in
            Button("취소", role: .cancel) {}
            Button("영구 삭제", role: .destructive) {
                perform("") { try store.purgeTrash(entry.id) }
            }
        } message: { entry in
            Text("‘\(entry.name)’ 및 함께 보관한 대화, 사진, 저장본과 기억을 삭제해요. 이 작업은 되돌릴 수 없어요.")
        }
        .alert("변경할 수 없어요", isPresented: .constant(!error.isEmpty)) {
            Button("확인") { error = "" }
        } message: { Text(error) }
    }

    private func account(_ person: AIProfile) -> some View {
        HStack {
            AIAvatar(profile: person, size: 38)
            VStack(alignment: .leading) {
                Text(person.name).font(.headline)
                Text(person.mention).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func item(_ entry: AITrashItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let person = entry.profile {
                account(person)
            } else {
                Label(entry.name, systemImage: "bubble.left.and.bubble.right").font(.headline)
            }
            let count = entry.rooms.reduce(0) { $0 + $1.messages.count }
            Text("\(entry.profile == nil ? "채팅방" : "AI 계정") · 방 \(entry.rooms.count)개 · 메시지 \(count)개")
                .font(.subheadline).foregroundStyle(.secondary)
            if let person = entry.profile, store.availableHandle(person.handle) != person.handle {
                Text("같은 계정이 있어 @\(store.availableHandle(person.handle))로 복구돼요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(entry.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("복구") {
                    perform("‘\(entry.name)’ 복구 완료") { try store.restoreTrash(entry.id) }
                }.buttonStyle(.borderedProminent)
                Menu {
                    Button("영구 삭제", systemImage: "trash", role: .destructive) { purge = entry }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 40, height: 40)
                }.buttonStyle(.borderless).accessibilityLabel("추가 옵션")
            }
        }.padding(.vertical, 5)
    }
}
