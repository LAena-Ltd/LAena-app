import UIKit
import AVFoundation
import CoreMedia

/// AVSampleBufferDisplayLayer를 품은 뷰 (하드웨어 디코딩 + 즉시 표시)
final class VideoRendererView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        // layerClass를 지정했으므로 항상 성공
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        displayLayer.videoGravity = .resize
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 네트워크 큐에서 받은 압축 프레임을 디코더(디스플레이 레이어)에 바로 넣는다.
/// 버퍼링/타이밍 없이 DisplayImmediately로 표시 → 디코드 즉시 화면에 나옴.
final class VideoStreamRenderer {
    private let layer: AVSampleBufferDisplayLayer
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []
    private var lastKeyframeRequest: TimeInterval = 0
    private var videoSize = CGSize.zero
    private var waitingForKeyframe = true

    /// 네트워크 큐에서 호출
    var onNeedKeyframe: (() -> Void)?
    /// 메인 스레드에서 호출
    var onVideoSize: ((CGSize) -> Void)?

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
    }

    /// 재연결 시 상태 초기화 (네트워크 큐에서 호출)
    func reset() {
        format = nil
        parameterSets = []
        waitingForKeyframe = true
        flush()
    }

    func enqueue(_ frame: VideoFrame) {
        if frame.isKeyframe, !frame.parameterSets.isEmpty, frame.parameterSets != parameterSets {
            guard let newFormat = Self.makeFormat(frame) else {
                requestKeyframe()
                return
            }
            // 해상도/코덱이 바뀌면 이전 프레임을 비우고 새 키프레임부터 표시
            if format != nil { flush() }
            format = newFormat
            parameterSets = frame.parameterSets
            let dims = CMVideoFormatDescriptionGetDimensions(newFormat)
            let size = CGSize(width: Int(dims.width), height: Int(dims.height))
            if size != videoSize {
                videoSize = size
                DispatchQueue.main.async { [weak self] in self?.onVideoSize?(size) }
            }
        }
        if waitingForKeyframe {
            guard frame.isKeyframe else { requestKeyframe(); return }
            waitingForKeyframe = false
        }
        guard let format else { requestKeyframe(); return }

        if status == .failed {
            // 백그라운드 전환 등으로 디코더가 멈춤 → 비우고 키프레임부터 다시
            flush()
            waitingForKeyframe = true
            requestKeyframe()
            return
        }
        guard let sample = Self.makeSample(frame.sampleData, format: format) else { return }
        enqueueSample(sample)
    }

    // MARK: - 레이어 API (iOS 17+는 sampleBufferRenderer 사용)

    private var status: AVQueuedSampleBufferRenderingStatus {
        if #available(iOS 17.0, *) {
            return layer.sampleBufferRenderer.status
        } else {
            return layer.status
        }
    }

    private func flush() {
        if #available(iOS 17.0, *) {
            layer.sampleBufferRenderer.flush()
        } else {
            layer.flush()
        }
    }

    private func enqueueSample(_ sample: CMSampleBuffer) {
        if #available(iOS 17.0, *) {
            layer.sampleBufferRenderer.enqueue(sample)
        } else {
            layer.enqueue(sample)
        }
    }

    private func requestKeyframe() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequest > 0.5 else { return }
        lastKeyframeRequest = now
        onNeedKeyframe?()
    }

    // MARK: - CoreMedia 변환

    private static func makeFormat(_ frame: VideoFrame) -> CMVideoFormatDescription? {
        let sets = frame.parameterSets
        let buffers: [UnsafeMutablePointer<UInt8>] = sets.map { data in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, data.count))
            data.copyBytes(to: p, count: data.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers: [UnsafePointer<UInt8>] = buffers.map { UnsafePointer($0) }
        let sizes: [Int] = sets.map { $0.count }

        var format: CMFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { pp in
            sizes.withUnsafeBufferPointer { sp in
                guard let p = pp.baseAddress, let s = sp.baseAddress else { return -1 }
                if frame.codec == .hevc {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: p, parameterSetSizes: s,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
                } else {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: p, parameterSetSizes: s,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
            }
        }
        return status == noErr ? format : nil
    }

    private static func makeSample(_ data: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let length = data.count
        guard length > 0 else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                 blockLength: length, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: length,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return nil }
        let copied = data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block,
                                                 offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var sampleSize = length
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
                                        formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sample) == noErr,
              let sample else { return nil }

        // 타임스탬프 무시하고 즉시 표시
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
