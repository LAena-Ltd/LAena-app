import Foundation

enum PadDeskProtocol {
    static let version = 2
    static let serviceType = "_paddesk._tcp"
    static let defaultPort: UInt16 = 50505
    /// 헤더: [u32 페이로드 길이][u8 타입]
    static let headerSize = 5
    static let maxPayloadSize = 32 * 1024 * 1024
}

/// USB 케이블 유선 연결.
/// Mac의 LAena Host가 usbmuxd를 거쳐 iPad 안 LAena의 루프백 포트로 들어와 대기 연결을 열고
/// 인사말(`hello`)로 자기 이름을 알립니다. iPad가 그 Mac에 연결할 때 시작 신호(`go`) 1바이트를 보내면,
/// 그때부터 Mac은 이 연결을 자기 PadDesk 서버(루프백)에 그대로 이어 줍니다.
/// 인증·암호화는 Wi‑Fi 연결과 똑같이 PadDesk 프로토콜이 처리합니다.
enum PadDeskWired {
    /// iPad 안 LAena가 루프백에서 기다리는 포트
    static let port: UInt16 = 50507
    static let magic: [UInt8] = Array("LAWR".utf8)
    static let version: UInt8 = 1
    /// [magic 4][version 1][이름 길이 u16 big-endian]
    static let helloHeaderSize = 7
    /// iPad → Mac: 이 연결로 PadDesk를 시작
    static let go: UInt8 = 1

    static func hello(name: String) -> Data {
        let bytes = Array(name.utf8.prefix(1024))
        return Data(magic + [version, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes)
    }

    /// 인사말 머리 → 이름 길이 (형식이 다르면 nil)
    static func nameLength(fromHeader header: Data) -> Int? {
        let b = [UInt8](header)
        guard b.count == helloHeaderSize, Array(b[0..<4]) == magic, b[4] == version else { return nil }
        return Int(b[5]) << 8 | Int(b[6])
    }
}

// MARK: - 설정 / 핸드셰이크 구조체

/// Mac 화면을 iPad에 어떻게 맞출지
enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    /// 가상 디스플레이를 iPad 해상도·비율로 만들고 Mac 본체 화면이 그것을 미러링 (데스크톱 전체가 iPad 비율)
    case dedicated
    /// iPad 비율의 가상 디스플레이를 보조 모니터(확장)로 추가
    case extended
    /// 현재 Mac 화면 그대로 (비율이 다르면 여백)
    case mainDisplay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dedicated: return "iPad 전용 화면 (비율 맞춤)"
        case .extended: return "확장 모니터"
        case .mainDisplay: return "현재 Mac 화면 그대로"
        }
    }
}

enum VideoCodec: String, Codable, CaseIterable, Identifiable {
    case h264
    case hevc

    var id: String { rawValue }
    var title: String { self == .h264 ? "H.264 (최저 지연)" : "HEVC (고화질·저대역)" }
    var wireValue: UInt8 { self == .h264 ? 0 : 1 }
    init(wireValue: UInt8) { self = wireValue == 1 ? .hevc : .h264 }
}

struct StreamSettings: Codable, Equatable {
    var displayMode: DisplayMode = .dedicated
    /// iPad 픽셀 ÷ 이 값 = Mac 가상 디스플레이의 포인트 크기. 2.0이면 iPad와 같은 UI 크기(Retina)
    var desktopScale: Double = 2.0
    var codec: VideoCodec = .h264
    /// 최대 비트레이트 (Mbps). 네트워크 상황에 따라 자동으로 낮아짐
    var maxBitrateMbps: Int = 30
    var frameRate: Int = 60
    /// 스트림 해상도 배율 (1.0 = iPad 화면 픽셀 그대로)
    var resolutionScale: Double = 1.0
    /// true면 커서를 영상에서 빼고 iPad에서 직접 그림 (커서 지연 0)
    var localCursor: Bool = true
    /// Mac 소리를 iPad로 전송
    var audioEnabled: Bool = true

    init() {}

