import SwiftUI

/// 갤러리 설정: Mac 연결 · 페르소나 · 내 취향
struct GallerySettingsView: View {
    @Environment(GalleryTaste.self) private var taste
    @Environment(GalleryCaptionClient.self) private var caption
    @Environment(GalleryArchive.self) private var archive
    @Environment(TigerHostBrowser.self) private var tiger
    @Environment(\.dismiss) private var dismiss
    @AppStorage("gallery.blurSensitive") private var blurSensitive = false

    @State private var confirmReset = false
    @State private var confirmClearFavorites = false
    @State private var confirmClearArchive = false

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

                Section("보기") {
                    Toggle("Questionable·Explicit 그림 흐리게", isOn: $blurSensitive)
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

                Section("사이트") {
                    ForEach(GallerySource.allCases) { source in
                        LabeledContent(source.title, value: source.note)
                    }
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
