//! 리눅스에서 프로토콜·세션을 시험하는 가짜 구현. 실제 Windows 빌드에는 들어가지 않는다.
//! 영상은 ffmpeg로 미리 만든 Annex-B 파일을 재생하고, 입력은 표준 출력으로 찍어 테스트가 확인한다.

use crate::annexb;
use crate::backend::*;
use crate::keymap::{CommandMode, KeyTranslator};
use crate::protocol::*;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub struct MockBackend {
    pub video_path: String,
}

struct MockPipeline {
    frames: Vec<Vec<u8>>,
    pos: usize,
    last_capture: Instant,
    has_frame: bool,
    pending: Vec<(Vec<u8>, bool)>,
    width: u32,
    height: u32,
    cache: annexb::ParameterCache,
}

fn split_access_units(data: &[u8]) -> Vec<Vec<u8>> {
    // AUD(타입 9)로 프레임을 나눈다 (ffmpeg -x264-params aud=1)
    let mut starts = vec![];
    let mut i = 0;
    while i + 4 < data.len() {
        if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 && data[i + 3] & 0x1f == 9 {
            starts.push(i);
            i += 4;
        } else {
            i += 1;
        }
    }
    let mut out = vec![];
    for (k, &s) in starts.iter().enumerate() {
        let e = starts.get(k + 1).copied().unwrap_or(data.len());
        out.push(data[s..e].to_vec());
    }
    out
}

impl VideoPipeline for MockPipeline {
    fn configure(&mut self, req: &StreamRequest) -> Result<ConfiguredStream, String> {
        println!("EVENT configure mode={} client={}x{} fps={} codec={}", req.settings.display_mode.raw(), req.client_w, req.client_h, req.settings.frame_rate, req.settings.codec.title());
        let (w, h) = (640, 360);
        self.width = w;
        self.height = h;
        Ok(ConfiguredStream {
            mode: DisplayMode::MainDisplay,
            display_w: w,
            display_h: h,
            stream_w: w,
            stream_h: h,
            notice: if req.settings.display_mode != DisplayMode::MainDisplay {
                Some("시험 호스트는 현재 화면 모드만 지원합니다".to_string())
            } else {
                None
            },
            bounds: Rect { x: 0, y: 0, w: w as i32, h: h as i32 },
        })
    }

    fn poll_capture(&mut self, timeout_ms: u32) -> Result<CaptureEvent, String> {
        if self.last_capture.elapsed() >= Duration::from_millis(33) {
            self.last_capture = Instant::now();
            self.has_frame = true;
            return Ok(CaptureEvent::NewFrame);
        }
        std::thread::sleep(Duration::from_millis(timeout_ms.min(5) as u64));
        Ok(CaptureEvent::Idle)
    }

    fn has_frame(&self) -> bool {
        self.has_frame
    }

    fn encode_latest(&mut self, force_keyframe: bool, _bitrate: u32) -> Result<(), String> {
        if force_keyframe {
            self.pos = 0; // 파일 첫 프레임은 IDR
        }
        let f = self.frames[self.pos % self.frames.len()].clone();
        self.pos += 1;
        self.pending.push((f, force_keyframe));
        Ok(())
    }

    fn drain(&mut self, out: &mut Vec<Packet>) -> Result<(), String> {
        for (raw, _) in self.pending.drain(..) {
            let c = annexb::convert(VideoCodec::H264, &raw);
            self.cache.update(&c.parameter_sets);
            out.push(Packet {
                is_keyframe: c.is_keyframe,
                codec: VideoCodec::H264,
                width: self.width,
                height: self.height,
                parameter_sets: if c.is_keyframe { self.cache.get().to_vec() } else { vec![] },
                data: c.avcc,
            });
        }
        Ok(())
    }

    fn pending(&self) -> u32 {
        self.pending.len() as u32
    }

    fn set_bitrate(&mut self, bps: u32) {
        println!("EVENT bitrate {bps}");
    }

    fn encoder_name(&self) -> String {
        "mock".into()
    }
}

struct MockInput {
    translator: KeyTranslator,
}

