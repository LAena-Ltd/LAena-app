//! 캡처 → 색 변환 → 인코딩을 묶는다. 어느 단계든 PC에 따라 실패할 수 있으므로 되는 경로로 자동 전환한다.

use super::capture::*;
use super::display::{DisplayManager, FitResult};
use super::encoder::{self, Encoder, MfEncoder, SoftwareEncoder};
use super::{mf, Options};
use crate::annexb::{self, ParameterCache};
use crate::backend::*;
use crate::flow;
use crate::nv12;
use crate::protocol::*;
use std::collections::HashSet;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};
use windows::Win32::Graphics::Dxgi::Common::DXGI_MODE_ROTATION_IDENTITY;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::{CoInitializeEx, CoUninitialize, COINIT_MULTITHREADED};

/// 첫 프레임이 이 시간 안에 안 나오면 그 인코더는 이 PC에서 동작하지 않는 것으로 본다
const FIRST_OUTPUT_TIMEOUT: Duration = Duration::from_millis(2500);
/// 잘 되다가 출력이 멈춘 경우
const STALL_TIMEOUT: Duration = Duration::from_secs(4);
/// Desktop Duplication을 이 시간 동안 못 살리면 GDI로 전환
const DXGI_RETRY_LIMIT: Duration = Duration::from_secs(4);
/// 키프레임을 요청했는데 이만큼 지나도 안 나오면 인코더를 새로 만든다
const KEYFRAME_PATIENCE: u32 = 8;

enum Capture {
    Dxgi(Box<DxgiCapture>),
    Gdi(Box<GdiCapture>),
}

impl Capture {
    fn rect(&self) -> DesktopRect {
        match self {
            Capture::Dxgi(c) => c.rect,
            Capture::Gdi(c) => c.rect,
        }
    }
}

#[derive(Clone)]
enum Attempt {
    Mft { activate: IMFActivate, codec: VideoCodec, name: String, d3d: bool },
    OpenH264,
}

