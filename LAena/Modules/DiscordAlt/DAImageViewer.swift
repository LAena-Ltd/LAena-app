import SwiftUI
import Photos

/// 크게 볼 이미지
struct DAViewerItem: Identifiable {
    let id = UUID()
    let url: URL
    let filename: String
}

/// 전체 화면 이미지 보기: 두 손가락으로 확대, 두 번 눌러 확대/원래대로, 사진 앱에 저장, 공유
struct DAImageViewer: View {
    let item: DAViewerItem
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var data: Data?
    @State private var fileURL: URL?
    @State private var saved: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    DAZoomableImage(image: image)
                        .ignoresSafeArea()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("닫기")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: save) { Image(systemName: "square.and.arrow.down") }
                        .disabled(data == nil)
                        .accessibilityLabel("사진 앱에 저장")
                    if let fileURL {
                        ShareLink(item: fileURL) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let saved {
                    Text(saved)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 40)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let (d, _) = try? await URLSession.shared.data(from: item.url) else {
            image = DAImageLoader.shared.cached(item.url)
            return
        }
        data = d
        image = DAImageLoader.decode(d)
        let name = item.filename.isEmpty ? "image" : item.filename
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? d.write(to: url)
        fileURL = url
    }

    private func save() {
        guard let data else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in show("사진 앱 접근이 꺼져 있습니다. 설정에서 켜 주세요.") }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            } completionHandler: { ok, _ in
                Task { @MainActor in show(ok ? "사진 앱에 저장했습니다." : "저장하지 못했습니다.") }
            }
        }
    }

    @MainActor
    private func show(_ text: String) {
        withAnimation { saved = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { saved = nil }
        }
    }
}

/// UIScrollView로 확대·이동 (GIF도 움직임)
private struct DAZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.backgroundColor = .clear

        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            iv.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            iv.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            iv.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            iv.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            iv.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])
        if image.images != nil { iv.startAnimating() }
        context.coordinator.imageView = iv

        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(double)
        return scroll
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {}

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            if scroll.zoomScale > 1 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 3, height: scroll.bounds.height / 3)
                scroll.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
