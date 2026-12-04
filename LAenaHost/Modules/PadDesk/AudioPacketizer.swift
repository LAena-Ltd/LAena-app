import Foundation
import CoreMedia
import AudioToolbox

/// ScreenCaptureKit이 주는 시스템 소리(보통 48kHz Float32 비인터리브드)를
/// 16비트 인터리브드 PCM으로 바꾼다. 압축하지 않으므로 인코딩 지연이 0 (스테레오 약 1.5Mbps)
enum AudioPacketizer {
    static func chunk(from sampleBuffer: CMSampleBuffer) -> AudioChunk? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return nil }
        let asbd = asbdPointer.pointee
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = Int(asbd.mChannelsPerFrame)
        guard frames > 0, channels > 0, asbd.mSampleRate > 0 else { return nil }

        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard (isFloat && bits == 32) || (!isFloat && bits == 16) else { return nil }

        // AudioBufferList 꺼내기
        var listSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &listSize, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard listSize > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize,
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: listSize,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            blockBufferOut: &blockBuffer) == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count > 0 else { return nil }

        let bytesPerSample = bits / 8
        // 버퍼 크기 검증 (잘못된 데이터로 범위 밖 읽기 방지)
        if nonInterleaved {
            for b in buffers where Int(b.mDataByteSize) < frames * bytesPerSample { return nil }
        } else if Int(buffers[0].mDataByteSize) < frames * channels * bytesPerSample {
            return nil
        }

        let outChannels = min(channels, 2)
        var out = Data(count: frames * outChannels * MemoryLayout<Int16>.size)
        out.withUnsafeMutableBytes { outRaw in
            let dst = outRaw.bindMemory(to: Int16.self)
            for ch in 0..<outChannels {
                let buffer = nonInterleaved ? buffers[min(ch, buffers.count - 1)] : buffers[0]
                guard let src = buffer.mData else { continue }
                let stride = nonInterleaved ? 1 : channels
                let offset = nonInterleaved ? 0 : ch
                if isFloat {
                    let p = src.assumingMemoryBound(to: Float.self)
                    for i in 0..<frames {
                        let v = max(-1, min(1, p[i * stride + offset]))
                        dst[i * outChannels + ch] = Int16(v * 32767)
                    }
                } else {
                    let p = src.assumingMemoryBound(to: Int16.self)
                    for i in 0..<frames {
                        dst[i * outChannels + ch] = p[i * stride + offset]
                    }
                }
            }
        }
        return AudioChunk(sampleRate: Int(asbd.mSampleRate), channels: outChannels, samples: out)
    }
}
