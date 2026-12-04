import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 보낼 파일 하나
struct DAUpload: Identifiable, Equatable {
    let id = UUID()
    var filename: String
    var mimeType: String
    var data: Data

    /// 무료 계정 업로드 한도 (Nitro가 아니면 10MB)
    static let sizeLimit = 10 * 1024 * 1024

    var isImage: Bool { mimeType.hasPrefix("image/") }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }

    static func == (a: DAUpload, b: DAUpload) -> Bool { a.id == b.id }

    /// 파일 앱에서 고른 파일
    static func from(fileURL url: URL) throws -> DAUpload {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension)
        return DAUpload(filename: url.lastPathComponent,
                        mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                        data: data)
    }

    /// 사진 앱에서 고른 항목. HEIC 등 디스코드가 못 보여 주는 형식은 JPEG로 바꿈
    static func from(photo item: PhotosPickerItem, index: Int) async throws -> DAUpload? {
        guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
        let type = item.supportedContentTypes.first
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let base = "IMG_\(stamp)_\(index + 1)"

        if let type, type.conforms(to: .movie) {
            let ext = type.preferredFilenameExtension ?? "mov"
            return DAUpload(filename: "\(base).\(ext)", mimeType: type.preferredMIMEType ?? "video/quicktime", data: data)
        }
        if let type, type.conforms(to: .gif) || type.conforms(to: .png) || type.conforms(to: .jpeg) || type.conforms(to: .webP) {
            let ext = type.preferredFilenameExtension ?? "jpg"
            return DAUpload(filename: "\(base).\(ext)", mimeType: type.preferredMIMEType ?? "image/jpeg", data: data)
        }
        guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) else { return nil }
        return DAUpload(filename: "\(base).jpg", mimeType: "image/jpeg", data: jpeg)
    }
}

/// 입력창 위에 보이는 보낼 파일 목록
struct DAUploadTray: View {
    @Binding var uploads: [DAUpload]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(uploads) { up in
                    VStack(alignment: .leading, spacing: 4) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                            if up.isImage, let img = UIImage(data: up.data) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Image(systemName: "doc.fill").font(.title).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                uploads.removeAll { $0.id == up.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .font(.title3)
                            }
                            .padding(4)
                            .accessibilityLabel("\(up.filename) 빼기")
                        }
                        Text(up.filename).font(.caption2).lineLimit(1).frame(width: 96, alignment: .leading)
                        Text(up.sizeText)
                            .font(.caption2)
                            .foregroundStyle(up.data.count > DAUpload.sizeLimit ? .red : .secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }
}