    /// 필드가 없는 예전 버전 데이터도 기본값으로 읽음 (구버전 앱과 호환)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StreamSettings()
        displayMode = (try? c.decodeIfPresent(DisplayMode.self, forKey: .displayMode)) ?? d.displayMode
        desktopScale = (try? c.decodeIfPresent(Double.self, forKey: .desktopScale)) ?? d.desktopScale
        codec = (try? c.decodeIfPresent(VideoCodec.self, forKey: .codec)) ?? d.codec
        maxBitrateMbps = (try? c.decodeIfPresent(Int.self, forKey: .maxBitrateMbps)) ?? d.maxBitrateMbps
        frameRate = (try? c.decodeIfPresent(Int.self, forKey: .frameRate)) ?? d.frameRate
        resolutionScale = (try? c.decodeIfPresent(Double.self, forKey: .resolutionScale)) ?? d.resolutionScale
        localCursor = (try? c.decodeIfPresent(Bool.self, forKey: .localCursor)) ?? d.localCursor
        audioEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .audioEnabled)) ?? d.audioEnabled
    }

    /// 밖(Tailscale·LTE)에서 접속할 때 끊김을 줄이는 상한
    func remoteAdjusted() -> StreamSettings {
        var s = self
        s.maxBitrateMbps = min(s.maxBitrateMbps, 12)
        s.resolutionScale = min(s.resolutionScale, 0.75)
        s.frameRate = min(s.frameRate, 60)
        return s
    }
}

struct ClientHello: Codable {
    var protocolVersion: Int
    var deviceName: String
    var pixelWidth: Int
    var pixelHeight: Int
    var screenScale: Double
    var settings: StreamSettings
}

struct HostHello: Codable {
    var protocolVersion: Int
    var hostName: String
    var displayMode: DisplayMode
    /// 스트리밍 중인 Mac 디스플레이 크기 (포인트)
    var displayWidthPoints: Double
    var displayHeightPoints: Double
    var notice: String?
    /// Mac 권한 상태 (iPad에서 경고 표시용, 구버전 호스트는 nil)
    var screenRecordingGranted: Bool?
    var accessibilityGranted: Bool?
}

/// 16비트 PCM 오디오 묶음 (인터리브드)
struct AudioChunk {
    var sampleRate: Int
    var channels: Int
    var samples: Data
}

struct VideoFrame {
    var frameID: UInt32
    var isKeyframe: Bool
    var codec: VideoCodec
    var width: Int
    var height: Int
    /// 키프레임일 때 SPS/PPS(H.264) 또는 VPS/SPS/PPS(HEVC)
    var parameterSets: [Data]
    /// AVCC 형식(4바이트 길이 접두) NAL 유닛들
    var sampleData: Data
}

struct CursorImage {
    var hotspotX: Float
    var hotspotY: Float
    /// 포인트 단위 크기
    var width: Float
    var height: Float
    var png: Data
}

/// 스크롤 단계 (CGScrollPhase 값과 동일)
enum ScrollPhase: UInt8 {
    case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8
}

/// 관성 스크롤 단계 (CGMomentumScrollPhase 값과 동일)
enum MomentumPhase: UInt8 {
    case none = 0, begin = 1, `continue` = 2, end = 3
}

// MARK: - 메시지

enum Message {
    // iPad → Mac
    case hello(ClientHello)
    case resize(pixelWidth: Int, pixelHeight: Int, scale: Double)
    case key(code: UInt16, down: Bool)
    case text(String)
    case pointerMove(x: Float, y: Float)
    case pointerButton(button: UInt8, down: Bool, x: Float, y: Float)
    case scroll(dx: Float, dy: Float, phase: ScrollPhase, momentum: MomentumPhase)
    case frameAck(UInt32)
    case requestKeyframe
    case ping(UInt64)
    case inputSourceToggle
    case releaseAllKeys
    case streamSettings(StreamSettings)
    // 양방향
    case clipboard(text: String, paste: Bool)
    // Mac → iPad
    case helloAck(HostHello)
    case displayInfo(HostHello)
    case videoFrame(VideoFrame)
    case cursorImage(CursorImage)
    case cursorPosition(x: Float, y: Float)
    case pong(UInt64)
    case sessionError(String)
    case audio(AudioChunk)
    // 인증 (암호화 전, 평문)
    case authChallenge(nonce: Data)
    case authResponse(clientNonce: Data, proof: Data)
    case authResult(ok: Bool)

