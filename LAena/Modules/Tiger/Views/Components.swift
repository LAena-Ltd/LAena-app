import SwiftUI
import UIKit

// MARK: - 유리 재질 (iPadOS 26+는 Liquid Glass, 이전 버전은 머티리얼)

extension View {
    @ViewBuilder
    func glassBackground<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}

// MARK: - 원격 이미지

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill

    @State private var loaded: UIImage?

    var body: some View {
        let image = loaded ?? ImageLoader.cached(url)
        ZStack {
            Rectangle().fill(Color(.secondarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else { return }
            if let cached = ImageLoader.cached(url) {
                loaded = cached
                return
            }
            loaded = nil
            let image = await ImageLoader.load(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { loaded = image }
        }
    }
}

// MARK: - 사진 그리드 칸

struct PhotoTile: View {
    let url: URL
    let isRaw: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let isSaved: Bool

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { RemoteImage(url: url) }
            .clipped()
            .overlay {
                if isSelected {
                    Color.white.opacity(0.22)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isRaw {
                    Text("RAW")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 3))
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isSaved {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.35))
                        .padding(5)
                        .accessibilityLabel("iPad에 저장됨")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelecting {
                    SelectionMark(isSelected: isSelected)
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SelectionMark: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Circle().fill(Color.accentColor)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Circle().fill(.black.opacity(0.15))
            }
            Circle().strokeBorder(.white, lineWidth: 1.5)
        }
        .frame(width: 24, height: 24)
        .shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
        .animation(.snappy(duration: 0.15), value: isSelected)
    }
}

// MARK: - 폴더 카드

struct FolderCard: View {
    let folder: FolderEntry
    let client: HostClient

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let cover = folder.cover {
                        RemoteImage(url: client.thumbURL(cover, size: 480))
                    } else {
                        ZStack {
                            Rectangle().fill(Color(.secondarySystemFill))
                            Image(systemName: "folder.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(folder.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(folder.photoCount)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 가로로 끌어서 여러 장 선택 (사진 앱과 같은 동작)

/// 가로 방향으로 시작한 드래그만 잡아서 세로 스크롤과 충돌하지 않게 합니다.
struct PanSelectGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let point = context.converter.localLocation
        switch recognizer.state {
        case .began: onBegan(point)
        case .changed: onChanged(point)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }
}

// MARK: - 문서 선택기로 내보내기

struct DocumentExporter: UIViewControllerRepresentable {
    let urls: [URL]
    let onFinish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (Bool) -> Void
        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(true)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(false)
        }
    }
}
