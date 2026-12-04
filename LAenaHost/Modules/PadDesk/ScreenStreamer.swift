import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import os

/// ScreenCaptureKit으로 디스플레이를 캡처해 NV12 픽셀 버퍼를 넘겨준다.
/// 화면이 바뀔 때만 프레임이 오므로(정지 화면 = 트래픽 0) 지연과 대역폭 모두 유리하다.
final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Config: Equatable {
        var displayID: CGDirectDisplayID
        var width: Int
        var height: Int
        var frameRate: Int
        var showsCursor: Bool
        var captureAudio: Bool
    }

    enum StreamerError: LocalizedError {
        case displayNotFound

        var errorDescription: String? {
            "캡처할 디스플레이를 찾을 수 없습니다. 화면 기록 권한을 확인하세요."
        }
    }

    /// 캡처 큐에서 호출됨
    var onFrame: ((CVPixelBuffer) -> Void)?
    var onStop: ((Error?) -> Void)?
    /// 오디오 큐에서 호출됨 (48kHz 시스템 소리)
    var onAudio: ((CMSampleBuffer) -> Void)?

    private let log = Logger(subsystem: "PadDesk", category: "Capture")
    private let sampleQueue = DispatchQueue(label: "paddesk.capture", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "paddesk.capture.audio", qos: .userInteractive)
    private var stream: SCStream?
    private(set) var config: Config?

    func start(_ config: Config) async throws {
        await stop()
        let display = try await findDisplay(config.displayID)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let newStream = SCStream(filter: filter, configuration: makeConfiguration(config), delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        // 소리를 나중에 켤 수도 있으니 오디오 출력은 항상 등록 (capturesAudio로 켜고 끔)
        try? newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await newStream.startCapture()
        stream = newStream
        self.config = config
        log.info("capture started \(config.width)x\(config.height)@\(config.frameRate)")
    }

    /// 같은 디스플레이면 스트림을 멈추지 않고 설정만 바꾼다. 실제로 바뀌었으면 true
    @discardableResult
    func update(_ config: Config) async throws -> Bool {
        guard let stream, let old = self.config, old.displayID == config.displayID else {
            try await start(config)
            return true
        }
        if old == config { return false }
        try await stream.updateConfiguration(makeConfiguration(config))
        self.config = config
        log.info("capture updated \(config.width)x\(config.height)@\(config.frameRate)")
        return true
    }

    func stop() async {
        guard let current = stream else { return }
        stream = nil
        config = nil
        try? await current.stopCapture()
    }

    private func findDisplay(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        // 가상 디스플레이는 생성 직후 목록에 늦게 나타날 수 있어 재시도
        for _ in 0..<25 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let display = content.displays.first(where: { $0.displayID == id }) {
                return display
            }
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        throw StreamerError.displayNotFound
    }

    private func makeConfiguration(_ c: Config) -> SCStreamConfiguration {
        let sc = SCStreamConfiguration()
        sc.width = max(2, c.width)
        sc.height = max(2, c.height)
        sc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, c.frameRate)))
        sc.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange   // 인코더가 바로 먹는 포맷 (기본 BT.709)
        sc.colorSpaceName = CGColorSpace.sRGB
        sc.queueDepth = 5
        sc.showsCursor = c.showsCursor
        sc.scalesToFit = true
        sc.capturesAudio = c.captureAudio
        sc.sampleRate = 48_000
        sc.channelCount = 2
        sc.excludesCurrentProcessAudio = true
        return sc
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        if type == .audio {
            onAudio?(sampleBuffer)
            return
        }
        guard type == .screen else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus),
              status == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        onFrame?(pixelBuffer)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("capture stopped: \(error.localizedDescription)")
        guard stream === self.stream else { return }
        self.stream = nil
        config = nil
        onStop?(error)
    }
}