    enum Kind: UInt8 {
        case hello = 1, resize, key, text, pointerMove, pointerButton, scroll, frameAck,
             requestKeyframe, ping, inputSourceToggle, releaseAllKeys, streamSettings
        case clipboard = 40
        case helloAck = 64, displayInfo, videoFrame, cursorImage, cursorPosition, pong, sessionError, audio
        case authChallenge = 100, authResponse, authResult
    }

    enum DecodeError: Error { case unknownType(UInt8) }

    // MARK: 인코딩

    func encodedPayload() -> (Kind, Data) {
        var w = ByteWriter()
        let json = JSONEncoder()
        switch self {
        case .hello(let h):
            return (.hello, (try? json.encode(h)) ?? Data())
        case .resize(let pw, let ph, let scale):
            w.u32(UInt32(max(0, pw))); w.u32(UInt32(max(0, ph))); w.f32(Float(scale))
            return (.resize, w.data)
        case .key(let code, let down):
            w.u16(code); w.bool(down)
            return (.key, w.data)
        case .text(let s):
            return (.text, Data(s.utf8))
        case .pointerMove(let x, let y):
            w.f32(x); w.f32(y)
            return (.pointerMove, w.data)
        case .pointerButton(let b, let down, let x, let y):
            w.u8(b); w.bool(down); w.f32(x); w.f32(y)
            return (.pointerButton, w.data)
        case .scroll(let dx, let dy, let phase, let momentum):
            w.f32(dx); w.f32(dy); w.u8(phase.rawValue); w.u8(momentum.rawValue)
            return (.scroll, w.data)
        case .frameAck(let id):
            w.u32(id)
            return (.frameAck, w.data)
        case .requestKeyframe:
            return (.requestKeyframe, Data())
        case .ping(let t):
            w.u64(t)
            return (.ping, w.data)
        case .inputSourceToggle:
            return (.inputSourceToggle, Data())
        case .releaseAllKeys:
            return (.releaseAllKeys, Data())
        case .streamSettings(let s):
            return (.streamSettings, (try? json.encode(s)) ?? Data())
        case .clipboard(let text, let paste):
            w.bool(paste); w.raw(Data(text.utf8))
            return (.clipboard, w.data)
        case .helloAck(let h):
            return (.helloAck, (try? json.encode(h)) ?? Data())
        case .displayInfo(let h):
            return (.displayInfo, (try? json.encode(h)) ?? Data())
        case .videoFrame(let f):
            w = ByteWriter(capacity: f.sampleData.count + 64)
            w.u32(f.frameID)
            w.u8(f.isKeyframe ? 1 : 0)
            w.u8(f.codec.wireValue)
            w.u16(UInt16(clamping: f.width))
            w.u16(UInt16(clamping: f.height))
            w.u8(UInt8(clamping: f.parameterSets.count))
            for ps in f.parameterSets {
                w.u16(UInt16(clamping: ps.count))
                w.raw(ps)
            }
            w.raw(f.sampleData)
            return (.videoFrame, w.data)
        case .cursorImage(let c):
            w.f32(c.hotspotX); w.f32(c.hotspotY); w.f32(c.width); w.f32(c.height); w.raw(c.png)
            return (.cursorImage, w.data)
        case .cursorPosition(let x, let y):
            w.f32(x); w.f32(y)
            return (.cursorPosition, w.data)
        case .pong(let t):
            w.u64(t)
            return (.pong, w.data)
        case .sessionError(let s):
            return (.sessionError, Data(s.utf8))
        case .audio(let a):
            w = ByteWriter(capacity: a.samples.count + 8)
            w.u32(UInt32(a.sampleRate)); w.u8(UInt8(clamping: a.channels)); w.raw(a.samples)
            return (.audio, w.data)
        case .authChallenge(let nonce):
            return (.authChallenge, nonce)
        case .authResponse(let clientNonce, let proof):
            w.blob(clientNonce); w.blob(proof)
            return (.authResponse, w.data)
        case .authResult(let ok):
            w.bool(ok)
            return (.authResult, w.data)
        }
    }

