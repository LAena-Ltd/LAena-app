import SwiftUI
import PhotosUI
import ImageIO

/// 채팅 사진과 프로필 사진에 같은 세 가지 가져오기 경로를 사용한다.
struct AIPhotoMenu<LabelView: View>: View {
    @Binding var data: Data?
    var avatar = false
    @ViewBuilder let label: () -> LabelView
    @State private var library = false
    @State private var file = false
    @State private var tiger = false
    @State private var selection: PhotosPickerItem?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        Menu {
            Button("사진 보관함", systemImage: "photo.on.rectangle") { library = true }
            Button("파일에서 선택", systemImage: "folder") { file = true }
            Button("Tiger에서 선택", systemImage: "macbook") { tiger = true }
        } label: {
            if loading { ProgressView() } else { label() }
        }
        .disabled(loading)
        .photosPicker(isPresented: $library, selection: $selection, matching: .images)
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            load {
                guard let bytes = try await item.loadTransferable(type: Data.self) else { throw AIChatFailure.photo }
                return bytes
            }
        }
        .fileImporter(isPresented: $file, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                load {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url, options: .mappedIfSafe)
                }
            case .failure: failed = true
            }
        }
        .sheet(isPresented: $tiger) {
            AITigerPicker { client, photo in
                tiger = false
                load { try await client.data(from: client.previewURL(photo.path, size: 1600)) }
            }
        }
        .alert("사진을 가져오지 못했어요", isPresented: $failed) {
            Button("확인") {}
        } message: {
            Text("이미지 형식과 파일 접근 권한, 연결 상태를 확인해 주세요.")
        }
    }

    private func load(_ fetch: @escaping @Sendable () async throws -> Data) {
        loading = true
        let size = avatar ? 480 : 1600
        Task {
            defer { loading = false }
            do {
                data = try await Task.detached(priority: .userInitiated) {
                    let bytes = try await fetch()
                    return try GalleryDirectAnalysis.jpeg(source: CGImageSourceCreateWithData(bytes as CFData, nil),
                                                          maxPixel: size)
                }.value
            } catch { failed = true }
        }
    }
}

private struct AITigerPicker: View {
    @Environment(TigerHostBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @State private var connection = ConnectionModel()
    @State private var manual = false
    @AppStorage("lastHostID") private var previous = ""
    let pick: (HostClient, PhotoEntry) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("사진을 공유하는 Mac") {
                    ForEach(browser.hosts) { host in
                        Button(host.name, systemImage: "desktopcomputer") { connection.connect(to: host) {} }
                    }
                    if browser.hosts.isEmpty {
                        Text("같은 Wi-Fi에 연결하고 Mac에서 LAena Host의 사진 공유를 켜 주세요.")
                            .foregroundStyle(.secondary)
                        Button("다시 찾기", systemImage: "arrow.clockwise") { browser.restart() }
                    }
                    Button("주소로 연결", systemImage: "network") { manual = true }
                }
                switch connection.phase {
                case .idle: EmptyView()
                case .connecting(let name): ProgressView("\(name) 연결 중")
                case .failed(let reason): Text(reason).foregroundStyle(.secondary)
                case .connected:
                    if let client = connection.client {
                        Section(client.name) {
                            ForEach(connection.roots) { root in
                                NavigationLink {
                                    AITigerFolder(client: client, name: root.name, path: root.path, pick: pick)
                                } label: {
                                    Label(root.name, systemImage: "folder").badge(root.photoCount)
                                }
                            }
                            if connection.roots.isEmpty { Text("공유 중인 폴더가 없어요.") }
                        }
                    }
                }
            }
            .navigationTitle("Tiger 사진")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } } }
            .sheet(isPresented: $manual) {
                ManualConnectSheet { url in connection.connect(to: .manual(url)) {} }
            }
            .task {
                browser.start()
                if previous.hasPrefix("http"), let url = URL(string: previous) { connection.connect(to: .manual(url)) {} }
            }
            .onChange(of: browser.hosts, initial: true) { _, hosts in
                if connection.phase == .idle, let host = hosts.first(where: { $0.id == previous }) {
                    connection.connect(to: host) {}
                }
            }
        }
    }
}

private struct AITigerFolder: View {
    let client: HostClient
    let name: String
    let path: String
    let pick: (HostClient, PhotoEntry) -> Void
    @State private var listing: FolderListing?
    @State private var failed = false

    var body: some View {
        ScrollView {
            if let listing {
                LazyVStack(spacing: 14) {
                    ForEach(listing.folders) { folder in
                        NavigationLink {
                            AITigerFolder(client: client, name: folder.name, path: folder.path, pick: pick)
                        } label: {
                            HStack {
                                Label(folder.name, systemImage: "folder")
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.padding(.vertical, 5)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 4)], spacing: 4) {
                        ForEach(listing.photos) { photo in
                            Button { pick(client, photo) } label: {
                                PhotoTile(url: client.thumbURL(photo.path, size: 360), isRaw: photo.isRaw,
                                          isSelecting: false, isSelected: false, isSaved: false)
                            }
                            .accessibilityLabel(photo.name)
                        }
                    }
                    if listing.folders.isEmpty && listing.photos.isEmpty {
                        ContentUnavailableView("빈 폴더", systemImage: "folder")
                    }
                }.padding()
            } else if failed {
                Button("폴더 다시 불러오기") { Task { await load() } }
            } else { ProgressView().padding() }
        }
        .navigationTitle(name)
        .task { await load() }
    }

    private func load() async {
        failed = false
        do { listing = try await client.list(path) } catch { failed = true }
    }
}

struct AIPhoto: Identifiable { let id: UUID }

struct AIPhotoViewer: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let photo: AIPhoto

    var body: some View {
        let url = AITurn.file(photo.id, at: store.directory)
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image = UIImage(contentsOfFile: url.path) {
                    DAZoomableImage(image: image)
                } else {
                    ContentUnavailableView("사진을 열 수 없어요", systemImage: "photo")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { ShareLink(item: url) }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct AIPhotoGrid: View {
    @Environment(AIChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: AIPhoto?
    let room: AIRoom

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 4)], spacing: 4) {
                    ForEach(room.messages.compactMap(\.photo).reversed(), id: \.self) { id in
                        Button { selected = AIPhoto(id: id) } label: {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .overlay { AILocalImage(id: id, size: 360).scaledToFill() }.clipped()
                        }
                        .accessibilityLabel("사진 크게 보기")
                    }
                }.padding()
            }
            .navigationTitle("채팅방 사진")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
            .fullScreenCover(item: $selected) { AIPhotoViewer(photo: $0) }
        }
    }
}

struct AILocalImage: View {
    @Environment(AIChatStore.self) private var store
    let id: UUID
    let size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() }
            else { Image(systemName: "photo").resizable().foregroundStyle(.tertiary) }
        }
        .task(id: id) {
            image = nil
            let url = AITurn.file(id, at: store.directory)
            let thumb = await UIImage(contentsOfFile: url.path)?.byPreparingThumbnail(ofSize: CGSize(width: size, height: size))
            if !Task.isCancelled { image = thumb }
        }
    }
}