impl Attempt {
    fn key(&self) -> String {
        match self {
            Attempt::Mft { name, d3d, codec, .. } => format!("{name}|{d3d}|{codec:?}"),
            Attempt::OpenH264 => "openh264".into(),
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
struct EncoderSpec {
    codec: VideoCodec,
    width: u32,
    height: u32,
    fps: u32,
}

pub struct WinPipeline {
    options: Arc<Options>,
    display: Arc<DisplayManager>,
    com_ok: bool,

    // 캡처
    choice: OutputChoice,
    show_cursor: bool,
    capture: Option<Capture>,
    force_gdi: bool,
    lost_since: Option<Instant>,
    last_retry: Instant,
    has_frame: bool,

    // 변환
    converter: Option<VideoConverter>,
    converter_failed: bool,
    nv12: Vec<u8>,

    // 인코딩
    encoder: Option<Box<dyn Encoder>>,
    spec: Option<EncoderSpec>,
    attempts: Vec<Attempt>,
    attempt_index: usize,
    bad: HashSet<String>,
    bitrate: u32,
    cache: ParameterCache,
    raw_output: Vec<Vec<u8>>,
    start: Instant,
    last_ts: i64,
    first_submit: Option<Instant>,
    last_output: Option<Instant>,
    awaiting_key: Option<u32>,

    stream_w: u32,
    stream_h: u32,
    resolution: f64,
    fps: u32,
}

impl WinPipeline {
    /// 스트림 스레드에서 호출한다 (COM은 스레드 단위로 초기화)
    pub fn new(options: Arc<Options>, display: Arc<DisplayManager>) -> Result<WinPipeline, String> {
        let com_ok = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).is_ok() };
        Ok(WinPipeline {
            options,
            display,
            com_ok,
            choice: OutputChoice::Primary,
            show_cursor: false,
            capture: None,
            force_gdi: false,
            lost_since: None,
            last_retry: Instant::now(),
            has_frame: false,
            converter: None,
            converter_failed: false,
            nv12: Vec::new(),
            encoder: None,
            spec: None,
            attempts: Vec::new(),
            attempt_index: 0,
            bad: HashSet::new(),
            bitrate: 30_000_000,
            cache: ParameterCache::default(),
            raw_output: Vec::new(),
            start: Instant::now(),
            last_ts: 0,
            first_submit: None,
            last_output: None,
            awaiting_key: None,
            stream_w: 0,
            stream_h: 0,
            resolution: 1.0,
            fps: 60,
        })
    }

    // ── 캡처 생성 ──

    /// `patient`면 해상도 전환 직후처럼 잠깐 실패하는 경우를 몇 번 다시 시도한다
    fn open_capture(&mut self, patient: bool) -> Result<(), String> {
        self.capture = None;
        self.converter = None;
        self.converter_failed = false;
        self.has_frame = false;
        // 표면을 직접 받는 인코더는 캡처 장치에 묶여 있으므로 함께 새로 만든다 (첫 프레임은 키프레임)
        if self.encoder.as_ref().is_some_and(|e| e.wants_texture()) {
            self.encoder = None;
        }
        let mut tries = if patient { 10 } else { 1 };
        while !self.force_gdi {
            tries -= 1;
            match DxgiCapture::new(self.choice, self.show_cursor) {
                Ok(c) => {
                    crate::logln!("캡처: DXGI {}x{} (회전 {})", c.rect.w, c.rect.h, c.rotation.0);
                    self.capture = Some(Capture::Dxgi(Box::new(c)));
                    self.lost_since = None;
                    return Ok(());
                }
                Err(DxgiError::Temporary(e)) => {
                    if tries > 0 {
                        std::thread::sleep(Duration::from_millis(250));
                        continue;
                    }
                    return Err(format!(
                        "지금은 화면을 캡처할 수 없습니다. Windows가 잠겨 있거나 관리자 확인 창이 떠 있으면 먼저 닫아 주세요.\n({e})"
                    ));
                }
                Err(DxgiError::Unsupported(e)) => {
                    crate::logln!("DXGI 캡처를 쓸 수 없어 GDI로 전환: {e}");
                    self.force_gdi = true;
                }
            }
        }
        let rect = primary_rect_gdi();
        let gdi = GdiCapture::new(rect, self.fps, self.show_cursor)?;
        crate::logln!("캡처: GDI {}x{}", rect.w, rect.h);
        self.capture = Some(Capture::Gdi(Box::new(gdi)));
        self.lost_since = None;
        Ok(())
    }

    // ── 인코더 ──

    fn build_attempts(&mut self, codec: VideoCodec) {
        self.attempts.clear();
        self.attempt_index = 0;
        let vendor = match &self.capture {
            Some(Capture::Dxgi(c)) => Some(c.vendor_id()),
            _ => None,
        };
        if let Some(api) = mf::api() {
            let codecs: &[VideoCodec] = match codec {
                VideoCodec::Hevc => &[VideoCodec::Hevc, VideoCodec::H264],
                VideoCodec::H264 => &[VideoCodec::H264],
            };
            for &c in codecs {
                let guid = match c {
                    VideoCodec::H264 => MFVideoFormat_H264,
                    VideoCodec::Hevc => MFVideoFormat_HEVC,
                };
                let hardware = api.enumerate(MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER, guid);
                if let Some(vendor) = vendor {
                    for a in &hardware {
                        if encoder::matches_vendor(a, vendor) {
                            self.attempts.push(Attempt::Mft { activate: a.clone(), codec: c, name: encoder::friendly_name(a), d3d: true });
                        }
                    }
                }
                for a in &hardware {
                    self.attempts.push(Attempt::Mft { activate: a.clone(), codec: c, name: encoder::friendly_name(a), d3d: false });
                }
            }
            let software = api.enumerate(
                MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT | MFT_ENUM_FLAG_LOCALMFT | MFT_ENUM_FLAG_SORTANDFILTER,
                MFVideoFormat_H264,
            );
            for a in &software {
                self.attempts.push(Attempt::Mft { activate: a.clone(), codec: VideoCodec::H264, name: encoder::friendly_name(a), d3d: false });
            }
        }
        self.attempts.push(Attempt::OpenH264);
    }

    /// 다음 후보로 인코더를 만든다. 전부 실패하면 Err
    fn create_encoder(&mut self) -> Result<(), String> {
        self.encoder = None;
        self.first_submit = None;
        self.last_output = None;
        self.awaiting_key = None;
        self.cache = ParameterCache::default();
        let Some(spec) = self.spec else { return Err("인코더 설정 없음".into()) };
        while self.attempt_index < self.attempts.len() {
            let attempt = self.attempts[self.attempt_index].clone();
            let key = attempt.key();
            if self.bad.contains(&key) {
                self.attempt_index += 1;
                continue;
            }
            let created: Result<Box<dyn Encoder>, String> = match &attempt {
                Attempt::Mft { activate, codec, d3d, .. } => {
                    let device = if *d3d { self.encoder_device() } else { None };
                    if *d3d && device.is_none() {
                        Err("GPU 변환을 쓸 수 없음".to_string())
                    } else {
                        MfEncoder::new(activate.clone(), *codec, spec.width, spec.height, spec.fps, self.bitrate, device.as_ref())
                            .map(|e| Box::new(e) as Box<dyn Encoder>)
                    }
                }
                Attempt::OpenH264 => SoftwareEncoder::new(spec.width, spec.height, spec.fps, self.bitrate)
                    .map(|e| Box::new(e) as Box<dyn Encoder>),
            };
            match created {
                Ok(e) => {
                    if let Some(h) = e.header() {
                        self.cache.seed_from_annexb(e.codec(), &h);
                    }
                    self.encoder = Some(e);
                    return Ok(());
                }
                Err(text) => {
                    crate::logln!("인코더 실패 [{key}]: {text}");
                    self.bad.insert(key);
                    self.attempt_index += 1;
                }
            }
        }
        Err("사용할 수 있는 영상 인코더가 없습니다.".into())
    }

    fn encoder_device(&mut self) -> Option<windows::Win32::Graphics::Direct3D11::ID3D11Device> {
        self.ensure_converter();
        if self.converter.is_none() {
            return None;
        }
        match &self.capture {
            Some(Capture::Dxgi(c)) => Some(c.gpu.device.clone()),
            _ => None,
        }
    }

    /// 지금 인코더를 포기하고 다음 후보로
    fn fail_encoder(&mut self, why: &str) -> Result<(), String> {
        if let Some(a) = self.attempts.get(self.attempt_index) {
            let key = a.key();
            crate::logln!("인코더 교체 [{key}]: {why}");
            self.bad.insert(key);
        }
        self.attempt_index += 1;
        self.create_encoder()
    }

    fn ensure_converter(&mut self) {
        if self.converter.is_some() || self.converter_failed {
            return;
        }
        let Some(Capture::Dxgi(c)) = &self.capture else { return };
        let Some(latest) = &c.latest else { return };
        let (w, h) = c.texture_size();
        match VideoConverter::new(&c.gpu, latest, w, h, self.stream_w, self.stream_h, c.rotation, self.fps) {
            Ok(v) => self.converter = Some(v),
            Err(e) => {
                crate::logln!("GPU 색 변환을 쓸 수 없음: {e}");
                self.converter_failed = true;
                // 회전된 모니터는 CPU 변환이 처리하지 못하므로 GDI로
                if c.rotation != DXGI_MODE_ROTATION_IDENTITY {
                    self.force_gdi = true;
                    let _ = self.open_capture(false);
                }
            }
        }
    }

    /// 최신 화면을 메모리 NV12로 만든다
    fn make_nv12_from_capture(&mut self) -> Result<(), String> {
        let (w, h) = (self.stream_w as usize, self.stream_h as usize);
        self.nv12.resize(w * h * 3 / 2, 0);
        let mut buffer = std::mem::take(&mut self.nv12);
        let result = match &mut self.capture {
            Some(Capture::Dxgi(c)) => {
                let r = c.map_bgra().map(|b| nv12::bgra_to_nv12(b.data, b.stride, b.w, b.h, &mut buffer, w, h));
                c.unmap();
                r
            }
            Some(Capture::Gdi(c)) => match c.bgra() {
                Some(b) => {
                    nv12::bgra_to_nv12(b.data, b.stride, b.w, b.h, &mut buffer, w, h);
                    Ok(())
                }
                None => Err("아직 화면이 없습니다".to_string()),
            },
            None => Err("캡처 없음".to_string()),
        };
        self.nv12 = buffer;
        result
    }

    fn submit_once(&mut self, force: bool, ts: i64) -> Result<(), String> {
        let wants_texture = self.encoder.as_ref().ok_or("인코더 없음")?.wants_texture();
        if wants_texture {
            self.ensure_converter();
            let texture = self.converter.as_mut().ok_or("GPU 변환기 없음")?.convert()?;
            return self.encoder.as_mut().ok_or("인코더 없음")?.submit_texture(&texture, force, ts);
        }
        self.ensure_converter();
        if let Some(converter) = self.converter.as_mut() {
            let texture = converter.convert()?;
            let mut buffer = std::mem::take(&mut self.nv12);
            let read = converter.read_nv12(&texture, &mut buffer);
            self.nv12 = buffer;
            read?;
        } else {
            self.make_nv12_from_capture()?;
        }
        let buffer = std::mem::take(&mut self.nv12);
        let result = self.encoder.as_mut().ok_or("인코더 없음")?.submit_nv12(&buffer, force, ts);
        self.nv12 = buffer;
        result
    }
}

impl VideoPipeline for WinPipeline {
    fn configure(&mut self, req: &StreamRequest) -> Result<ConfiguredStream, String> {
        let s = req.settings;
        let mut notice = None;
        let mut mode = s.display_mode;
        let mut choice = OutputChoice::Primary;

        match s.display_mode {
            DisplayMode::MainDisplay => self.display.restore(),
            DisplayMode::Dedicated => {
                if self.options.auto_resolution.load(Ordering::Relaxed) {
                    match self.display.fit_primary(req.client_w, req.client_h, s.desktop_scale) {
                        FitResult::Changed { w, h } => {
                            crate::logln!("연결 중 해상도 {w}x{h}");
                            notice = Some(format!("iPad 비율에 맞춰 PC 해상도를 {w}×{h}로 바꿨습니다. 연결을 끊으면 원래대로 돌아갑니다."));
                            // 해상도 전환 직후에는 화면 복제가 잠시 실패한다
                            std::thread::sleep(Duration::from_millis(600));
                        }
                        FitResult::Unchanged => {}
                        FitResult::Failed(e) => {
                            crate::logln!("{e}");
                            notice = Some("모니터 해상도를 바꾸지 못해 현재 화면을 그대로 보여줍니다.".to_string());
                        }
                    }
                } else {
                    self.display.restore();
                    mode = DisplayMode::MainDisplay;
                }
            }
            DisplayMode::Extended => {
                self.display.restore();
                if has_secondary_output() {
                    choice = OutputChoice::Secondary;
                } else {
                    mode = DisplayMode::MainDisplay;
                    notice = Some("Windows에는 확장 모니터를 자동으로 만들 수 없어 현재 화면을 보여줍니다. 보조 모니터나 가상 디스플레이 드라이버가 있으면 그 화면을 보여줍니다.".to_string());
                }
            }
        }

        let show_cursor = !s.local_cursor;
        self.fps = s.frame_rate.clamp(1, 120) as u32;
        self.resolution = s.resolution_scale;
        let need_new = self.capture.is_none() || self.choice != choice || self.show_cursor != show_cursor;
        self.choice = choice;
        self.show_cursor = show_cursor;
        // 해상도가 바뀌었으면 다시 만든다
        let same = match self.capture.as_ref() {
            Some(Capture::Dxgi(c)) => output_rect(self.choice) == Some(c.rect),
            Some(Capture::Gdi(c)) => primary_rect_gdi() == c.rect,
            None => false,
        };
        if need_new || !same {
            self.open_capture(true)?;
        }

        let rect = self.capture.as_ref().ok_or("캡처 없음")?.rect();
        let (stream_w, stream_h) = flow::stream_size(rect.w as u32, rect.h as u32, req.client_w, req.client_h, s.resolution_scale);
        if (stream_w, stream_h) != (self.stream_w, self.stream_h) {
            self.converter = None;
            self.converter_failed = false;
        }
        self.stream_w = stream_w;
        self.stream_h = stream_h;

        let spec = EncoderSpec { codec: s.codec, width: stream_w, height: stream_h, fps: self.fps };
        if self.spec != Some(spec) {
            // 새 크기·코덱이면 후보 목록부터 다시. 이미 실패한 인코더는 건너뛴다
            self.spec = Some(spec);
            self.encoder = None;
        }

        Ok(ConfiguredStream {
            mode,
            display_w: rect.w as u32,
            display_h: rect.h as u32,
            stream_w,
            stream_h,
            notice,
            bounds: Rect { x: rect.x, y: rect.y, w: rect.w, h: rect.h },
        })
    }

