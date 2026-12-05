import SwiftUI

/// 이미지 분석 화면 안의 페르소나 설정: AI 키 · 모델 · 페르소나 목록 · 마지막 결과
struct PersonaSettingsSections: View {
    @Environment(CaptionHostController.self) private var caption

    var body: some View {
        @Bindable var caption = caption

        Section {
            ForEach(PersonaProvider.allCases, id: \.self) { provider in
                KeyRow(provider: provider)
            }
            LabeledContent("Gemini 모델") {
                TextField("Gemini 모델", text: $caption.geminiModel, prompt: Text("gemini-flash-latest"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
            }
            LabeledContent("Grok 모델") {
                TextField("Grok 모델", text: $caption.grokModel, prompt: Text("비우면 자동 (빠른 모델)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
            }
        } header: {
            Text("페르소나 · AI")
        } footer: {
            Text("안전 등급(s)은 Gemini, 수영복·노출(q)과 노골적(e)은 Grok이 다듬습니다. 한쪽이 거부하면 다른 쪽에 한 번 묻고, 둘 다 거부하면 영어 캡션을 그대로 보여 줍니다. AI에는 이미지가 아니라 영어 설명 글만 보냅니다. 키는 이 Mac의 키체인에 저장됩니다.")
        }

        Section {
            ForEach($caption.personas) { $persona in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("이름", text: $persona.name, prompt: Text("이름"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                        Picker("AI", selection: $persona.provider) {
                            Text("자동 (등급별)").tag(PersonaProvider?.none)
                            ForEach(PersonaProvider.allCases, id: \.self) { provider in
                                Text(provider.title).tag(PersonaProvider?.some(provider))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 160)
                        Spacer()
                        Text(persona.id)
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .textSelection(.enabled)
                        Button(role: .destructive) {
                            caption.removePersona(persona.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(caption.personas.count <= 1)
                    }
                    TextEditor(text: $persona.style)
                        .font(.callout)
                        .frame(minHeight: 54)
                        .overlay(alignment: .topLeading) {
                            if persona.style.isEmpty {
                                Text("말투·성격 (예: 장난스러운 반말, 그림을 보고 수줍게 감탄하는 친구)")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 1)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .padding(.vertical, 4)
            }
            Button("페르소나 추가") { caption.addPersona() }
        } header: {
            Text("페르소나")
        } footer: {
            Text("말투를 고치면 그 페르소나의 저장된 코멘트는 새로 만들어집니다.")
        }

        if let result = caption.lastPersonaResult {
            Section("마지막 코멘트") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(header(for: result))
                        .font(.caption)
                        .foregroundStyle(result.refused ? .orange : .secondary)
                    Text(result.text)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func header(for result: PersonaResult) -> String {
        let who = caption.personas.first { $0.id == result.persona }?.name ?? result.persona
        let by = result.refused ? "거부됨 · 영어 캡션 표시" : (result.provider?.title ?? "")
        return "\(who) · \(by) · \(String(format: "%.1f", result.seconds))초\(result.cached ? " (저장됨)" : "")"
    }
}

/// API 키 한 줄: 상태 · 입력 · 연결 확인
private struct KeyRow: View {
    let provider: PersonaProvider
    @Environment(CaptionHostController.self) private var caption
    @State private var draft = ""

    var body: some View {
        let hasKey = caption.keyStatus[provider] == true
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: hasKey ? "key.fill" : "key")
                    .foregroundStyle(hasKey ? Color.green : Color.secondary)
                Text(provider.title)
                    .frame(width: 60, alignment: .leading)
                SecureField("\(provider.title) API 키", text: $draft, prompt: Text(hasKey ? "저장됨 · 바꾸려면 새 키 입력" : "API 키"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("저장", action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                if hasKey {
                    Button("연결 확인") { caption.test(provider) }
                    Button("삭제") { caption.removeKey(for: provider) }
                }
            }
            if let result = caption.testResult[provider] {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(result.hasPrefix("실패") ? .red : .secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }

    private func save() {
        caption.setKey(draft, for: provider)
        draft = ""
    }
}
