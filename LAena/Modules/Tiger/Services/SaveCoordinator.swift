import Foundation
import Observation
import Photos

enum SaveDestination: String, CaseIterable, Identifiable {
    case photos
    case files
    case choose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: "사진 앱에 저장"
        case .files: "파일 앱에 저장"
        case .choose: "위치 선택해서 저장…"
        }
    }

    var systemImage: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .files: "folder"
        case .choose: "folder.badge.plus"
        }
    }

    var doneLabel: String {
        switch self {
        case .photos: "사진 앱에"
        case .files: "파일 앱에"
        case .choose: "선택한 위치에"
        }
    }
}

/// 문서 선택기로 넘길 파일 묶음
struct ExportBatch: Identifiable {
    let id = UUID()
    let urls: [URL]
    let workDirectory: URL
}

/// 여러 장을 동시에 내려받아 사진 앱 / 파일 앱 / 원하는 위치에 저장합니다.
@MainActor
@Observable
final class SaveCoordinator {
    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let message: String
        let isError: Bool
    }

    private(set) var isRunning = false
    private(set) var total = 0
    private(set) var completed = 0
    private(set) var destination: SaveDestination = .photos
    var toast: Toast?
    var exportBatch: ExportBatch?
    private(set) var successCount = 0

    private let maxConcurrent = 4

    var progress: Double {
        total == 0 ? 0 : Double(completed) / Double(total)
    }

    /// 파일 앱의 "나의 iPad › LAena › Tiger". 다른 모듈과 섞이지 않도록 하위 폴더를 씁니다.
    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tiger", isDirectory: true)
    }

    @discardableResult
    func save(_ photos: [PhotoEntry], from client: HostClient, folderName: String, to destination: SaveDestination, store: SavedStore) async -> Bool {
        guard !isRunning, !photos.isEmpty else { return false }

        if destination == .photos {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                toast = Toast(message: "사진 앱 접근이 꺼져 있습니다. 설정 › LAena에서 허용해 주세요.", isError: true)
                return false
            }
        }

        let fileManager = FileManager.default
        let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString)", isDirectory: true)
        let target: URL
        switch destination {
        case .files:
            let safeName = folderName.replacingOccurrences(of: "/", with: "-")
            target = Self.documentsURL.appendingPathComponent(safeName.isEmpty ? client.name : safeName, isDirectory: true)
        case .photos, .choose:
            target = workDirectory
        }
        do {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        } catch {
            toast = Toast(message: "저장할 폴더를 만들 수 없습니다.", isError: true)
            return false
        }

        self.destination = destination
        isRunning = true
        total = photos.count
        completed = 0
        successCount = 0

        var savedPaths: [String] = []
        var exported: [URL] = []
        let limit = maxConcurrent

        await withTaskGroup(of: (PhotoEntry, URL?).self) { group in
            var queue = photos.makeIterator()
            func enqueueNext() {
                guard let photo = queue.next() else { return }
                group.addTask {
                    let url = try? await Self.process(photo, client: client, destination: destination, directory: target)
                    return (photo, url)
                }
            }
            for _ in 0..<limit { enqueueNext() }

            for await (photo, url) in group {
                if let url {
                    savedPaths.append(photo.path)
                    exported.append(url)
                }
                completed += 1
                enqueueNext()
            }
        }

        successCount = savedPaths.count
        let failed = photos.count - savedPaths.count
        store.markSaved(host: client.name, paths: savedPaths)
        isRunning = false

        switch destination {
        case .choose:
            if exported.isEmpty {
                try? fileManager.removeItem(at: workDirectory)
            } else {
                exportBatch = ExportBatch(urls: exported, workDirectory: workDirectory)
            }
        case .photos:
            try? fileManager.removeItem(at: workDirectory)
            showResult(saved: savedPaths.count, failed: failed, destination: destination)
        case .files:
            showResult(saved: savedPaths.count, failed: failed, destination: destination)
        }
        return failed == 0
    }

    func finishExport(_ batch: ExportBatch, completed: Bool) {
        guard exportBatch?.id == batch.id else { return }
        try? FileManager.default.removeItem(at: batch.workDirectory)
        exportBatch = nil
        if completed {
            toast = Toast(message: "\(batch.urls.count)장을 선택한 위치에 저장했습니다", isError: false)
        }
    }

    private func showResult(saved: Int, failed: Int, destination: SaveDestination) {
        if failed == 0 {
            toast = Toast(message: "\(saved)장을 \(destination.doneLabel) 저장했습니다", isError: false)
        } else if saved == 0 {
            toast = Toast(message: "저장하지 못했습니다. Mac 연결을 확인해 주세요.", isError: true)
        } else {
            toast = Toast(message: "\(saved)장 저장, \(failed)장 실패", isError: true)
        }
    }

    private nonisolated static func process(_ photo: PhotoEntry, client: HostClient, destination: SaveDestination, directory: URL) async throws -> URL {
        let file = try await client.downloadOriginal(photo, into: directory)
        guard destination == .photos else { return file }

        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try await addToPhotoLibrary(file, originalName: photo.name)
        } catch {
            // 사진 앱이 받지 못하는 형식(일부 RAW 등)은 JPEG로 변환해서 다시 시도
            let jpeg = try await client.downloadRenderedJPEG(photo, into: directory)
            defer { try? FileManager.default.removeItem(at: jpeg) }
            try await addToPhotoLibrary(jpeg, originalName: jpeg.lastPathComponent)
        }
        return file
    }

    private nonisolated static func addToPhotoLibrary(_ file: URL, originalName: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = originalName
            request.addResource(with: .photo, fileURL: file, options: options)
        }
    }
}