    fn poll_capture(&mut self, timeout_ms: u32) -> Result<CaptureEvent, String> {
        let polled = match &mut self.capture {
            Some(Capture::Dxgi(c)) => c.poll(timeout_ms)?,
            Some(Capture::Gdi(c)) => c.poll(timeout_ms)?,
            None => Poll::Lost,
        };
        match polled {
            Poll::Idle => Ok(CaptureEvent::Idle),
            Poll::NewFrame => {
                self.has_frame = true;
                // 첫 화면이 들어온 뒤에야 표면 크기를 알 수 있다
                Ok(CaptureEvent::NewFrame)
            }
            Poll::Lost => {
                let now = Instant::now();
                let since = *self.lost_since.get_or_insert(now);
                if now.duration_since(self.last_retry) < Duration::from_millis(250) {
                    std::thread::sleep(Duration::from_millis(timeout_ms.min(20) as u64));
                    return Ok(CaptureEvent::Idle);
                }
                self.last_retry = now;
                let old_rect = self.capture.as_ref().map(|c| c.rect());
                match self.open_capture(false) {
                    Ok(()) => {
                        // 복구됨: 크기가 바뀌었으면 다시 구성
                        let new_rect = self.capture.as_ref().map(|c| c.rect());
                        if new_rect != old_rect {
                            return Ok(CaptureEvent::DisplayChanged);
                        }
                        Ok(CaptureEvent::Idle)
                    }
                    Err(e) => {
                        if now.duration_since(since) > DXGI_RETRY_LIMIT && !e.contains("잠겨") {
                            self.force_gdi = true;
                        }
                        // 잠금 화면은 풀릴 때까지 조용히 기다린다
                        Ok(CaptureEvent::Idle)
                    }
                }
            }
        }
    }