    /// 인증 메시지는 항상 평문
    var isAuthMessage: Bool {
        switch self {
        case .authChallenge, .authResponse, .authResult: return true
        default: return false
        }
    }

    /// 헤더를 포함한 전송용 바이트
    func framed() -> Data {
        let (kind, payload) = encodedPayload()
        return Message.frame(kind: kind.rawValue, payload: payload)
    }

    static func frame(kind: UInt8, payload: Data) -> Data {
        var w = ByteWriter(capacity: payload.count + PadDeskProtocol.headerSize)
        w.u32(UInt32(payload.count))
        w.u8(kind)
        w.raw(payload)
        return w.data
    }

    // MARK: 디코딩

    static func decode(type: UInt8, payload: Data) throws -> Message {
        guard let kind = Kind(rawValue: type) else { throw DecodeError.unknownType(type) }
        var r = ByteReader(payload)
        let json = JSONDecoder()
        switch kind {
        case .hello:
            return .hello(try json.decode(ClientHello.self, from: payload))
        case .resize:
            return .resize(pixelWidth: Int(try r.u32()), pixelHeight: Int(try r.u32()), scale: Double(try r.f32()))
        case .key:
            return .key(code: try r.u16(), down: try r.bool())
        case .text:
            return .text(String(decoding: payload, as: UTF8.self))
        case .pointerMove:
            return .pointerMove(x: try r.f32(), y: try r.f32())
        case .pointerButton:
            return .pointerButton(button: try r.u8(), down: try r.bool(), x: try r.f32(), y: try r.f32())
        case .scroll:
            let dx = try r.f32(), dy = try r.f32()
            let phase = ScrollPhase(rawValue: try r.u8()) ?? .none
            let momentum = MomentumPhase(rawValue: try r.u8()) ?? .none
            return .scroll(dx: dx, dy: dy, phase: phase, momentum: momentum)
        case .frameAck:
            return .frameAck(try r.u32())
        case .requestKeyframe:
            return .requestKeyframe
        case .ping:
            return .ping(try r.u64())
        case .inputSourceToggle:
            return .inputSourceToggle
        case .releaseAllKeys:
            return .releaseAllKeys
        case .streamSettings:
            return .streamSettings(try json.decode(StreamSettings.self, from: payload))
        case .clipboard:
            let paste = try r.bool()
            return .clipboard(text: String(decoding: r.rest(), as: UTF8.self), paste: paste)
        case .helloAck:
            return .helloAck(try json.decode(HostHello.self, from: payload))
        case .displayInfo:
            return .displayInfo(try json.decode(HostHello.self, from: payload))
        case .videoFrame:
            let id = try r.u32()
            let flags = try r.u8()
            let codec = VideoCodec(wireValue: try r.u8())
            let width = Int(try r.u16())
            let height = Int(try r.u16())
            let count = Int(try r.u8())
            var sets: [Data] = []
            for _ in 0..<count {
                sets.append(try r.bytes(Int(try r.u16())))
            }
            return .videoFrame(VideoFrame(frameID: id, isKeyframe: flags & 1 != 0, codec: codec,
                                          width: width, height: height,
                                          parameterSets: sets, sampleData: r.rest()))
        case .cursorImage:
            let hx = try r.f32(), hy = try r.f32(), w = try r.f32(), h = try r.f32()
            return .cursorImage(CursorImage(hotspotX: hx, hotspotY: hy, width: w, height: h, png: r.rest()))
        case .cursorPosition:
            return .cursorPosition(x: try r.f32(), y: try r.f32())
        case .pong:
            return .pong(try r.u64())
        case .sessionError:
            return .sessionError(String(decoding: payload, as: UTF8.self))
        case .audio:
            let rate = Int(try r.u32())
            let channels = Int(try r.u8())
            return .audio(AudioChunk(sampleRate: rate, channels: channels, samples: r.rest()))
        case .authChallenge:
            return .authChallenge(nonce: payload)
        case .authResponse:
            return .authResponse(clientNonce: try r.blob(), proof: try r.blob())
        case .authResult:
            return .authResult(ok: try r.bool())
        }
    }
}

/// 단조 증가 시계 (나노초)
@inline(__always) func monotonicNanos() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}
