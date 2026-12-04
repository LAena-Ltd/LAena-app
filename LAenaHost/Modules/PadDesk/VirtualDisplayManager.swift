import Foundation
import CoreGraphics
import os

/// iPad 해상도·비율과 똑같은 가상 디스플레이를 만들고 관리한다.
/// - extended: 보조 모니터로 추가
/// - dedicated: Mac 본체 화면이 가상 디스플레이를 미러링 → 데스크톱 전체가 iPad 비율
@MainActor
final class VirtualDisplayManager {
    struct Configuration: Equatable {
        var pointsWidth: Int
        var pointsHeight: Int
        var hiDPI: Bool
        var refreshRate: Double

        var pixelWidth: Int { hiDPI ? pointsWidth * 2 : pointsWidth }
        var pixelHeight: Int { hiDPI ? pointsHeight * 2 : pointsHeight }
    }

    enum VirtualDisplayError: LocalizedError {
        case creationFailed
        case notOnline
        case modeNotFound

        var errorDescription: String? {
            switch self {
            case .creationFailed: return "가상 디스플레이를 만들 수 없습니다."
            case .notOnline: return "가상 디스플레이가 활성화되지 않았습니다."
            case .modeNotFound: return "요청한 해상도를 적용할 수 없습니다."
            }
        }
    }

    private let log = Logger(subsystem: "PadDesk", category: "VirtualDisplay")
    private var display: CGVirtualDisplay?
    private(set) var displayID: CGDirectDisplayID?
    private(set) var current: Configuration?
    private var maxSide = 0
    private var mirroredPhysicalID: CGDirectDisplayID?

    var isMirroring: Bool { mirroredPhysicalID != nil }

    /// 가상 디스플레이를 만들거나(없으면) 해상도를 바꾼다.
    func apply(_ config: Configuration) async throws -> CGDirectDisplayID {
        let needed = max(config.pixelWidth, config.pixelHeight)
        if display == nil || needed > maxSide {
            let wasMirroring = isMirroring
            teardown()
            try create(maxSide: needed)
            if wasMirroring { log.info("recreated display while mirroring") }
        }
        guard let display, let id = displayID else { throw VirtualDisplayError.creationFailed }

        if current != config {
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = config.hiDPI ? 1 : 0
            var modes = [CGVirtualDisplayMode(width: UInt32(config.pixelWidth), height: UInt32(config.pixelHeight),
                                              refreshRate: config.refreshRate)]
            if config.hiDPI {
                // 일부 macOS 버전은 모드 크기를 포인트로 해석하므로 둘 다 제공
                modes.append(CGVirtualDisplayMode(width: UInt32(config.pointsWidth), height: UInt32(config.pointsHeight),
                                                  refreshRate: config.refreshRate))
            }
            settings.modes = modes
            guard display.apply(settings) else { throw VirtualDisplayError.creationFailed }
        }

        try await waitUntilOnline(id)

        // 원하는 (포인트 크기 + HiDPI) 모드 선택. 모드 목록이 갱신될 때까지 잠시 재시도
        var selected = false
        for _ in 0..<30 {
            if selectMode(id: id, config: config) { selected = true; break }
            try await Task.sleep(nanoseconds: 70_000_000)
        }
        if !selected { throw VirtualDisplayError.modeNotFound }
        current = config
        return id
    }

    /// Mac 본체(주) 화면이 가상 디스플레이를 미러링하도록 설정/해제
    func setMirroring(_ enabled: Bool) {
        if !enabled { unmirror(); return }
        guard let vid = displayID, mirroredPhysicalID == nil else { return }
        guard let physical = onlineDisplays().first(where: { $0 != vid && CGDisplayIsBuiltin($0) != 0 })
                ?? onlineDisplays().first(where: { $0 != vid && CGDisplayIsMain($0) != 0 })
                ?? onlineDisplays().first(where: { $0 != vid }) else { return }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else { return }
        CGConfigureDisplayMirrorOfDisplay(config, physical, vid)
        if CGCompleteDisplayConfiguration(config, .forSession) == .success {
            mirroredPhysicalID = physical
            log.info("mirroring display \(physical) -> virtual \(vid)")
        } else {
            CGCancelDisplayConfiguration(config)
        }
    }

    func teardown() {
        unmirror()
        if display != nil { log.info("destroying virtual display") }
        display = nil          // 해제되면 가상 디스플레이가 사라짐
        displayID = nil
        current = nil
        maxSide = 0
    }

    // MARK: - 내부

    private func create(maxSide needed: Int) throws {
        let side = min(8192, Int((Double(needed) * 1.25).rounded(.up)))
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = "PadDesk iPad"
        descriptor.maxPixelsWide = UInt32(side)
        descriptor.maxPixelsHigh = UInt32(side)
        // iPad Pro 12.9" 크기(약 264ppi 기준). macOS가 기본 배율을 고르는 데만 쓰임
        descriptor.sizeInMillimeters = CGSize(width: 263, height: 197)
        descriptor.vendorID = 0x5044
        descriptor.productID = 0x4B31
        descriptor.serialNum = 0x0001
        descriptor.terminationHandler = { [weak self] _, _ in
            Task { @MainActor in self?.handleTermination() }
        }

        let vd = CGVirtualDisplay(descriptor: descriptor)
        guard vd.displayID != 0 else { throw VirtualDisplayError.creationFailed }
        display = vd
        displayID = vd.displayID
        maxSide = side
        log.info("created virtual display \(vd.displayID) max \(side)")
    }

    private func handleTermination() {
        log.error("virtual display terminated by system")
        mirroredPhysicalID = nil
        display = nil
        displayID = nil
        current = nil
    }

    private func unmirror() {
        guard let physical = mirroredPhysicalID else { return }
        mirroredPhysicalID = nil
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else { return }
        CGConfigureDisplayMirrorOfDisplay(config, physical, kCGNullDirectDisplay)
        if CGCompleteDisplayConfiguration(config, .forSession) != .success {
            CGCancelDisplayConfiguration(config)
        }
        log.info("mirroring removed")
    }

    private func waitUntilOnline(_ id: CGDirectDisplayID) async throws {
        for _ in 0..<60 {
            if onlineDisplays().contains(id) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw VirtualDisplayError.notOnline
    }

    private func onlineDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func selectMode(id: CGDirectDisplayID, config: Configuration) -> Bool {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return false }
        let sameSize = modes.filter { $0.width == config.pointsWidth && $0.height == config.pointsHeight }
        let best = sameSize.first(where: { $0.pixelWidth == config.pixelWidth && $0.pixelHeight == config.pixelHeight })
            ?? sameSize.max(by: { $0.pixelWidth < $1.pixelWidth })
        guard let best else { return false }

        if let cur = CGDisplayCopyDisplayMode(id),
           cur.width == best.width, cur.height == best.height, cur.pixelWidth == best.pixelWidth {
            return true
        }
        var cfgRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfgRef) == .success, let cfg = cfgRef else { return false }
        CGConfigureDisplayWithDisplayMode(cfg, id, best, nil)
        if CGCompleteDisplayConfiguration(cfg, .forSession) == .success { return true }
        CGCancelDisplayConfiguration(cfg)
        return false
    }
}
