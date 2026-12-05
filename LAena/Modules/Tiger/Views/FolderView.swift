import SwiftUI

enum PhotoSort: String, CaseIterable, Identifiable {
    case name, newest, oldest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "이름순"
        case .newest: "최신순"
        case .oldest: "오래된순"
        }
    }

    func sorted(_ photos: [PhotoEntry]) -> [PhotoEntry] {
        switch self {
        case .name: photos
        case .newest: photos.sorted { $0.created > $1.created }
        case .oldest: photos.sorted { $0.created < $1.created }
        }
    }
}

private struct ViewerSession: Identifiable {
    let id = UUID()
}

private struct DragSelection {
    var anchor: Int
    var adding: Bool
    var base: Set<String>
}

/// 폴더 한 개: 하위 폴더 카드 + 사진 그리드 + 선택 모드
struct FolderView: View {
    let client: HostClient
    let path: String

    @Environment(SavedStore.self) private var store
    @Environment(SaveCoordinator.self) private var saver

    @State private var listing: FolderListing?
    @State private var photos: [PhotoEntry] = []
    @State private var loadFailed = false

    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var drag: DragSelection?
    @State private var gridWidth: CGFloat = 0

    @State private var viewer: ViewerSession?
    @State private var viewerPhotoID = ""

    @AppStorage("gridColumns") private var columns = 5
    @AppStorage("photoSort") private var sort: PhotoSort = .name
    /// 하위 폴더 카드 접기 (사진을 바로 보고 싶을 때)
    @AppStorage("folderCardsCollapsed") private var foldersCollapsed = false

    @Namespace private var zoomNamespace

    private let spacing: CGFloat = 2

    private var thumbSize: Int {
        switch columns {
        case ...3: 768
        case 4...5: 512
        default: 384
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
            }
            .scrollDisabled(drag != nil)
            .contentMargins(.bottom, isSelecting ? 96 : 0, for: .scrollContent)
            .simultaneousGesture(pinchToResize)
            .onChange(of: viewerPhotoID) { _, id in
                // 뷰어에서 넘긴 사진이 그리드에서도 보이게 해서 닫을 때 제자리로 줌 아웃되도록
                if viewer != nil { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .navigationTitle(listing?.name ?? "")
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbarContent }
        .overlay(alignment: .bottom) {
            if isSelecting {
                SelectionBar(count: selection.count) { destination in
                    save(selectedPhotos, to: destination)
                }
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: isSelecting)
        .sensoryFeedback(.selection, trigger: selection.count) { _, _ in drag != nil }
        .fullScreenCover(item: $viewer) { _ in
            PhotoViewer(
                client: client,
                photos: photos,
                currentID: $viewerPhotoID,
                thumbSize: thumbSize,
                onSave: { photo, destination in save([photo], to: destination) }
            )
            .navigationTransition(.zoom(sourceID: viewerPhotoID, in: zoomNamespace))
        }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: sort) { _, newSort in
            photos = newSort.sorted(listing?.photos ?? [])
        }
    }

    // MARK: 내용

    @ViewBuilder
    private var content: some View {
        if let listing {
            VStack(alignment: .leading, spacing: 24) {
                if !listing.folders.isEmpty {
                    folderSection(listing.folders)
                }

                if photos.isEmpty {
                    if listing.folders.isEmpty {
                        ContentUnavailableView("사진 없음", systemImage: "photo", description: Text("이 폴더에는 사진이 없습니다."))
                            .padding(.top, 80)
                    }
                } else {
                    photoGrid
                    Text("사진 \(photos.count)장")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)
                }
            }
        } else if loadFailed {
            ContentUnavailableView {
                Label("불러올 수 없음", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Mac과의 연결을 확인해 주세요.")
            } actions: {
                Button("다시 시도") { Task { await load() } }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 120)
        } else {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.top, 160)
        }
    }