    fn has_frame(&self) -> bool {
        self.has_frame
    }

    fn encode_latest(&mut self, force_keyframe: bool, bitrate: u32) -> Result<(), String> {
        self.bitrate = bitrate;
        if self.encoder.is_none() {
            let spec = self.spec.ok_or("인코더 설정 없음")?;
            self.build_attempts(spec.codec);
            self.create_encoder()?;
        }
        // 시간은 반드시 늘어나야 한다
        let mut ts = (self.start.elapsed().as_nanos() / 100) as i64;
        if ts <= self.last_ts {
            ts = self.last_ts + 1;
        }
        self.last_ts = ts;
        let mut force = force_keyframe;
        loop {
            match self.submit_once(force, ts) {
                Ok(()) => break,
                Err(e) => {
                    self.fail_encoder(&e)?;
                    force = true;
                }
            }
        }
        if self.first_submit.is_none() {
            self.first_submit = Some(Instant::now());
        }
        if force && self.awaiting_key.is_none() {
            self.awaiting_key = Some(0);
        }
        Ok(())
    }

    fn drain(&mut self, out: &mut Vec<Packet>) -> Result<(), String> {
        let Some(enc) = self.encoder.as_mut() else { return Ok(()) };
        let codec = enc.codec();
        let mut raw = std::mem::take(&mut self.raw_output);
        let drained = enc.drain(&mut raw);
        let mut keyframe_failed = false;
        for bytes in raw.drain(..) {
            let c = annexb::convert(codec, &bytes);
            self.cache.update(&c.parameter_sets);
            if c.is_keyframe && self.cache.get().is_empty() {
                // 스트림 안에 없으면 인코더 출력 형식에서 가져온다 (첫 출력 뒤에야 채워지는 경우가 있다)
                if let Some(header) = self.encoder.as_ref().and_then(|e| e.header()) {
                    self.cache.seed_from_annexb(codec, &header);
                }
            }
            if c.avcc.is_empty() {
                continue;
            }
            self.last_output = Some(Instant::now());
            if let Some(count) = self.awaiting_key {
                if c.is_keyframe {
                    self.awaiting_key = None;
                } else if count + 1 >= KEYFRAME_PATIENCE {
                    keyframe_failed = true;
                } else {
                    self.awaiting_key = Some(count + 1);
                }
            }
            out.push(Packet {
                is_keyframe: c.is_keyframe,
                codec,
                width: self.stream_w,
                height: self.stream_h,
                parameter_sets: if c.is_keyframe { self.cache.get().to_vec() } else { Vec::new() },
                data: c.avcc,
            });
        }
        self.raw_output = raw;

        if let Err(e) = drained {
            self.fail_encoder(&e)?;
            return Ok(());
        }
        if keyframe_failed {
            // 이 드라이버는 키프레임 요청을 듣지 않음 → 새로 만들면 첫 프레임이 키프레임
            crate::logln!("키프레임 요청에 응답하지 않아 인코더를 다시 만듭니다");
            self.create_encoder()?;
            return Ok(());
        }
        // 인코더가 멈췄는지 감시
        let now = Instant::now();
        match (self.first_submit, self.last_output) {
            (Some(first), None) if now.duration_since(first) > FIRST_OUTPUT_TIMEOUT => {
                self.fail_encoder("첫 프레임이 나오지 않음")?;
            }
            (Some(_), Some(last))
                if now.duration_since(last) > STALL_TIMEOUT && self.encoder.as_ref().is_some_and(|e| e.pending() > 0) =>
            {
                self.fail_encoder("출력이 멈춤")?;
            }
            _ => {}
        }
        Ok(())
    }

    fn pending(&self) -> u32 {
        self.encoder.as_ref().map_or(0, |e| e.pending())
    }

    fn set_bitrate(&mut self, bps: u32) {
        self.bitrate = bps;
        if let Some(e) = self.encoder.as_mut() {
            e.set_bitrate(bps);
        }
    }

    fn encoder_name(&self) -> String {
        let name = self.encoder.as_ref().map_or_else(|| "-".to_string(), |e| e.name());
        let capture = match self.capture {
            Some(Capture::Dxgi(_)) => "DXGI",
            Some(Capture::Gdi(_)) => "GDI",
            None => "-",
        };
        format!("{name} · {capture}")
    }
}

impl Drop for WinPipeline {
    fn drop(&mut self) {
        // COM 객체를 먼저 풀고 COM을 내린다
        self.encoder = None;
        self.attempts.clear();
        self.converter = None;
        self.capture = None;
        if self.com_ok {
            unsafe { CoUninitialize() };
        }
    }
}
