import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 여러 공유 폴더를 하나로 묶습니다. iPad에 보내는 경로의 맨 앞 칸이 공유 폴더 이름이고,
/// 빈 경로는 공유 폴더 목록입니다.
final class SharedLibrary: @unchecked Sendable {
    let libraries: [PhotoLibrary]

    init(roots: [URL]) {
        var used = Set<String>()
        libraries = roots.map { url in
            // 이름이 같은 폴더가 둘이면 "사진 (2)"처럼 구분
            let base = Self.displayName(of: url)
            var alias = base
            var index = 2
            while used.contains(alias.lowercased()) {
                alias = "\(base) (\(index))"
                index += 1
            }
            used.insert(alias.lowercased())
            return PhotoLibrary(root: url, alias: alias)
        }
    }

    /// 예전 iPad 앱이 보는 이름 (공유 폴더 하나일 때와 같게)
    var rootName: String {
        libraries.count == 1 ? libraries[0].alias : "공유 폴더"
    }

    var rootEntries: [FolderEntry] {
        libraries.map { $0.rootEntry() }
    }

    /// "공유 폴더 이름/하위/경로" → (그 공유 폴더, 그 안의 상대 경로)
    func locate(_ path: String) -> (library: PhotoLibrary, relative: String)? {
        let parts = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = parts.first,
              let library = libraries.first(where: { $0.alias == first }) else { return nil }
        return (library, parts.count > 1 ? String(parts[1]) : "")
    }

    func listing(_ path: String) throws -> FolderListing {
        if path.split(separator: "/").allSatisfy({ $0 == "." || $0 == ".." }) {
            return FolderListing(name: rootName, path: "", folders: rootEntries, photos: [])
        }
        guard let (library, relative) = locate(path) else { throw CocoaError(.fileNoSuchFile) }
        return try library.listing(relative)
    }

    func renderedJPEG(_ path: String, maxPixel: Int, kind: String) -> Data? {
        locate(path).flatMap { $0.library.renderedJPEG($0.relative, maxPixel: maxPixel, kind: kind) }
    }

    func original(_ path: String) -> (data: Data, mimeType: String)? {
        locate(path).flatMap { $0.library.original($0.relative) }
    }

    func metadata(_ path: String) -> PhotoMeta? {
        locate(path).flatMap { $0.library.metadata($0.relative) }
    }

    private static func displayName(of url: URL) -> String {
        var name = url.lastPathComponent
        if name.isEmpty || name == "/" { name = FileManager.default.displayName(atPath: url.path) }
        name = name.replacingOccurrences(of: "/", with: "∕")
        return name.isEmpty ? "폴더" : name
    }
}

/// 공유 폴더 하나 안의 사진을 읽고, 썸네일과 미리보기를 만들어 디스크에 캐시합니다.
final class PhotoLibrary: @unchecked Sendable {
    let root: URL
    /// iPad에 보이는 이 공유 폴더의 이름 (경로 맨 앞 칸)
    let alias: String
    private let cacheDirectory: URL
    private let renderLimiter = DispatchSemaphore(value: max(2, ProcessInfo.processInfo.activeProcessorCount))

