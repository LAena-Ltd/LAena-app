import SwiftUI

/// LAena 설정: 공통 설정 + 각 모듈 설정 모음
struct LAenaSettingsView: View {
    @AppStorage(LAenaAppearance.storageKey) private var appearance: LAenaAppearance = .dark

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        LAenaMark(height: 52)
                        LAenaWordmark(height: 22)
                        Text("버전 \(Self.version) · 앱 \(LAenaModule.all.count)개 포함")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }

                Section {
                    NavigationLink {
                        LAenaWhatsNewView()
                    } label: {
                        Label("새로운 기능", systemImage: "sparkles")
                    }
                }

                Section("화면") {
                    Picker("테마", selection: $appearance) {
                        ForEach(LAenaAppearance.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }

                Section("앱") {
                    NavigationLink {
                        PadDeskSettingsForm()
                            .navigationTitle("PadDesk")
                    } label: {
                        moduleRow(.padDesk)
                    }
                    NavigationLink {
                        TigerSettingsForm()
                            .navigationTitle("Tiger")
                    } label: {
                        moduleRow(.tiger)
                    }
                    NavigationLink {
                        AISettings()
                    } label: {
                        moduleRow(.ai)
                    }
                }

                Section {
                    Label {
                        Text("Mac에서 **LAena Host** 하나만 켜 두면 원격 화면과 사진 공유를 모두 쓸 수 있습니다. 예전 PadDesk Host·Tiger connect Host와도 그대로 연결됩니다.")
                    } icon: {
                        Image(systemName: "macmini")
                            .foregroundStyle(.secondary)
                    }
                    Label {
                        Text("Windows PC는 `PadDesk Host.exe`로 원격 화면을 쓸 수 있습니다.")
                    } icon: {
                        Image(systemName: "pc")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("내 컴퓨터 준비")
                }
                .font(.subheadline)

                Section {
                    Label {
                        Text("무료 Apple ID로 설치한 앱은 7일마다 Xcode로 다시 설치해야 하고, 동시에 3개까지만 설치할 수 있습니다. LAena는 여러 앱을 하나로 합쳐 설치 자리를 하나만 씁니다.")
                    } icon: {
                        Image(systemName: "square.stack.3d.up")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("왜 하나로 합쳤나요")
                }
                .font(.subheadline)
            }
            .navigationTitle("설정")
        }
    }

    private func moduleRow(_ module: LAenaModule) -> some View {
        HStack(spacing: 14) {
            ModuleIcon(module: module, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(module.name)
                Text(module.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(LAenaChangelog.currentVersion) (\(build))"
    }
}

// MARK: - Tiger 설정

/// Tiger는 대부분의 설정이 화면 안(그리드 메뉴)에 있어서 여기에는 보관 관련 항목만 둡니다.
struct TigerSettingsForm: View {
    @Environment(SavedStore.self) private var savedStore
    @AppStorage("gridColumns") private var columns = 5
    @AppStorage("photoSort") private var sort: PhotoSort = .name
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section("사진 보기") {
                Picker("정렬", selection: $sort) {
                    ForEach(PhotoSort.allCases) { Text($0.title).tag($0) }
                }
                Stepper("한 줄에 \(columns)장", value: $columns, in: 2...9)
            }

            Section {
                Button {
                    openFilesApp()
                } label: {
                    Label("파일 앱에서 보기", systemImage: "folder")
                }
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("'가져옴' 표시 지우기", systemImage: "checkmark.circle.badge.xmark")
                }
                .disabled(savedStore.keys.isEmpty)
            } header: {
                Text("가져온 사진")
            } footer: {
                Text("파일 앱으로 저장한 사진은 '나의 iPad › LAena › Tiger'에 있습니다. 표시를 지워도 이미 저장한 사진은 그대로 남습니다.")
            }
        }
        .confirmationDialog("가져온 사진 \(savedStore.keys.count)장의 표시를 지울까요?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("표시 지우기", role: .destructive) { savedStore.clear() }
        }
    }

    private func openFilesApp() {
        let documents = SaveCoordinator.documentsURL
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        if let url = URL(string: "shareddocuments://" + documents.path) {
            UIApplication.shared.open(url)
        }
    }
}
