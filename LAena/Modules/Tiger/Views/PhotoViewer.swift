import SwiftUI
import UIKit

/// 전체 화면 갤러리: 좌우로 넘기기, 핀치/더블탭 확대, 탭으로 UI 숨기기,
/// 아래로 쓸어서 닫기(줌 트랜지션), 하단 필름스트립, 정보 시트.
struct PhotoViewer: View {
    let client: HostClient
    let photos: [PhotoEntry]
    @Binding var currentID: String
    let thumbSize: Int
    let onSave: (PhotoEntry, SaveDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(SavedStore.self) private var store
    @Environment(GalleryMine.self) private var mine
    @Environment(LAenaRouter.self) private var router
    @State private var chromeVisible = true
    @State private var showInfo = false
    @State private var sendingToGallery = false
    @State private var galleryProblem: String?

    private var currentIndex: Int {
        photos.firstIndex { $0.id == currentID } ?? 0
    }

    private var current: PhotoEntry? {
        photos.isEmpty ? nil : photos[currentIndex]
    }

    var body: some View {
        ZStack {
            (chromeVisible ? Color(.systemBackground) : Color.black)
                .ignoresSafeArea()

            TabView(selection: $currentID) {
                ForEach(photos) { photo in
                    PhotoPage(photo: photo, client: client, thumbSize: thumbSize) {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
                    }
                    .tag(photo.id)
                    .ignoresSafeArea()
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if chromeVisible, let current {
                topBar(current)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if chromeVisible, photos.count > 1 {
                Filmstrip(photos: photos, client: client, currentID: $currentID)
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!chromeVisible)
        .alert("Gallery로 보내지 못했습니다", isPresented: Binding(get: { galleryProblem != nil },
                                                             set: { if !$0 { galleryProblem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(galleryProblem ?? "")
        }
        .sheet(isPresented: $showInfo) {
            if let current {
                PhotoInfoSheet(photo: current, client: client)
                    .presentationDetents([.medium, .large])
            }
        }
        .onChange(of: currentID, initial: true) { _, _ in prefetchNeighbors() }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.space) { withAnimation { chromeVisible.toggle() }; return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func topBar(_ photo: PhotoEntry) -> some View {
        HStack(spacing: 12) {
            CircleButton(systemImage: "xmark", label: "닫기") { dismiss() }

            Spacer(minLength: 8)

            VStack(spacing: 1) {
                Text(photo.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(photo.created.formatted(date: .abbreviated, time: .shortened)) · \(currentIndex + 1)/\(photos.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .glassBackground(in: Capsule())

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                // 이 사진을 Gallery의 '내 사진'으로 보내 Gemini로 분석하고 대화
                if sendingToGallery {
                    ProgressView()
                        .frame(width: 44, height: 44)
                        .glassBackground(in: Circle())
                } else {
                    CircleButton(systemImage: "sparkles", label: "Gallery에서 분석") { sendToGallery(photo) }
                }
                CircleButton(systemImage: "info", label: "정보") { showInfo = true }

                Menu {
                    ForEach(SaveDestination.allCases) { destination in
                        Button {
                            onSave(photo, destination)
                        } label: {
                            Label(destination.title, systemImage: destination.systemImage)
                        }
                    }
                } label: {
                    Image(systemName: store.isSaved(host: client.name, path: photo.path) ? "checkmark.circle" : "square.and.arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .glassBackground(in: Circle(), interactive: true)
                }
                .accessibilityLabel("저장")
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    /// Mac이 만든 큰 미리보기 JPEG(긴 변 2732px, RAW도 JPEG로)를 받아 내 사진에 넣고 Gallery에서 엶
    private func sendToGallery(_ photo: PhotoEntry) {
        guard !sendingToGallery else { return }
        sendingToGallery = true
        Task {
            defer { sendingToGallery = false }
            do {
                let data = try await client.data(from: client.previewURL(photo.path))
                let post = try mine.add(data, title: photo.name, origin: "tiger")
                dismiss()
                router.openInGallery(post)
            } catch {
                galleryProblem = "Mac에서 사진을 받지 못했습니다. (\(error.localizedDescription))"
            }
        }
    }

    private func step(_ delta: Int) {
        let next = currentIndex + delta
        guard photos.indices.contains(next) else { return }
        withAnimation { currentID = photos[next].id }
    }

    private func prefetchNeighbors() {
        let urls = [currentIndex - 1, currentIndex + 1, currentIndex + 2]
            .filter { photos.indices.contains($0) }
            .map { client.previewURL(photos[$0].path) }
        ImageLoader.prefetch(urls)
    }
}

private struct CircleButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .glassBackground(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - 한 장

private struct PhotoPage: View {
    let photo: PhotoEntry
    let client: HostClient
    let thumbSize: Int
    let onTap: () -> Void

    @State private var image: UIImage?

    private var thumbURL: URL { client.thumbURL(photo.path, size: thumbSize) }
    private var previewURL: URL { client.previewURL(photo.path) }

    var body: some View {
        let shown = image ?? ImageLoader.cached(previewURL) ?? ImageLoader.cached(thumbURL)
        ZoomableImageView(image: shown, onSingleTap: onTap)
            .overlay {
                if shown == nil { ProgressView().controlSize(.large) }
            }
            .task(id: photo.id) {
                if let full = ImageLoader.cached(previewURL) {
                    image = full
                    return
                }
                // 썸네일을 먼저 보여주고 고해상도로 교체
                if image == nil { image = await ImageLoader.load(thumbURL) }
                if let full = await ImageLoader.load(previewURL) { image = full }
            }
    }
}

// MARK: - 필름스트립

private struct Filmstrip: View {
    let photos: [PhotoEntry]
    let client: HostClient
    @Binding var currentID: String

    private let height: CGFloat = 48

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 2) {
                        ForEach(photos) { photo in
                            let isCurrent = photo.id == currentID
                            RemoteImage(url: client.thumbURL(photo.path, size: 256))
                                .frame(width: isCurrent ? height * 1.1 : height * 0.68, height: height)
                                .clipShape(RoundedRectangle(cornerRadius: isCurrent ? 5 : 2, style: .continuous))
                                .padding(.horizontal, isCurrent ? 6 : 0)
                                .id(photo.id)
                                .onTapGesture { currentID = photo.id }
                        }
                    }
                    .animation(.snappy(duration: 0.25), value: currentID)
                }
                .contentMargins(.horizontal, max(0, geometry.size.width / 2 - height * 0.55), for: .scrollContent)
                .onAppear { proxy.scrollTo(currentID, anchor: .center) }
                .onChange(of: currentID) { _, id in
                    withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(height: height)
        .padding(.vertical, 8)
        .glassBackground(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: 720)
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }
}

// MARK: - 정보

private struct PhotoInfoSheet: View {
    let photo: PhotoEntry
    let client: HostClient
    @State private var meta: PhotoMeta?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("파일 이름", value: photo.name)
                    LabeledContent("크기", value: ByteCountFormatter.string(fromByteCount: photo.size, countStyle: .file))
                    if let w = meta?.width, let h = meta?.height {
                        LabeledContent("해상도", value: "\(w) × \(h) · \(String(format: "%.1f", Double(w * h) / 1_000_000))MP")
                    }
                    LabeledContent("만든 날짜", value: photo.created.formatted(date: .long, time: .shortened))
                    LabeledContent("수정한 날짜", value: photo.modified.formatted(date: .long, time: .shortened))
                    LabeledContent("위치", value: photo.path)
                }

                if let meta, meta.camera != nil || meta.iso != nil {
                    Section("촬영 정보") {
                        if let camera = meta.camera { LabeledContent("카메라", value: camera) }
                        if let lens = meta.lens { LabeledContent("렌즈", value: lens) }
                        HStack {
                            exifCell(meta.iso.map { "ISO \($0)" })
                            exifCell(meta.focalLength.map { "\(Int($0.rounded()))mm" })
                            exifCell(meta.aperture.map { String(format: "ƒ%.1f", $0) })
                            exifCell(meta.exposure)
                        }
                        .font(.subheadline.monospacedDigit())
                        if let taken = meta.dateTaken { LabeledContent("촬영 시각", value: taken) }
                        if let color = meta.colorModel { LabeledContent("색상 프로파일", value: color) }
                    }
                }
            }
            .navigationTitle("정보")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
            .task { meta = try? await client.meta(photo.path) }
        }
    }

    private func exifCell(_ text: String?) -> some View {
        Text(text ?? "—")
            .frame(maxWidth: .infinity)
            .foregroundStyle(text == nil ? .tertiary : .primary)
    }
}

// MARK: - 확대 가능한 이미지 (UIScrollView)

struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage?
    var onSingleTap: () -> Void

    func makeUIView(context: Context) -> ZoomingScrollView {
        let view = ZoomingScrollView()
        view.onSingleTap = onSingleTap
        view.display(image)
        return view
    }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        view.onSingleTap = onSingleTap
        view.display(image)
    }
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    var onSingleTap: (() -> Void)?

    private let imageView = UIImageView()
    private var aspect: CGFloat = 0
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bouncesZoom = true
        minimumZoomScale = 1
        maximumZoomScale = 6

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func display(_ image: UIImage?) {
        guard imageView.image !== image else { return }
        imageView.image = image
        let newAspect = image.map { $0.size.width / max($0.size.height, 1) } ?? 0
        // 썸네일 → 고해상도 교체처럼 비율이 같으면 확대 상태를 유지
        if abs(newAspect - aspect) > 0.01 {
            aspect = newAspect
            resetZoom()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            resetZoom()
        }
    }

    private func fittedSize() -> CGSize {
        guard aspect > 0, bounds.width > 0, bounds.height > 0 else { return bounds.size }
        let boundsAspect = bounds.width / bounds.height
        return aspect > boundsAspect
            ? CGSize(width: bounds.width, height: bounds.width / aspect)
            : CGSize(width: bounds.height * aspect, height: bounds.height)
    }

    private func resetZoom() {
        zoomScale = 1
        let size = fittedSize()
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        centerContent()
    }

    private func centerContent() {
        let dx = max(0, (bounds.width - contentSize.width) / 2)
        let dy = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = recognizer.location(in: imageView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }
}