    private func folderSection(_ folders: [FolderEntry]) -> some View {
        // 사진이 없는 폴더에서는 접어 두지 않음 (빈 화면이 되므로)
        let collapsed = foldersCollapsed && !photos.isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) { foldersCollapsed.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text("폴더")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(folders.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(photos.isEmpty)
            .accessibilityLabel(collapsed ? "폴더 \(folders.count)개 펼치기" : "폴더 접기")
            .padding(.horizontal, 20)

            if !collapsed {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 16)], spacing: 18) {
                    ForEach(folders) { folder in
                        NavigationLink(value: folder) {
                            FolderCard(folder: folder, client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, 8)
    }

    private func isSaved(_ photo: PhotoEntry) -> Bool {
        if store.isSaved(host: client.name, path: photo.path) { return true }
        guard let legacy = client.legacyPath(photo.path) else { return false }
        return store.isSaved(host: client.name, path: legacy)
    }

    private var photoGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: spacing) {
            ForEach(photos) { photo in
                PhotoTile(
                    url: client.thumbURL(photo.path, size: thumbSize),
                    isRaw: photo.isRaw,
                    isSelecting: isSelecting,
                    isSelected: selection.contains(photo.id),
                    isSaved: isSaved(photo)
                )
                .id(photo.id)
                .matchedTransitionSource(id: photo.id, in: zoomNamespace)
                .onTapGesture { tap(photo) }
                .contextMenu {
                    if !isSelecting { contextMenu(for: photo) }
                } preview: {
                    RemoteImage(url: client.thumbURL(photo.path, size: thumbSize), contentMode: .fit)
                        .frame(width: 360, height: 360)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .gesture(PanSelectGesture(
            isEnabled: isSelecting,
            onBegan: beginDrag,
            onChanged: continueDrag,
            onEnded: { drag = nil }
        ))
    }

    @ViewBuilder
    private func contextMenu(for photo: PhotoEntry) -> some View {
        ForEach(SaveDestination.allCases) { destination in
            Button {
                save([photo], to: destination)
            } label: {
                Label(destination.title, systemImage: destination.systemImage)
            }
        }
        Divider()
        Button {
            isSelecting = true
            selection = [photo.id]
        } label: {
            Label("선택", systemImage: "checkmark.circle")
        }
    }

    // MARK: 툴바

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isSelecting {
                Button(allSelected ? "모두 해제" : "모두 선택") {
                    selection = allSelected ? [] : Set(photos.map(\.id))
                }
                .disabled(photos.isEmpty)
                Button("취소") { endSelection() }
                    .fontWeight(.semibold)
            } else {
                Menu {
                    Picker("정렬", selection: $sort) {
                        ForEach(PhotoSort.allCases) { Text($0.title).tag($0) }
                    }
                    Section("보기") {
                        Button {
                            withAnimation(.snappy) { columns = max(2, columns - 1) }
                        } label: {
                            Label("크게", systemImage: "plus.magnifyingglass")
                        }
                        .disabled(columns <= 2)
                        Button {
                            withAnimation(.snappy) { columns = min(9, columns + 1) }
                        } label: {
                            Label("작게", systemImage: "minus.magnifyingglass")
                        }
                        .disabled(columns >= 9)
                    }
                } label: {
                    Label("보기 옵션", systemImage: "ellipsis")
                }
                Button("선택") { isSelecting = true }
                    .disabled(photos.isEmpty)
            }
        }
    }

    // MARK: 동작

    private var allSelected: Bool {
        !photos.isEmpty && selection.count == photos.count
    }

    private var selectedPhotos: [PhotoEntry] {
        photos.filter { selection.contains($0.id) }
    }

    private func load() async {
        do {
            let result = try await client.list(path)
            listing = result
            photos = sort.sorted(result.photos)
            selection.formIntersection(Set(result.photos.map(\.id)))
            loadFailed = false
        } catch is CancellationError {
        } catch {
            if listing == nil { loadFailed = true }
        }
    }

    private func tap(_ photo: PhotoEntry) {
        if isSelecting {
            if selection.contains(photo.id) {
                selection.remove(photo.id)
            } else {
                selection.insert(photo.id)
            }
        } else {
            viewerPhotoID = photo.id
            viewer = ViewerSession()
        }
    }

    private func endSelection() {
        isSelecting = false
        selection = []
        drag = nil
    }

    private func save(_ items: [PhotoEntry], to destination: SaveDestination) {
        guard !items.isEmpty else { return }
        let folderName = listing?.name ?? client.name
        Task {
            let ok = await saver.save(items, from: client, folderName: folderName, to: destination, store: store)
            if ok, isSelecting { endSelection() }
        }
    }

    private var pinchToResize: some Gesture {
        MagnifyGesture()
            .onEnded { value in
                guard !isSelecting else { return }
                withAnimation(.snappy) {
                    if value.magnification > 1.15 {
                        columns = max(2, columns - 1)
                    } else if value.magnification < 0.87 {
                        columns = min(9, columns + 1)
                    }
                }
            }
    }

    // MARK: 끌어서 선택

    /// 그리드가 균일하므로 좌표로 바로 인덱스를 계산합니다.
    private func index(at point: CGPoint) -> Int? {
        guard gridWidth > 0, point.y >= 0 else { return nil }
        let side = (gridWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let pitch = side + spacing
        let x = min(max(point.x, 0), gridWidth - 1)
        let column = min(Int(x / pitch), columns - 1)
        let row = Int(point.y / pitch)
        let index = row * columns + column
        return index < photos.count ? index : nil
    }

    private func beginDrag(at point: CGPoint) {
        guard let index = index(at: point) else { return }
        let id = photos[index].id
        drag = DragSelection(anchor: index, adding: !selection.contains(id), base: selection)
        continueDrag(to: point)
    }

    private func continueDrag(to point: CGPoint) {
        guard let drag, let index = index(at: point) else { return }
        var next = drag.base
        let range = min(drag.anchor, index)...max(drag.anchor, index)
        for i in range {
            if drag.adding { next.insert(photos[i].id) } else { next.remove(photos[i].id) }
        }
        if next != selection { selection = next }
    }
}

// MARK: - 하단 선택 바

struct SelectionBar: View {
    let count: Int
    let onSave: (SaveDestination) -> Void

    var body: some View {
        HStack(spacing: 16) {
            Text(count == 0 ? "사진 선택" : "\(count)장 선택됨")
                .font(.headline)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy, value: count)
                .padding(.leading, 18)

            Menu {
                ForEach(SaveDestination.allCases) { destination in
                    Button {
                        onSave(destination)
                    } label: {
                        Label(destination.title, systemImage: destination.systemImage)
                    }
                }
            } label: {
                Label("iPad에 저장", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(count == 0 ? Color.gray : Color.accentColor))
            }
            .disabled(count == 0)
        }
        .padding(6)
        .glassBackground(in: Capsule())
    }
}
