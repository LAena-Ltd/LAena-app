import Foundation
import Observation

/// 이미 iPad로 가져온 사진을 기억해서 그리드에 표시합니다.
@MainActor
@Observable
final class SavedStore {
    private(set) var keys: Set<String>
    private static let defaultsKey = "savedPhotoKeys"

    init() {
        keys = Set(UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func isSaved(host: String, path: String) -> Bool {
        keys.contains(Self.key(host, path))
    }

    func markSaved(host: String, paths: [String]) {
        guard !paths.isEmpty else { return }
        keys.formUnion(paths.map { Self.key(host, $0) })
        UserDefaults.standard.set(Array(keys), forKey: Self.defaultsKey)
    }

    func clear() {
        keys.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private static func key(_ host: String, _ path: String) -> String {
        host + "|" + path
    }
}
