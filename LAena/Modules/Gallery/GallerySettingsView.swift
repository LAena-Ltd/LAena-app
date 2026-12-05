import SwiftUI

/// 갤러리 설정: Mac 연결 · 페르소나 · 내 취향
struct GallerySettingsView: View {
    @Environment(GalleryTaste.self) private var taste
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(TigerHostBrowser.self) private var tiger
    @Environment(GalleryLock.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gallery.blurSensitive") private var blurSensitive = false

    @State private var confirmReset = false
    @State private var confirmClearFavorites = false
    @State private var confirmClearArchive = false
    @State private var videoBytes = GalleryVideoCache.totalBytes
    @State private var directAPIKey = ""
    @State private var directAPIKeyProblem: String?

    var body: some View {
        @Bindable var caption = caption
        @Bindable var archive = archive

        NavigationStack {
            Form {
                Section {
                    LabeledContent("Mac") {
                        switch caption.host {
                        case .searching: Text("찾는 중…")
                        case .notFound: Text("못 찾음").foregroundStyle(.orange)
                        case .found(let name, let url):
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(name)
                                Text(url.host() ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    TextField("직접 주소 (비우면 자동)", text: $caption.manualAddress,
                              prompt: Text("예: 100.101.102.103 (Tailscale)"))
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { relocate() }
                    Button("다시 연결") { relocate() }
                    if !caption.personas.isEmpty {
                        Picker("페르소나", selection: $caption.personaID) {
                            ForEach(caption.personas) { Text($0.name).tag($0.id) }
                        }
                    }
                } header: {
                    Text("이미지 분석 (Mac)")
                } footer: {
                    Text("Mac의 LAena Host › 이미지 분석이 켜져 있어야 합니다. 같은 Wi‑Fi면 자동으로 찾고, 밖에서는 Mac의 Tailscale 주소를 넣으세요. 페르소나와 AI 키는 Mac에서 정합니다.")
                }

                Section {
                    Picker("Gemini 모델", selection: $caption.directModel) {
                        ForEach(GalleryDirectAnalysis.Model.allCases, id: \.self) {
                            Text($0.pickerTitle).tag($0)
                        }
                    }
                    Picker("직접 분석 페르소나", selection: $caption.directPersona) {
                        ForEach(GalleryDirectAnalysis.Persona.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    if caption.directPersona == .custom {
                        TextField("말투와 역할을 입력", text: $caption.directCustomPersona, axis: .vertical)
                            .lineLimit(3...6)
                    }
                    LabeledContent("Gemini API 키", value: caption.hasDirectAPIKey ? "저장됨" : "등록 안 됨")
                    SecureField(caption.hasDirectAPIKey ? "새 Gemini API 키" : "Gemini API 키 입력", text: $directAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("API 키 저장") {
                        if caption.saveDirectAPIKey(directAPIKey) {
                            directAPIKey = ""
                            directAPIKeyProblem = nil
                        } else {
                            directAPIKeyProblem = "키를 저장하지 못했습니다. 키에 공백이 없는지 확인하세요."
                        }
                    }
                    .disabled(directAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if caption.hasDirectAPIKey {
                        Button("저장된 API 키 지우기", role: .destructive) {
                            caption.removeDirectAPIKey()
                            directAPIKey = ""
                            directAPIKeyProblem = caption.hasDirectAPIKey ? "키를 지우지 못했습니다." : nil
                        }
                    }
                    if let directAPIKeyProblem {
                        Text(directAPIKeyProblem).font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("API 직접 분석")
                } footer: {
                    Text("키는 이 iPad의 키체인에 저장됩니다. 그림에서 ‘API 직접 분석’을 요청하면 선택한 이미지가 Gemini로 전송됩니다. API 계정에 사용량이 집계됩니다.")
                }

                Section {
                    Toggle("코멘트를 받으면 자동으로 저장", isOn: $archive.autoSave)
                    Toggle("원본 화질로 저장", isOn: $archive.saveOriginal)
                    LabeledContent("저장된 그림") {
                        Text("\(archive.entries.count)장 · \(ByteCountFormatter.string(fromByteCount: Int64(archive.totalBytes), countStyle: .file))")
                            .monospacedDigit()
                    }
                    Button("분석함 비우기", role: .destructive) { confirmClearArchive = true }
                        .disabled(archive.entries.isEmpty)
                } header: {
                    Text("분석함 (이 iPad)")
                } footer: {
                    Text("AI 코멘트를 받은 그림을 코멘트와 함께 이 iPad에 보관합니다. 갤러리 위쪽 '분석함'에서 인터넷이나 Mac 없이 다시 볼 수 있어요. 원본 화질을 끄면 사이트의 큰 미리보기(보통 1~2MB 이하)로 저장합니다.")
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { lock.isEnabled },
                        set: { on in
                            if on { Task { await lock.turnOn() } } else { lock.turnOff() }
                        })) {
                        Label("\(lock.method.title)로 잠그기", systemImage: lock.method.symbol)
                    }
                    .disabled(lock.isAuthenticating)
                    if lock.isEnabled {
                        Toggle("다른 탭으로 옮기면 바로 잠그기", isOn: Bindable(lock).lockOnLeave)
                        Button("지금 잠그기") {
                            dismiss()
                            lock.lock()
                        }
                    }
                    if let error = lock.lastError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("잠금")
                } footer: {
                    Text(lock.isAvailable
                         ? "갤러리에 들어갈 때 \(lock.method.title)를 묻고, 안 되면 기기 암호로 엽니다. LAena를 나가면 다시 잠기고, 앱 전환 화면에서도 그림을 가립니다. 분석 대기열은 잠겨 있어도 계속 돌아갑니다."
                         : "이 기기에 암호가 설정돼 있지 않아 잠금을 쓸 수 없습니다. 설정 앱 › Face ID 및 암호에서 암호를 먼저 켜 주세요.")
                }

                Section {
                    Toggle("Questionable·Explicit 그림 흐리게", isOn: $blurSensitive)
                    LabeledContent("받아 둔 움짤") {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(videoBytes), countStyle: .file))
                            .monospacedDigit()
                    }
                    Button("움짤 지우기", role: .destructive) {
                        GalleryVideoCache.removeAll()
                        videoBytes = 0
                    }
                    .disabled(videoBytes == 0)
                } header: {
                    Text("보기")
                } footer: {
                    Text("JoyReactor 움짤은 한 번 받아 두고 다시 볼 때 씁니다. \(GalleryVideoCache.limit / 1024 / 1024)MB를 넘으면 오래 안 본 것부터 지워요.")
                }

                Section {
                    let top = taste.topTags(30)
                    if top.isEmpty {
                        Text("아직 없습니다. 그림에 ♥를 누르면 생겨요.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(top, id: \.tag) { item in
                            HStack {
                                Text(item.tag.replacingOccurrences(of: "_", with: " "))
                                Spacer()
                                Text(String(format: "%.1f", item.weight))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .swipeActions {
                                Button("빼기", role: .destructive) { taste.forget(tag: item.tag) }
                            }
                        }
                    }
                    LabeledContent("좋아요한 그림", value: "\(taste.favorites.count)장")
                    LabeledContent("숨긴 그림", value: "\(taste.hidden.count)장")
                    Button("취향 초기화", role: .destructive) { confirmReset = true }
                        .disabled(taste.weights.isEmpty && taste.hidden.isEmpty)
                    Button("좋아요 모두 지우기", role: .destructive) { confirmClearFavorites = true }
                        .disabled(taste.favorites.isEmpty)
                } header: {
                    Text("내 취향 (추천에 쓰는 태그)")
                } footer: {
                    Text("좋아요하면 그 그림의 태그 점수가 오르고, 별로예요를 누르면 내려갑니다. 왼쪽으로 밀면 태그를 뺄 수 있어요. 이 iPad 안에만 저장됩니다.")
                }

                Section {
                    ForEach(GallerySource.allCases) { source in
                        LabeledContent(source.title, value: source.note)
                    }
                } header: {
                    Text("사이트")
                } footer: {
                    Text("JoyReactor는 공식 공개 API가 아니라 사이트가 쓰는 API로 받아서, 사이트가 바뀌면 잠시 안 될 수 있어요. 태그는 영어·러시아어이고 띄어쓰기는 _로 씁니다. 인기는 사이트의 '베스트' 목록입니다.")
                }
            }
            .navigationTitle("갤러리 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
            .confirmationDialog("태그 점수와 숨긴 그림을 모두 지울까요? 좋아요한 그림은 남습니다.",
                                isPresented: $confirmReset, titleVisibility: .visible) {
                Button("취향 초기화", role: .destructive) { taste.resetTaste() }
            }
            .confirmationDialog("분석함의 그림 \(archive.entries.count)장과 코멘트를 이 iPad에서 지울까요? 되돌릴 수 없습니다. (Mac에 저장된 코멘트는 남습니다)",
                                isPresented: $confirmClearArchive, titleVisibility: .visible) {
                Button("분석함 비우기", role: .destructive) { archive.removeAll() }
            }
            .confirmationDialog("좋아요한 그림 \(taste.favorites.count)장을 목록에서 지울까요? 태그 점수는 남습니다.",
                                isPresented: $confirmClearFavorites, titleVisibility: .visible) {
                Button("모두 지우기", role: .destructive) { taste.removeAllFavorites() }
            }
        }
    }

    private func relocate() {
        Task { await caption.locate(using: tiger) }
    }
}
