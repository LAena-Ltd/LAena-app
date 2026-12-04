//! iPad 앱(Shared/Protocol.swift)과 바이트 단위로 같은 메시지 형식.
//! 헤더: [u32 페이로드 길이][u8 타입], 숫자는 모두 빅엔디언.
//! iPad 앱을 고치지 않고 접속할 수 있어야 하므로 이 파일의 값은 Swift 쪽과 반드시 같아야 한다.

use serde_json::{json, Value};

pub const PROTOCOL_VERSION: i64 = 2;
pub const SERVICE_TYPE: &str = "_paddesk._tcp";
pub const DEFAULT_PORT: u16 = 50505;
pub const HEADER_SIZE: usize = 5;
pub const MAX_PAYLOAD: usize = 32 * 1024 * 1024;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum DisplayMode {
    Dedicated,
    Extended,
    MainDisplay,
}

impl DisplayMode {
    pub fn raw(self) -> &'static str {
        match self {
            DisplayMode::Dedicated => "dedicated",
            DisplayMode::Extended => "extended",
            DisplayMode::MainDisplay => "mainDisplay",
        }
    }
    pub fn from_raw(s: &str) -> Option<Self> {
        match s {
            "dedicated" => Some(DisplayMode::Dedicated),
            "extended" => Some(DisplayMode::Extended),
            "mainDisplay" => Some(DisplayMode::MainDisplay),
            _ => None,
        }
    }
    pub fn title(self) -> &'static str {
        match self {
            DisplayMode::Dedicated => "iPad 비율 맞춤",
            DisplayMode::Extended => "보조 모니터",
            DisplayMode::MainDisplay => "현재 화면 그대로",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum VideoCodec {
    H264,
    Hevc,
}

impl VideoCodec {
    pub fn wire(self) -> u8 {
        match self {
            VideoCodec::H264 => 0,
            VideoCodec::Hevc => 1,
        }
    }
    pub fn from_raw(s: &str) -> Option<Self> {
        match s {
            "h264" => Some(VideoCodec::H264),
            "hevc" => Some(VideoCodec::Hevc),
            _ => None,
        }
    }
    #[allow(dead_code)]
    pub fn title(self) -> &'static str {
        match self {
            VideoCodec::H264 => "H.264",
            VideoCodec::Hevc => "HEVC",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct StreamSettings {
    pub display_mode: DisplayMode,
    pub desktop_scale: f64,
    pub codec: VideoCodec,
    pub max_bitrate_mbps: i64,
    pub frame_rate: i64,
    pub resolution_scale: f64,
    pub local_cursor: bool,
    pub audio_enabled: bool,
}

impl Default for StreamSettings {
    fn default() -> Self {
        StreamSettings {
            display_mode: DisplayMode::Dedicated,
            desktop_scale: 2.0,
            codec: VideoCodec::H264,
            max_bitrate_mbps: 30,
            frame_rate: 60,
            resolution_scale: 1.0,
            local_cursor: true,
            audio_enabled: true,
        }
    }
}

impl StreamSettings {
    /// Swift의 init(from:)과 같이 없거나 잘못된 필드는 기본값으로 읽는다.
    pub fn from_json(v: &Value) -> StreamSettings {
        let mut s = StreamSettings::default();
        if let Some(m) = v.get("displayMode").and_then(Value::as_str).and_then(DisplayMode::from_raw) {
            s.display_mode = m;
        }
        if let Some(x) = v.get("desktopScale").and_then(Value::as_f64) {
            s.desktop_scale = x;
        }
        if let Some(c) = v.get("codec").and_then(Value::as_str).and_then(VideoCodec::from_raw) {
            s.codec = c;
        }
        if let Some(x) = v.get("maxBitrateMbps").and_then(Value::as_f64) {
            s.max_bitrate_mbps = x as i64;
        }
        if let Some(x) = v.get("frameRate").and_then(Value::as_f64) {
            s.frame_rate = x as i64;
        }
        if let Some(x) = v.get("resolutionScale").and_then(Value::as_f64) {
            s.resolution_scale = x;
        }
        if let Some(x) = v.get("localCursor").and_then(Value::as_bool) {
            s.local_cursor = x;
        }
        if let Some(x) = v.get("audioEnabled").and_then(Value::as_bool) {
            s.audio_enabled = x;
        }
        s
    }

    pub fn bitrate_bps(&self) -> u32 {
        (self.max_bitrate_mbps.clamp(2, 200) as u32) * 1_000_000
    }
}

#[derive(Clone, Debug)]
pub struct ClientHello {
    pub protocol_version: i64,
    pub device_name: String,
    pub pixel_width: i64,
    pub pixel_height: i64,
    #[allow(dead_code)]
    pub screen_scale: f64,
    pub settings: StreamSettings,
}

impl ClientHello {
    pub fn from_json(payload: &[u8]) -> Option<ClientHello> {
        let v: Value = serde_json::from_slice(payload).ok()?;
        Some(ClientHello {
            protocol_version: v.get("protocolVersion")?.as_i64()?,
            device_name: v.get("deviceName")?.as_str()?.to_string(),
            pixel_width: v.get("pixelWidth")?.as_f64()? as i64,
            pixel_height: v.get("pixelHeight")?.as_f64()? as i64,
            screen_scale: v.get("screenScale")?.as_f64()?,
            settings: StreamSettings::from_json(v.get("settings")?),
        })
    }
}

#[derive(Clone, Debug)]
pub struct HostHello {
    pub host_name: String,
    pub display_mode: DisplayMode,
    pub display_width: f64,
    pub display_height: f64,
    pub notice: Option<String>,
}

impl HostHello {
    fn to_json(&self) -> Vec<u8> {
        let mut v = json!({
            "protocolVersion": PROTOCOL_VERSION,
            "hostName": self.host_name,
            "displayMode": self.display_mode.raw(),
            "displayWidthPoints": self.display_width,
            "displayHeightPoints": self.display_height,
            // Windows에는 macOS식 권한 항목이 없으므로 항상 허용으로 알린다
            "screenRecordingGranted": true,
            "accessibilityGranted": true,
        });
        if let Some(n) = &self.notice {
            v["notice"] = json!(n);
        }
        serde_json::to_vec(&v).unwrap_or_default()
    }
}

#[derive(Clone, Debug)]
pub struct VideoFrame {
    pub frame_id: u32,
    pub is_keyframe: bool,
    pub codec: VideoCodec,
    pub width: u32,
    pub height: u32,
    /// 키프레임일 때 SPS/PPS(H.264) 또는 VPS/SPS/PPS(HEVC)
    pub parameter_sets: Vec<Vec<u8>>,
    /// AVCC 형식(4바이트 길이 접두) NAL 유닛들
    pub sample_data: Vec<u8>,
}

#[derive(Clone, Debug)]
pub struct CursorImage {
    pub hotspot_x: f32,
    pub hotspot_y: f32,
    pub width: f32,
    pub height: f32,
    pub png: Vec<u8>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum ScrollPhase {
    None,
    Began,
    Changed,
    Ended,
    Cancelled,
}

impl ScrollPhase {
    fn from_wire(v: u8) -> Self {
        match v {
            1 => ScrollPhase::Began,
            2 => ScrollPhase::Changed,
            4 => ScrollPhase::Ended,
            8 => ScrollPhase::Cancelled,
            _ => ScrollPhase::None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum MomentumPhase {
    None,
    Begin,
    Continue,
    End,
}

impl MomentumPhase {
    fn from_wire(v: u8) -> Self {
        match v {
            1 => MomentumPhase::Begin,
            2 => MomentumPhase::Continue,
            3 => MomentumPhase::End,
            _ => MomentumPhase::None,
        }
    }
}

pub mod kind {
    pub const HELLO: u8 = 1;
    pub const RESIZE: u8 = 2;
    pub const KEY: u8 = 3;
    pub const TEXT: u8 = 4;
    pub const POINTER_MOVE: u8 = 5;
    pub const POINTER_BUTTON: u8 = 6;
    pub const SCROLL: u8 = 7;
    pub const FRAME_ACK: u8 = 8;
    pub const REQUEST_KEYFRAME: u8 = 9;
    pub const PING: u8 = 10;
    pub const INPUT_SOURCE_TOGGLE: u8 = 11;
    pub const RELEASE_ALL_KEYS: u8 = 12;
    pub const STREAM_SETTINGS: u8 = 13;
    pub const CLIPBOARD: u8 = 40;
    pub const HELLO_ACK: u8 = 64;
    pub const DISPLAY_INFO: u8 = 65;
    pub const VIDEO_FRAME: u8 = 66;
    pub const CURSOR_IMAGE: u8 = 67;
    pub const CURSOR_POSITION: u8 = 68;
    pub const PONG: u8 = 69;
    pub const SESSION_ERROR: u8 = 70;
    pub const AUDIO: u8 = 71;
    pub const AUTH_CHALLENGE: u8 = 100;
    pub const AUTH_RESPONSE: u8 = 101;
    pub const AUTH_RESULT: u8 = 102;

    pub fn is_auth(t: u8) -> bool {
        (AUTH_CHALLENGE..=AUTH_RESULT).contains(&t)
    }
}

/// iPad → 호스트 메시지
#[derive(Clone, Debug)]
pub enum Incoming {
    Hello(ClientHello),
    Resize { width: i64, height: i64 },
    Key { code: u16, down: bool },
    Text(String),
    PointerMove { x: f32, y: f32 },
    PointerButton { button: u8, down: bool, x: f32, y: f32 },
    Scroll { dx: f32, dy: f32, phase: ScrollPhase, momentum: MomentumPhase },
    FrameAck(u32),
    RequestKeyframe,
    Ping(u64),
    InputSourceToggle,
    ReleaseAllKeys,
    StreamSettings(StreamSettings),
    Clipboard { text: String, paste: bool },
    AuthResponse { client_nonce: Vec<u8>, proof: Vec<u8> },
}

struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Reader { data, pos: 0 }
    }
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let end = self.pos.checked_add(n)?;
        let s = self.data.get(self.pos..end)?;
        self.pos = end;
        Some(s)
    }
    fn u8(&mut self) -> Option<u8> {
        Some(self.take(1)?[0])
    }
    fn bool(&mut self) -> Option<bool> {
        Some(self.u8()? != 0)
    }
    fn u16(&mut self) -> Option<u16> {
        Some(u16::from_be_bytes(self.take(2)?.try_into().ok()?))
    }
    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_be_bytes(self.take(4)?.try_into().ok()?))
    }
    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_be_bytes(self.take(8)?.try_into().ok()?))
    }
    fn f32(&mut self) -> Option<f32> {
        Some(f32::from_bits(self.u32()?))
    }
    fn blob(&mut self) -> Option<&'a [u8]> {
        let n = self.u32()? as usize;
        self.take(n)
    }
    fn rest(&mut self) -> &'a [u8] {
        let s = &self.data[self.pos..];
        self.pos = self.data.len();
        s
    }
}

