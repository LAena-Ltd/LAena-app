import Foundation
import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 내 사진: 사진 앱이나 Tiger(Mac)에서 가져온 사진. Gemini 직접 분석과 대화에 씁니다.
///
/// 사진은 긴 변 3072px JPEG로 바꿔 Application Support/Gallery/Mine/에 둡니다 (위치 정보 등 메타데이터는 빠짐).
/// `GalleryPost`의 주소는 `laena-mine:/파일이름` 모양이라, 앱 폴더 위치가 바뀌어도 그대로 찾아갑니다.
@MainActor
@Observable
final class GalleryMine {
    struct Photo: Codable, Identifiable, Hashable {
        var id: Int
        var fileName: String
        var width: Int
        var height: Int
        var added: Date
        /// 가져온 곳의 이름 (Tiger 파일 이름 등)
        var title: String?
        /// "photos" 또는 "tiger"
        var origin: String
    }

    /// 최근에 가져온 것부터
    private(set) var photos: [Photo] = []
    private(set) var importing = 0
    private(set) var lastError: String?

    nonisolated static let scheme = "laena-mine"
    static let maxPixel = 3072

    nonisolated static let folder: URL = {
        let folder = URL.applicationSupportDirectory
            .appending(path: "Gallery", directoryHint: .isDirectory)
            .appending(path: "Mine", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private var indexURL: URL { Self.folder.appending(path: "index.json") }

    init() {
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([Photo].self, from: data) {
            photos = saved.filter { FileManager.default.fileExists(atPath: Self.folder.appending(path: $0.fileName).path) }
        }
    }

    // MARK: 읽기

    var posts: [GalleryPost] { photos.map(Self.post) }

    func photo(for post: GalleryPost) -> Photo? {
        guard post.source == .mine else { return nil }
        return photos.first { $0.id == post.postID }
    }

    static func post(_ photo: Photo) -> GalleryPost {
        GalleryPost(source: .mine, postID: photo.id, tags: [], artists: [], rating: .safe, score: 0,
                    width: photo.width, height: photo.height,
                    previewURL: url(photo.fileName, thumbnail: true),
                    sampleURL: url(photo.fileName),
                    fileURL: url(photo.fileName),
                    created: photo.added)
    }

    /// `laena-mine:/이름` (목록용 작은 그림은 `#thumb`)
    static func url(_ fileName: String, thumbnail: Bool = false) -> URL {
        URL(string: "\(scheme):/\(fileName)\(thumbnail ? "#thumb" : "")")!
    }

    /// 내 사진 주소면 이 iPad의 파일 주소 (작은 그림이면 `#thumb`를 붙여 GalleryImageCache가 줄여 읽게)
    nonisolated static func fileURL(for url: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        let name = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !name.isEmpty, !name.contains("/") else { return nil }
        let file = folder.appending(path: name)
        guard url.fragment == "thumb" else { return file }
        return GalleryImageCache.thumbnailURL(file)
    }

    // MARK: 가져오기

    /// 사진 앱에서 고른 것들
    func importPicked(_ items: [PhotosPickerItem]) async {
        lastError = nil
        importing += items.count
        var failed = 0
        for item in items {
            defer { importing -= 1 }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  (try? add(data, title: nil, origin: "photos")) != nil else {
                failed += 1
                continue
            }
        }
        if failed > 0 {
            lastError = "\(failed)장을 가져오지 못했습니다. (동영상이거나 iCloud에서 받지 못한 사진일 수 있어요)"
        }
    }

    /// 그림 데이터 한 장을 내 사진에 넣고 그 GalleryPost를 돌려줌
    @discardableResult
    func add(_ data: Data, title: String?, origin: String) throws -> GalleryPost {
        let (jpeg, width, height) = try Self.normalized(data)
        var id = Int(Date().timeIntervalSince1970 * 1000)
        while photos.contains(where: { $0.id == id }) { id += 1 }
        let name = "mine-\(id).jpg"
        try jpeg.write(to: Self.folder.appending(path: name), options: .atomic)
        let photo = Photo(id: id, fileName: name, width: width, height: height, added: .now, title: title, origin: origin)
        photos.insert(photo, at: 0)
        writeIndex()
        return Self.post(photo)
    }

    func remove(_ post: GalleryPost) {
        guard let index = photos.firstIndex(where: { post.source == .mine && $0.id == post.postID }) else { return }
        try? FileManager.default.removeItem(at: Self.folder.appending(path: photos[index].fileName))
        photos.remove(at: index)
        writeIndex()
    }

    var totalBytes: Int {
        photos.reduce(0) { total, photo in
            let size = (try? Self.folder.appending(path: photo.fileName).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            return total + (size ?? 0)
        }
    }

    // MARK: 내부

    /// 방향을 바로잡고 긴 변 3072px JPEG로. HEIC·PNG·RAW 미리보기도 여기서 JPEG가 됨
    private static func normalized(_ data: Data) throws -> (Data, Int, Int) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return (output as Data, image.width, image.height)
    }

    private func writeIndex() {
        guard let data = try? JSONEncoder().encode(photos) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