    init(root: URL, alias: String) {
        self.alias = alias
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let rootHash = Self.hash(self.root.path).prefix(12)
        cacheDirectory = caches
            .appendingPathComponent("TigerConnectHost", isDirectory: true)
            .appendingPathComponent(String(rootHash), isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// 공유 폴더 안의 상대 경로 → iPad에 보내는 경로 (맨 앞에 공유 폴더 이름)
    private func shared(_ relativePath: String) -> String {
        relativePath.isEmpty ? alias : alias + "/" + relativePath
    }

    /// 공유 폴더 목록에 보일 이 폴더 자체
    func rootEntry() -> FolderEntry {
        let summary = quickSummary(of: root)
        return FolderEntry(
            name: alias,
            path: alias,
            photoCount: summary.photos,
            cover: summary.cover.map { shared($0) },
            folderCount: summary.folders
        )
    }

    // MARK: - 경로

    /// 상대 경로를 정리합니다. `..`과 `.`은 버려서 공유 폴더 밖으로 나갈 수 없게 합니다.
    func normalize(_ relativePath: String) -> String {
        relativePath
            .split(separator: "/")
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")
    }

    /// 상대 경로 → 실제 파일 URL. 심볼릭 링크로 공유 폴더 밖을 가리키면 nil.
    func resolve(_ relativePath: String) -> URL? {
        let clean = normalize(relativePath)
        let url = clean.isEmpty ? root : root.appendingPathComponent(clean)
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else { return nil }
        return resolved
    }

    // MARK: - 목록

    func listing(_ relativePath: String) throws -> FolderListing {
        let clean = normalize(relativePath)
        guard let directory = resolve(clean) else { throw CocoaError(.fileNoSuchFile) }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )

        var folders: [FolderEntry] = []
        var photos: [PhotoEntry] = []

        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix("._") { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let childPath = clean.isEmpty ? name : clean + "/" + name

            if values?.isDirectory == true {
                if values?.isPackage == true { continue } // .photoslibrary 같은 패키지는 건너뜀
                let summary = quickSummary(of: url)
                folders.append(FolderEntry(
                    name: name,
                    path: shared(childPath),
                    photoCount: summary.photos,
                    cover: summary.cover.map { shared(childPath + "/" + $0) },
                    folderCount: summary.folders
                ))
            } else if PhotoTypes.isPhoto(name) {
                photos.append(PhotoEntry(
                    name: name,
                    path: shared(childPath),
                    size: Int64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate ?? .distantPast,
                    created: values?.creationDate ?? values?.contentModificationDate ?? .distantPast
                ))
            }
        }

        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        photos.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return FolderListing(
            name: clean.isEmpty ? alias : directory.lastPathComponent,
            path: shared(clean),
            folders: folders,
            photos: photos
        )
    }

    /// 폴더 바로 안의 사진 수·하위 폴더 수·표지 사진 이름 (하위 폴더 안까지는 세지 않음)
    private func quickSummary(of folder: URL) -> (photos: Int, folders: Int, cover: String?) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return (0, 0, nil) }
        var photos: [String] = []
        var folders = 0
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix(".") { continue }
            if PhotoTypes.isPhoto(name) {
                photos.append(name)
            } else if let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isDirectory == true, values.isPackage != true {
                folders += 1
            }
        }
        let cover = photos.min { $0.localizedStandardCompare($1) == .orderedAscending }
        return (photos.count, folders, cover)
    }

    // MARK: - 이미지

    /// 긴 변 기준 `maxPixel` 크기의 JPEG. `maxPixel == 0`이면 원본 해상도로 변환.
    func renderedJPEG(_ relativePath: String, maxPixel: Int, kind: String) -> Data? {
        guard let url = resolve(relativePath), PhotoTypes.isPhoto(url.lastPathComponent) else { return nil }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)|\(kind)|\(maxPixel)"
        let cacheURL = cacheDirectory.appendingPathComponent(Self.hash(stamp) + ".jpg")

        if let cached = try? Data(contentsOf: cacheURL) { return cached }

        renderLimiter.wait()
        defer { renderLimiter.signal() }

        guard let data = Self.makeJPEG(from: url, maxPixel: maxPixel) else { return nil }
        if maxPixel > 0 { try? data.write(to: cacheURL, options: .atomic) }
        return data
    }

    private static func makeJPEG(from url: URL, maxPixel: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let isRaw = PhotoTypes.raw.contains(url.pathExtension.lowercased())

        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if maxPixel > 0 {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixel
            // RAW는 내장 미리보기를 쓰는 편이 훨씬 빠릅니다
            options[isRaw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways] = true
        } else {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 8192
            let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 8192
            options[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        }

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let quality = maxPixel == 0 ? 0.95 : (maxPixel <= 1024 ? 0.8 : 0.88)
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    func original(_ relativePath: String) -> (data: Data, mimeType: String)? {
        guard let url = resolve(relativePath),
              PhotoTypes.isPhoto(url.lastPathComponent),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return (data, mime)
    }

    func metadata(_ relativePath: String) -> PhotoMeta? {
        guard let url = resolve(relativePath),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]

        var width = props[kCGImagePropertyPixelWidth] as? Int
        var height = props[kCGImagePropertyPixelHeight] as? Int
        if let orientation = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) {
            swap(&width, &height)
        }

        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        var camera: String?
        if let model {
            camera = (make.map { !model.lowercased().hasPrefix($0.lowercased()) } ?? false) ? "\(make!) \(model)" : model
        }

        var exposure: String?
        if let t = exif?[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
            exposure = t < 1 ? "1/\(Int((1 / t).rounded()))s" : String(format: "%.1fs", t)
        }

        return PhotoMeta(
            width: width,
            height: height,
            camera: camera,
            lens: exif?[kCGImagePropertyExifLensModel] as? String,
            iso: (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first,
            exposure: exposure,
            aperture: exif?[kCGImagePropertyExifFNumber] as? Double,
            focalLength: exif?[kCGImagePropertyExifFocalLength] as? Double,
            dateTaken: exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
            colorModel: props[kCGImagePropertyProfileName] as? String
        )
    }

    private static func hash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
