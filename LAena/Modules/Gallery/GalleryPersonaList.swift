import SwiftUI

/// API 직접 분석·대화에 쓰는 페르소나 목록: 고르기 · 만들기 · 고치기 · 복제 · 지우기 · 순서 바꾸기
struct GalleryPersonaListView: View {
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(\.dismiss) private var dismiss

    @State private var editing: GalleryDirectAnalysis.Persona?

    var body: some View {
        @Bindable var caption = caption
        List {
            Section {
                ForEach(GalleryDirectAnalysis.Persona.builtIns) { persona in
                    row(persona)
                        .swipeActions {
                            Button("복제") { editing = copy(of: persona) }
                                .tint(.indigo)
                        }
                }
            } header: {
                Text("기본")
            }

            Section {
                if caption.directCustomPersonas.isEmpty {
                    Text("아직 없습니다. 오른쪽 위 +로 말투와 역할을 적어 만들어 보세요. 여러 개 만들어 두고 그림마다, 대화 중에도 바꿔 쓸 수 있어요.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(caption.directCustomPersonas) { persona in
                    row(persona)
                        .swipeActions {
                            Button("지우기", role: .destructive) { caption.deleteDirectPersona(persona.id) }
                            Button("고치기") { editing = persona }
                                .tint(.orange)
                            Button("복제") { editing = copy(of: persona) }
                                .tint(.indigo)
                        }
                }
                .onMove { caption.directCustomPersonas.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("내 페르소나")
            } footer: {
                Text("누르면 그 페르소나를 씁니다. 왼쪽으로 밀면 고치기·복제·지우기. 대화 중에는 답을 길게 눌러 다른 페르소나로 다시 받을 수 있어요.")
            }
        }
        .navigationTitle("페르소나")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("완료") { dismiss() }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                EditButton()
                    .disabled(caption.directCustomPersonas.isEmpty)
                Button {
                    editing = .new()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("새 페르소나")
            }
        }
        .sheet(item: $editing) { persona in
            NavigationStack {
                GalleryPersonaEditor(persona: persona) { saved in
                    caption.upsertDirectPersona(saved)
                    caption.directPersonaID = saved.id
                }
            }
        }
    }

    private func row(_ persona: GalleryDirectAnalysis.Persona) -> some View {
        Button {
            caption.directPersonaID = persona.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: caption.directPersonaID == persona.id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(caption.directPersonaID == persona.id ? LAenaModule.gallery.color : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(persona.name).foregroundStyle(.primary)
                    Text(persona.instruction.isEmpty ? "말투 지시 없이 기본으로 설명합니다." : persona.instruction)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func copy(of persona: GalleryDirectAnalysis.Persona) -> GalleryDirectAnalysis.Persona {
        .new(name: "\(persona.name) 복사본", instruction: persona.instruction)
    }
}

/// 페르소나 하나 만들기·고치기
struct GalleryPersonaEditor: View {
    @State var persona: GalleryDirectAnalysis.Persona
    let onSave: (GalleryDirectAnalysis.Persona) -> Void

    @Environment(\.dismiss) private var dismiss

    private var trimmedName: String { persona.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section("이름") {
                TextField("예: 다정한 친구", text: $persona.name)
            }
            Section {
                TextField("예: 오래 알고 지낸 친구처럼 반말로, 그림에서 마음에 드는 부분을 신나게 이야기해 주세요.",
                          text: $persona.instruction, axis: .vertical)
                    .lineLimit(4...12)
            } header: {
                Text("말투와 역할")
            } footer: {
                Text("Gemini에 시스템 지시로 그대로 들어갑니다. 분석과 이어지는 대화 모두에 적용돼요.")
            }
        }
        .navigationTitle(persona.isBuiltIn ? persona.name : (trimmedName.isEmpty ? "새 페르소나" : trimmedName))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("취소") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("저장") {
                    var saved = persona
                    saved.name = trimmedName
                    saved.instruction = persona.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(saved)
                    dismiss()
                }
                .disabled(trimmedName.isEmpty || persona.isBuiltIn)
            }
        }
    }
}