/// 알 수 없거나 망가진 메시지는 None (Swift와 같이 무시)
pub fn decode_incoming(t: u8, payload: &[u8]) -> Option<Incoming> {
    let mut r = Reader::new(payload);
    Some(match t {
        kind::HELLO => Incoming::Hello(ClientHello::from_json(payload)?),
        kind::RESIZE => Incoming::Resize { width: r.u32()? as i64, height: r.u32()? as i64 },
        kind::KEY => Incoming::Key { code: r.u16()?, down: r.bool()? },
        kind::TEXT => Incoming::Text(String::from_utf8_lossy(payload).into_owned()),
        kind::POINTER_MOVE => Incoming::PointerMove { x: r.f32()?, y: r.f32()? },
        kind::POINTER_BUTTON => Incoming::PointerButton {
            button: r.u8()?,
            down: r.bool()?,
            x: r.f32()?,
            y: r.f32()?,
        },
        kind::SCROLL => {
            let dx = r.f32()?;
            let dy = r.f32()?;
            let phase = ScrollPhase::from_wire(r.u8()?);
            let momentum = MomentumPhase::from_wire(r.u8()?);
            Incoming::Scroll { dx, dy, phase, momentum }
        }
        kind::FRAME_ACK => Incoming::FrameAck(r.u32()?),
        kind::REQUEST_KEYFRAME => Incoming::RequestKeyframe,
        kind::PING => Incoming::Ping(r.u64()?),
        kind::INPUT_SOURCE_TOGGLE => Incoming::InputSourceToggle,
        kind::RELEASE_ALL_KEYS => Incoming::ReleaseAllKeys,
        kind::STREAM_SETTINGS => {
            let v: Value = serde_json::from_slice(payload).ok()?;
            Incoming::StreamSettings(StreamSettings::from_json(&v))
        }
        kind::CLIPBOARD => {
            let paste = r.bool()?;
            Incoming::Clipboard { text: String::from_utf8_lossy(r.rest()).into_owned(), paste }
        }
        kind::AUTH_RESPONSE => {
            let client_nonce = r.blob()?.to_vec();
            let proof = r.blob()?.to_vec();
            Incoming::AuthResponse { client_nonce, proof }
        }
        _ => return None,
    })
}

