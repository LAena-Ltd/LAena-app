import Foundation

/// Mac(Host)과 iPad 앱이 같이 쓰는 통신 규약.
///
/// Host는 같은 네트워크에 `_tigerconnect._tcp` Bonjour 서비스로 자신을 알리고,
/// 아래 HTTP 경로로 응답합니다. 경로 값은 모두 공유 폴더 기준 상대 경로이며
/// URL에 안전하게 넣기 위해 base64url 토큰(`PathToken`)으로 인코딩합니다.
///
///   GET /info                  → TigerHostInfo
///   GET /list/<token>          → FolderListing   (빈 토큰 = 공유 폴더 루트)
///   GET /thumb/<token>?s=512   → JPEG 썸네일
///   GET /preview/<token>?s=2732 → JPEG 미리보기 (s=0이면 원본 해상도로 변환)
///   GET /meta/<token>          → PhotoMeta (EXIF)
///   GET /file/<token>          → 원본 파일
enum TigerProtocol {
    static let serviceType = "_tigerconnect._tcp"
    static let defaultPort: UInt16 = 52790
    static let version = 1
}

struct TigerHostInfo: Codable, Hashable, Sendable {
    var name: String
    var rootName: String
    var version: Int
}

struct FolderEntry: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var path: String
    var photoCount: Int
    var cover: String?

    var id: String { path }
}

struct PhotoEntry: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var path: String
    var size: Int64
    var modified: Date
    var created: Date

    var id: String { path }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var isRaw: Bool { PhotoTypes.raw.contains(fileExtension) }
}

struct FolderListing: Codable, Sendable {
    var name: String
    var path: String
    var folders: [FolderEntry]
    var photos: [PhotoEntry]
}

struct PhotoMeta: Codable, Hashable, Sendable {
    var width: Int?
    var height: Int?
    var camera: String?
    var lens: String?
    var iso: Int?
    var exposure: String?
    var aperture: Double?
    var focalLength: Double?
    var dateTaken: String?
    var colorModel: String?
}

enum PhotoTypes {
    static let raw: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw"]
    static let standard: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "avif"]

    static func isPhoto(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return standard.contains(ext) || raw.contains(ext)
    }
}

/// 상대 경로 ↔ URL-safe 토큰 (base64url, 패딩 없음)
enum PathToken {
    static func encode(_ path: String) -> String {
        Data(path.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ token: String) -> String? {
        var s = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
