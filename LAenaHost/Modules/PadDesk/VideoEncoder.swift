import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo
import os

/// VideoToolbox 하드웨어 인코더 (저지연 레이트 컨트롤, B프레임 없음, 키프레임은 요청 시에만)
final class VideoEncoder {
    struct Output {
        let data: Data
        let isKeyframe: Bool
        let parameterSets: [Data]
        let width: Int
        let height: Int
        let codec: VideoCodec
    }

    enum EncoderError: LocalizedError {
        case createFailed(OSStatus)
        var errorDescription: String? {
            if case .createFailed(let s) = self { return "비디오 인코더를 만들 수 없습니다 (\(s))" }
            return nil
        }
    }

    let codec: VideoCodec
    let width: Int
    let height: Int
    private(set) var lowLatencyMode = false
    /// VideoToolbox 내부 스레드에서 호출됨. 프레임이 버려지면 nil
    var onOutput: ((Output?) -> Void)?

    private var session: VTCompressionSession?
    private let log = Logger(subsystem: "PadDesk", category: "Encoder")

    init(codec: VideoCodec, width: Int, height: Int, frameRate: Int, bitrate: Int) throws {
        self.codec = codec
        self.width = width
        self.height = height

        let lowLatencySpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: true,
        ]
        let hardwareSpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
        ]
        var status = createSession(spec: lowLatencySpec)
        if status == noErr {
            lowLatencyMode = true
        } else {
            status = createSession(spec: hardwareSpec)
        }
        if status != noErr {
            status = createSession(spec: nil)
        }
        guard status == noErr, let session else { throw EncoderError.createFailed(status) }

        configure(frameRate: frameRate, bitrate: bitrate)
        VTCompressionSessionPrepareToEncodeFrames(session)
        log.info("encoder \(codec.rawValue) \(width)x\(height) lowLatency=\(self.lowLatencyMode)")
    }

    deinit {
        invalidate()
    }

    func invalidate() {
        if let session {
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    func setBitrate(_ bitsPerSecond: Int) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: NSNumber(value: bitsPerSecond))
        // 1초 창 기준 평균의 1.5배까지만 허용 → 큰 프레임으로 인한 지연 급증 방지
        let limits = [NSNumber(value: Double(bitsPerSecond) * 1.5 / 8.0), NSNumber(value: 1.0)] as CFArray
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    func setFrameRate(_ fps: Int) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
    }

    func encode(_ pixelBuffer: CVPixelBuffer, forceKeyframe: Bool) {
        guard let session else { return }
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        var properties: CFDictionary?
        if forceKeyframe {
            properties = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
        }
        let status = VTCompressionSessionEncodeFrame(session,
                                                     imageBuffer: pixelBuffer,
                                                     presentationTimeStamp: pts,
                                                     duration: .invalid,
                                                     frameProperties: properties,
                                                     infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard let self else { return }
            guard status == noErr, let sampleBuffer else {
                self.onOutput?(nil)
                return
            }
            self.handle(sampleBuffer)
        }
        if status != noErr {
            log.error("encode failed \(status)")
            onOutput?(nil)
        }
    }

    // MARK: - 내부

    private func createSession(spec: [String: Any]?) -> OSStatus {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        var out: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: spec.map { $0 as CFDictionary },
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &out)
        if status == noErr { session = out }
        return status
    }

    private func configure(frameRate: Int, bitrate: Int) {
        guard let session else { return }
        func set(_ key: CFString, _ value: CFTypeRef) {
            VTSessionSetProperty(session, key: key, value: value)
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)   // B프레임 없음 = 버퍼링 없음
        if codec == .h264 {
            set(kVTCompressionPropertyKey_ProfileLevel,
                lowLatencyMode ? kVTProfileLevel_H264_ConstrainedHigh_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
            set(kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC)
        } else {
            set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel)
        }
        set(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: frameRate))
        // TCP라 패킷 손실이 없으므로 주기적 키프레임 불필요 (요청 시에만 생성)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: 100_000))
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 3600))
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, NSNumber(value: 0))
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(bitrate)
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            onOutput?(nil)
            return
        }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[String: Any]], let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync as String] as? Bool {
            isKeyframe = !notSync
        }

        let length = CMBlockBufferGetDataLength(block)
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            onOutput?(nil)
            return
        }

        var sets: [Data] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            sets = parameterSets(of: format)
        }
        onOutput?(Output(data: data, isKeyframe: isKeyframe, parameterSets: sets,
                         width: width, height: height, codec: codec))
    }

    private func parameterSets(of format: CMFormatDescription) -> [Data] {
        func get(_ index: Int, _ ptr: UnsafeMutablePointer<UnsafePointer<UInt8>?>?,
                 _ size: UnsafeMutablePointer<Int>?, _ count: UnsafeMutablePointer<Int>?) -> OSStatus {
            if codec == .h264 {
                return CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: ptr,
                    parameterSetSizeOut: size, parameterSetCountOut: count, nalUnitHeaderLengthOut: nil)
            } else {
                return CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: ptr,
                    parameterSetSizeOut: size, parameterSetCountOut: count, nalUnitHeaderLengthOut: nil)
            }
        }
        var count = 0
        guard get(0, nil, nil, &count) == noErr else { return [] }
        var sets: [Data] = []
        for i in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            if get(i, &pointer, &size, nil) == noErr, let pointer {
                sets.append(Data(bytes: pointer, count: size))
            }
        }
        return sets
    }
}