/// 호스트 → iPad 메시지. (타입, 페이로드)로 인코딩한다
pub fn encode_hello_ack(h: &HostHello) -> (u8, Vec<u8>) {
    (kind::HELLO_ACK, h.to_json())
}

pub fn encode_display_info(h: &HostHello) -> (u8, Vec<u8>) {
    (kind::DISPLAY_INFO, h.to_json())
}

pub fn encode_video_frame(f: &VideoFrame) -> (u8, Vec<u8>) {
    let extra: usize = f.parameter_sets.iter().map(|p| p.len() + 2).sum();
    let mut w = Vec::with_capacity(f.sample_data.len() + extra + 16);
    w.extend_from_slice(&f.frame_id.to_be_bytes());
    w.push(if f.is_keyframe { 1 } else { 0 });
    w.push(f.codec.wire());
    w.extend_from_slice(&(f.width.min(65535) as u16).to_be_bytes());
    w.extend_from_slice(&(f.height.min(65535) as u16).to_be_bytes());
    w.push(f.parameter_sets.len().min(255) as u8);
    for ps in f.parameter_sets.iter().take(255) {
        w.extend_from_slice(&(ps.len().min(65535) as u16).to_be_bytes());
        w.extend_from_slice(&ps[..ps.len().min(65535)]);
    }
    w.extend_from_slice(&f.sample_data);
    (kind::VIDEO_FRAME, w)
}