impl InputSink for MockInput {
    fn key(&mut self, code: u16, down: bool, now: Instant) {
        let t = self.translator.key(code, down, now);
        println!("EVENT key code={code} down={down} out={:?}", t.events);
    }
    fn text(&mut self, text: &str) {
        println!("EVENT text {text:?}");
    }
    fn pointer_move(&mut self, x: f32, y: f32) {
        println!("EVENT move {x} {y}");
    }
    fn pointer_button(&mut self, button: u8, down: bool, x: f32, y: f32) {
        println!("EVENT button {button} {down} {x} {y}");
    }
    fn scroll(&mut self, dx: f32, dy: f32, phase: ScrollPhase, momentum: MomentumPhase) {
        println!("EVENT scroll {dx} {dy} {phase:?} {momentum:?}");
    }
    fn input_source_toggle(&mut self) {
        println!("EVENT toggle");
    }
    fn paste_shortcut(&mut self) {
        println!("EVENT paste");
    }
    fn release_all(&mut self) {
        println!("EVENT release_all {:?}", self.translator.release_all());
    }
    fn last_pointer_injection(&self) -> Option<Instant> {
        None
    }
}

struct MockCursor {
    sent: bool,
}

impl CursorSource for MockCursor {
    fn poll_image(&mut self) -> Option<CursorImage> {
        if self.sent {
            return None;
        }
        self.sent = true;
        let rgba = crate::cursorimg::from_mono(2, 2, &[0, 0, 1, 1], &[0, 1, 0, 1]);
        Some(CursorImage {
            hotspot_x: 1.0,
            hotspot_y: 1.0,
            width: 2.0,
            height: 2.0,
            png: crate::cursorimg::encode_png(2, 2, &rgba)?,
        })
    }
    fn invalidate(&mut self) {
        self.sent = false;
    }
    fn position(&self) -> Option<(i32, i32)> {
        Some((320, 180))
    }
}

struct MockClipboard {
    told: bool,
}

impl ClipboardSync for MockClipboard {
    fn poll_text(&mut self) -> Option<String> {
        if self.told {
            return None;
        }
        self.told = true;
        Some("호스트 클립보드".to_string())
    }
    fn set_text(&mut self, text: &str) {
        println!("EVENT clipboard {text:?}");
    }
}

impl Backend for MockBackend {
    fn host_name(&self) -> String {
        "시험 호스트".into()
    }
    fn make_pipeline(&self) -> Result<Box<dyn VideoPipeline>, String> {
        let data = std::fs::read(&self.video_path).map_err(|e| e.to_string())?;
        let frames = split_access_units(&data);
        if frames.is_empty() {
            return Err("시험 영상에 프레임이 없습니다".into());
        }
        Ok(Box::new(MockPipeline {
            frames,
            pos: 0,
            last_capture: Instant::now(),
            has_frame: false,
            pending: vec![],
            width: 640,
            height: 360,
            cache: Default::default(),
        }))
    }
    fn make_input(&self, _bounds: SharedBounds) -> Box<dyn InputSink> {
        Box::new(MockInput { translator: KeyTranslator::new(CommandMode::LikeCtrl) })
    }
    fn make_cursor_source(&self) -> Box<dyn CursorSource> {
        Box::new(MockCursor { sent: false })
    }
    fn make_clipboard(&self) -> Box<dyn ClipboardSync> {
        Box::new(MockClipboard { told: false })
    }
    fn run_audio(&self, stop: Arc<AtomicBool>, enabled: Arc<AtomicBool>, mut sink: AudioSink) {
        let samples = vec![0u8; 480 * 4];
        while !stop.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(10));
            if enabled.load(Ordering::Relaxed) {
                sink(48_000, 2, &samples);
            }
        }
    }
    fn session_activity(&self, connected: bool) {
        println!("EVENT activity {connected}");
    }
    fn restore_display(&self) {
        println!("EVENT restore_display");
    }
    fn advertise(&self, port: u16) {
        println!("EVENT listening {port}");
    }
    fn stop_advertising(&self) {}
}
