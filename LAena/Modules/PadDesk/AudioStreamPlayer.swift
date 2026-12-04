import Foundation
import AVFoundation

/// Mac에서 온 16비트 PCM을 바로 재생한다.
/// 처음 40ms만 모았다가 재생을 시작하고, 150ms 넘게 밀리면 오래된 소리를 버려 지연이 쌓이지 않게 한다.
final class AudioStreamPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "paddesk.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var queuedFrames = 0
    private var format: AVAudioFormat?
    private var active = false

    private let startBuffer = 0.04   // 초
    private let maxBuffer = 0.15     // 초

    init() {
        engine.attach(player)
        NotificationCenter.default.addObserver(self, selector: #selector(engineConfigurationChanged),
                                               name: .AVAudioEngineConfigurationChange, object: engine)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func start() {
        queue.async {
            guard !self.active else { return }
            let session = AVAudioSession.sharedInstance()
            // 무음 스위치와 상관없이 재생, 다른 앱 소리와 섞임
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setPreferredIOBufferDuration(0.005)
            try? session.setActive(true)
            self.active = true
        }
    }

    func stop() {
        queue.async {
            guard self.active else { return }
            self.active = false
            self.player.stop()
            self.engine.stop()
            self.format = nil
            self.setQueued(0)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 네트워크 큐에서 호출
    func enqueue(_ chunk: AudioChunk) {
        queue.async { self.schedule(chunk) }
    }

    // MARK: - 내부 (queue 전용)

    private func schedule(_ chunk: AudioChunk) {
        guard active else { return }
        let channels = max(1, min(chunk.channels, 2))
        let frames = chunk.samples.count / (MemoryLayout<Int16>.size * channels)
        guard frames > 0, chunk.sampleRate > 0 else { return }

        if format == nil || format?.sampleRate != Double(chunk.sampleRate)
            || format?.channelCount != AVAudioChannelCount(channels) {
            configure(sampleRate: Double(chunk.sampleRate), channels: channels)
        }
        guard let format else { return }

        // 지연 누적 방지: 너무 많이 쌓였으면 이번 묶음은 버림
        if Double(queued()) > format.sampleRate * maxBuffer { return }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channelData = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        chunk.samples.withUnsafeBytes { raw in
            for c in 0..<channels {
                let dst = channelData[c]
                for i in 0..<frames {
                    let sample = raw.load(fromByteOffset: (i * channels + c) * 2, as: Int16.self)
                    dst[i] = Float(sample) / 32768
                }
            }
        }

        addQueued(frames)
        player.scheduleBuffer(buffer) { [weak self] in
            self?.addQueued(-frames)
        }
        if !player.isPlaying, Double(queued()) >= format.sampleRate * startBuffer {
            player.play()
        }
    }

    private func configure(sampleRate: Double, channels: Int) {
        player.stop()
        engine.stop()
        format = nil
        setQueued(0)
        guard let newFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                            channels: AVAudioChannelCount(channels)) else { return }
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: newFormat)
        do {
            try engine.start()
            format = newFormat
        } catch {
            format = nil
        }
    }

    /// 이어폰 연결/해제 등으로 오디오 경로가 바뀌면 엔진이 멈추므로 다음 소리에서 다시 구성
    @objc private func engineConfigurationChanged() {
        queue.async {
            self.format = nil
            self.setQueued(0)
        }
    }

    private func queued() -> Int {
        lock.lock(); defer { lock.unlock() }
        return queuedFrames
    }

    private func addQueued(_ delta: Int) {
        lock.lock(); queuedFrames = max(0, queuedFrames + delta); lock.unlock()
    }

    private func setQueued(_ value: Int) {
        lock.lock(); queuedFrames = value; lock.unlock()
    }
}