pub fn encode_cursor_image(c: &CursorImage) -> (u8, Vec<u8>) {
    let mut w = Vec::with_capacity(c.png.len() + 16);
    for v in [c.hotspot_x, c.hotspot_y, c.width, c.height] {
        w.extend_from_slice(&v.to_bits().to_be_bytes());
    }
    w.extend_from_slice(&c.png);
    (kind::CURSOR_IMAGE, w)
}

pub fn encode_cursor_position(x: f32, y: f32) -> (u8, Vec<u8>) {
    let mut w = Vec::with_capacity(8);
    w.extend_from_slice(&x.to_bits().to_be_bytes());
    w.extend_from_slice(&y.to_bits().to_be_bytes());
    (kind::CURSOR_POSITION, w)
}

pub fn encode_pong(t: u64) -> (u8, Vec<u8>) {
    (kind::PONG, t.to_be_bytes().to_vec())
}

pub fn encode_session_error(s: &str) -> (u8, Vec<u8>) {
    (kind::SESSION_ERROR, s.as_bytes().to_vec())
}

/// samples는 16비트 인터리브드 PCM (iPad와 같은 리틀엔디언 그대로)
pub fn encode_audio(sample_rate: u32, channels: u8, samples: &[u8]) -> (u8, Vec<u8>) {
    let mut w = Vec::with_capacity(samples.len() + 5);
    w.extend_from_slice(&sample_rate.to_be_bytes());
    w.push(channels);
    w.extend_from_slice(samples);
    (kind::AUDIO, w)
}

pub fn encode_clipboard(text: &str) -> (u8, Vec<u8>) {
    let mut w = Vec::with_capacity(text.len() + 1);
    w.push(0);
    w.extend_from_slice(text.as_bytes());
    (kind::CLIPBOARD, w)
}

pub fn encode_auth_challenge(nonce: &[u8]) -> (u8, Vec<u8>) {
    (kind::AUTH_CHALLENGE, nonce.to_vec())
}

