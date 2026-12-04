//! 운영체제별 구현(화면 캡처·인코더·입력 주입 등)과 공통 세션 코드 사이의 경계.
//! Windows 구현은 win/, 리눅스에서 프로토콜을 시험하는 가짜 구현은 mock.rs에 있다.

use crate::protocol::{CursorImage, DisplayMode, MomentumPhase, ScrollPhase, StreamSettings, VideoCodec};
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, RwLock};
use std::time::Instant;

/// 스트리밍 중인 모니터의 가상 데스크톱 좌표 (픽셀)
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

pub type SharedBounds = Arc<RwLock<Rect>>;

#[derive(Clone, Copy, Debug)]
pub struct StreamRequest {
    pub settings: StreamSettings,
    pub client_w: i64,
    pub client_h: i64,
}

#[derive(Clone, Debug)]
pub struct ConfiguredStream {
    pub mode: DisplayMode,
    pub display_w: u32,
    pub display_h: u32,
    pub stream_w: u32,
    pub stream_h: u32,
    pub notice: Option<String>,
    pub bounds: Rect,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CaptureEvent {
    Idle,
    NewFrame,
    /// 해상도가 바뀌는 등 다시 구성해야 함
    DisplayChanged,
}

#[derive(Debug)]
pub struct Packet {
    pub is_keyframe: bool,
    pub codec: VideoCodec,
    pub width: u32,
    pub height: u32,
    pub parameter_sets: Vec<Vec<u8>>,
    pub data: Vec<u8>,
}

/// 캡처 + 인코딩. 만든 스레드에서만 사용한다 (COM/D3D 객체가 스레드에 묶여 있음)
pub trait VideoPipeline {
    fn configure(&mut self, req: &StreamRequest) -> Result<ConfiguredStream, String>;
    /// 새 화면을 최대 timeout_ms 기다린다. 새 화면은 내부에 "최신 화면"으로 보관
    fn poll_capture(&mut self, timeout_ms: u32) -> Result<CaptureEvent, String>;
    fn has_frame(&self) -> bool;
    /// 최신 화면을 인코더에 넣는다
    fn encode_latest(&mut self, force_keyframe: bool, bitrate: u32) -> Result<(), String>;
    /// 완성된 압축 프레임을 꺼낸다
    fn drain(&mut self, out: &mut Vec<Packet>) -> Result<(), String>;
    /// 인코더에 들어가 아직 나오지 않은 프레임 수
    fn pending(&self) -> u32;
    fn set_bitrate(&mut self, bps: u32);
    fn encoder_name(&self) -> String;
}

/// iPad 입력을 운영체제에 주입한다
pub trait InputSink: Send {
    fn key(&mut self, code: u16, down: bool, now: Instant);
    fn text(&mut self, text: &str);
    fn pointer_move(&mut self, x: f32, y: f32);
    fn pointer_button(&mut self, button: u8, down: bool, x: f32, y: f32);
    fn scroll(&mut self, dx: f32, dy: f32, phase: ScrollPhase, momentum: MomentumPhase);
    fn input_source_toggle(&mut self);
    fn paste_shortcut(&mut self);
    fn release_all(&mut self);
    fn last_pointer_injection(&self) -> Option<Instant>;
}

pub trait CursorSource: Send {
    /// 커서 모양이 바뀌었으면 새 이미지
    fn poll_image(&mut self) -> Option<CursorImage>;
    /// 다음 poll_image에서 현재 모양을 다시 보내게 한다
    fn invalidate(&mut self);
    /// 가상 데스크톱 좌표 (픽셀)
    fn position(&self) -> Option<(i32, i32)>;
}

pub trait ClipboardSync: Send {
    /// 호스트 쪽에서 새로 복사한 텍스트
    fn poll_text(&mut self) -> Option<String>;
    fn set_text(&mut self, text: &str);
}

/// (샘플레이트, 채널 수, 16비트 인터리브드 PCM)
pub type AudioSink = Box<dyn FnMut(u32, u8, &[u8]) + Send>;

pub trait Backend: Send + Sync + 'static {
    fn host_name(&self) -> String;
    fn make_pipeline(&self) -> Result<Box<dyn VideoPipeline>, String>;
    fn make_input(&self, bounds: SharedBounds) -> Box<dyn InputSink>;
    fn make_cursor_source(&self) -> Box<dyn CursorSource>;
    fn make_clipboard(&self) -> Box<dyn ClipboardSync>;
    /// stop이 켜질 때까지 블로킹으로 시스템 소리를 보낸다. enabled가 꺼져 있으면 버린다
    fn run_audio(&self, stop: Arc<AtomicBool>, enabled: Arc<AtomicBool>, sink: AudioSink);
    /// 잠자기 방지 상태 갱신
    fn session_activity(&self, connected: bool);
    /// 세션 때문에 바꾼 해상도를 원래대로
    fn restore_display(&self);
    /// 네트워크에 서비스를 알림 (포트가 정해진 뒤 호출)
    fn advertise(&self, port: u16);
    /// 프로그램을 끝낼 때 알림 해제
    fn stop_advertising(&self);
}