pub fn encode_auth_result(ok: bool) -> (u8, Vec<u8>) {
    (kind::AUTH_RESULT, vec![if ok { 1 } else { 0 }])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Swift의 JSONEncoder가 만드는 모양 그대로
    const SWIFT_HELLO: &str = r#"{"protocolVersion":2,"deviceName":"배건우천재","pixelWidth":2360,"pixelHeight":1640,"screenScale":2,
        "settings":{"displayMode":"dedicated","desktopScale":1.6,"codec":"hevc","maxBitrateMbps":50,"frameRate":120,"resolutionScale":0.75,"localCursor":false,"audioEnabled":false}}"#;

    #[test]
    fn parses_client_hello_like_swift_encodes_it() {
        let h = ClientHello::from_json(SWIFT_HELLO.as_bytes()).unwrap();
        assert_eq!(h.protocol_version, 2);
        assert_eq!(h.device_name, "배건우천재");
        assert_eq!((h.pixel_width, h.pixel_height), (2360, 1640));
        assert_eq!(h.settings.display_mode, DisplayMode::Dedicated);
        assert_eq!(h.settings.codec, VideoCodec::Hevc);
        assert_eq!(h.settings.max_bitrate_mbps, 50);
        assert_eq!(h.settings.frame_rate, 120);
        assert_eq!(h.settings.resolution_scale, 0.75);
        assert!(!h.settings.local_cursor);
        assert!(!h.settings.audio_enabled);
    }

    #[test]
    fn missing_or_unknown_settings_fall_back_to_defaults() {
        let v: Value = serde_json::from_str(r#"{"displayMode":"nonsense","frameRate":30}"#).unwrap();
        let s = StreamSettings::from_json(&v);
        assert_eq!(s.display_mode, DisplayMode::Dedicated);
        assert_eq!(s.frame_rate, 30);
        assert_eq!(s.max_bitrate_mbps, 30);
    }

    #[test]
    fn host_hello_json_has_swift_field_names() {
        let h = HostHello {
            host_name: "PC".into(),
            display_mode: DisplayMode::MainDisplay,
            display_width: 1920.0,
            display_height: 1080.0,
            notice: None,
        };
        let (t, p) = encode_hello_ack(&h);
        assert_eq!(t, 64);
        let v: Value = serde_json::from_slice(&p).unwrap();
        assert_eq!(v["protocolVersion"], 2);
        assert_eq!(v["displayMode"], "mainDisplay");
        assert_eq!(v["displayWidthPoints"], 1920.0);
        assert_eq!(v["screenRecordingGranted"], true);
        assert!(v.get("notice").is_none());
    }

    #[test]
    fn video_frame_layout() {
        let f = VideoFrame {
            frame_id: 0x01020304,
            is_keyframe: true,
            codec: VideoCodec::H264,
            width: 1920,
            height: 1080,
            parameter_sets: vec![vec![0x67, 1], vec![0x68]],
            sample_data: vec![0, 0, 0, 1, 0x65],
        };
        let (t, p) = encode_video_frame(&f);
        assert_eq!(t, 66);
        assert_eq!(
            p,
            vec![1, 2, 3, 4, 1, 0, 0x07, 0x80, 0x04, 0x38, 2, 0, 2, 0x67, 1, 0, 1, 0x68, 0, 0, 0, 1, 0x65]
        );
    }

    #[test]
    fn decodes_input_messages() {
        let mut p = vec![];
        p.extend_from_slice(&0.25f32.to_bits().to_be_bytes());
        p.extend_from_slice(&0.5f32.to_bits().to_be_bytes());
        match decode_incoming(kind::POINTER_MOVE, &p) {
            Some(Incoming::PointerMove { x, y }) => assert_eq!((x, y), (0.25, 0.5)),
            other => panic!("{other:?}"),
        }
        match decode_incoming(kind::KEY, &[0, 0x24, 1]) {
            Some(Incoming::Key { code, down }) => assert_eq!((code, down), (0x24, true)),
            other => panic!("{other:?}"),
        }
        // 잘린 메시지와 모르는 타입은 무시
        assert!(decode_incoming(kind::KEY, &[0]).is_none());
        assert!(decode_incoming(200, &[]).is_none());
        // 길이가 터무니없는 blob은 범위 밖을 읽지 않는다
        assert!(decode_incoming(kind::AUTH_RESPONSE, &[0xff, 0xff, 0xff, 0xff, 1]).is_none());
    }
}
