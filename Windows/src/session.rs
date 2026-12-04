//! iPad 한 대와의 연결 (Host/ClientSession.swift에 대응).
//! - 세션 스레드: 메시지 수신, 인증, 입력 주입 (입력은 큐를 거치지 않아 지연이 없다)
//! - 스트림 스레드: 캡처 → 인코딩 → 전송, 흐름 제어
//! - 보조 스레드: 커서·클립보드 감시, 시스템 소리

use crate::auth;
use crate::backend::*;
use crate::conn::{self, Conn, ConnReader};
use crate::flow::FlowControl;
use crate::protocol::*;
use crate::server::{PendingToken, Server, SessionStatus};
use std::net::TcpStream;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, RwLock};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

/// 화면이 멈춘 뒤 화질을 끌어올리려고 최신 화면을 몇 번 더 인코딩한다 (글자가 또렷해진다)
const REFRESH_FRAMES: u32 = 4;
const REFRESH_INTERVAL: Duration = Duration::from_millis(120);
const AUTH_TIMEOUT: Duration = Duration::from_secs(15);

/// 세션 스레드 → 스트림 스레드
struct StreamCtrl {
    stop: AtomicBool,
    last_ack: AtomicU32,
    keyframe_requested: AtomicBool,
    reconfigure_gen: AtomicU64,
    request: Mutex<StreamRequest>,
    started: AtomicBool,
    audio_enabled: Arc<AtomicBool>,
}

/// 세션이 완전히 끝났는지 기다리는 데 쓴다 (새 세션이 화면 캡처를 넘겨받기 전에)
#[derive(Default)]
pub struct Finished {
    done: Mutex<bool>,
    cv: Condvar,
}

impl Finished {
    pub fn set(&self) {
        *self.done.lock().unwrap() = true;
        self.cv.notify_all();
    }
    pub fn wait(&self, timeout: Duration) {
        let guard = self.done.lock().unwrap();
        let _ = self.cv.wait_timeout_while(guard, timeout, |d| !*d);
    }
}

struct Session {
    id: u64,
    server: Arc<Server>,
    token: PendingToken,
    conn: Conn,
    finished: Arc<Finished>,
    server_nonce: [u8; 32],
    authenticated: bool,
    hello: Option<ClientHello>,
    input: Arc<Mutex<Box<dyn InputSink>>>,
    clipboard: Arc<Mutex<Box<dyn ClipboardSync>>>,
    bounds: SharedBounds,
    ctrl: Option<Arc<StreamCtrl>>,
    threads: Vec<JoinHandle<()>>,
}

pub fn run(stream: TcpStream, server: Arc<Server>, id: u64, token: PendingToken) {
    let _ = stream.set_nodelay(true); // Nagle 끄기: 키 입력을 즉시 전송
    let sock = socket2::SockRef::from(&stream);
    let _ = sock.set_tcp_keepalive(
        &socket2::TcpKeepalive::new().with_time(Duration::from_secs(4)).with_interval(Duration::from_secs(2)),
    );
    let _ = stream.set_read_timeout(Some(AUTH_TIMEOUT));
    let reader_stream = match stream.try_clone() {
        Ok(s) => s,
        Err(_) => return,
    };
    let (conn, mut reader) = conn::start(stream);
    let bounds: SharedBounds = Arc::new(RwLock::new(Rect::default()));
    let backend = server.backend();
    let mut session = Session {
        id,
        server: server.clone(),
        token,
        conn: conn.clone(),
        finished: Arc::new(Finished::default()),
        server_nonce: auth::random_nonce(),
        authenticated: false,
        hello: None,
        input: Arc::new(Mutex::new(backend.make_input(bounds.clone()))),
        clipboard: Arc::new(Mutex::new(backend.make_clipboard())),
        bounds,
        ctrl: None,
        threads: Vec::new(),
    };
    conn.send(encode_auth_challenge(&session.server_nonce));

    loop {
        let (t, payload) = match reader.next() {
            Ok(m) => m,
            Err(e) => {
                crate::logln!("세션 {id}: 연결 종료 ({e})");
                break;
            }
        };
        if let Some(message) = decode_incoming(t, &payload) {
            if !session.handle(message, &mut reader, &reader_stream) {
                break;
            }
        }
    }
    session.finish();
}

impl Session {
    /// false를 돌려주면 세션 종료
    fn handle(&mut self, message: Incoming, reader: &mut ConnReader, stream: &TcpStream) -> bool {
        if let Incoming::AuthResponse { client_nonce, proof } = &message {
            return self.handle_auth(client_nonce, proof, reader);
        }
        if !self.authenticated {
            return true;
        }
        if let Incoming::Hello(h) = message {
            return self.handle_hello(h, stream);
        }
        if self.hello.is_none() {
            return true;
        }
        match message {
            Incoming::Resize { width, height } => {
                let ctrl = self.ctrl.as_ref().unwrap();
                let mut req = ctrl.request.lock().unwrap();
                req.client_w = width;
                req.client_h = height;
                drop(req);
                ctrl.reconfigure_gen.fetch_add(1, Ordering::SeqCst);
            }
            Incoming::StreamSettings(s) => {
                let ctrl = self.ctrl.as_ref().unwrap();
                ctrl.audio_enabled.store(s.audio_enabled, Ordering::Relaxed);
                ctrl.request.lock().unwrap().settings = s;
                ctrl.reconfigure_gen.fetch_add(1, Ordering::SeqCst);
            }
            Incoming::Key { code, down } => self.input.lock().unwrap().key(code, down, Instant::now()),
            Incoming::Text(text) => self.input.lock().unwrap().text(&text),
            Incoming::PointerMove { x, y } => self.input.lock().unwrap().pointer_move(x, y),
            Incoming::PointerButton { button, down, x, y } => {
                self.input.lock().unwrap().pointer_button(button, down, x, y)
            }
            Incoming::Scroll { dx, dy, phase, momentum } => {
                self.input.lock().unwrap().scroll(dx, dy, phase, momentum)
            }
            Incoming::FrameAck(id) => {
                self.ctrl.as_ref().unwrap().last_ack.store(id, Ordering::Relaxed);
            }
            Incoming::RequestKeyframe => {
                self.ctrl.as_ref().unwrap().keyframe_requested.store(true, Ordering::Relaxed);
            }
            Incoming::Ping(t) => self.conn.send(encode_pong(t)),
            Incoming::InputSourceToggle => self.input.lock().unwrap().input_source_toggle(),
            Incoming::ReleaseAllKeys => self.input.lock().unwrap().release_all(),
            Incoming::Clipboard { text, paste } => {
                self.clipboard.lock().unwrap().set_text(&text);
                if paste {
                    // 클립보드가 반영될 시간을 주고 붙여넣기 (입력 처리를 막지 않도록 따로)
                    let input = self.input.clone();
                    thread::spawn(move || {
                        thread::sleep(Duration::from_millis(80));
                        input.lock().unwrap().paste_shortcut();
                    });
                }
            }
            Incoming::Hello(_) | Incoming::AuthResponse { .. } => {}
        }
        true
    }

    fn handle_auth(&mut self, client_nonce: &[u8], proof: &[u8], reader: &mut ConnReader) -> bool {
        if self.authenticated {
            return true;
        }
        self.server.throttle_auth_attempt();
        let password = self.server.password();
        if auth::verify(&password, &self.server_nonce, client_nonce, proof) {
            self.server.auth_succeeded();
            self.authenticated = true;
            self.conn.send(encode_auth_result(true));
            let (c2s, s2c) = auth::session_keys(&password, &self.server_nonce, client_nonce);
            self.conn.enable_send_encryption(s2c);
            reader.enable_encryption(c2s);
            true
        } else {
            crate::logln!("세션 {}: 비밀번호가 틀렸습니다", self.id);
            self.server.auth_failed();
            self.conn.send(encode_auth_result(false));
            thread::sleep(Duration::from_millis(500));
            false
        }
    }

    fn handle_hello(&mut self, h: ClientHello, stream: &TcpStream) -> bool {
        if self.hello.is_some() {
            return true;
        }
        if h.protocol_version != PROTOCOL_VERSION {
            self.conn.send(encode_session_error("앱 버전이 서로 다릅니다. iPad 앱과 호스트를 같은 버전으로 설치하세요."));
            thread::sleep(Duration::from_millis(500));
            return false;
        }
        crate::logln!("세션 {}: {} {}x{} 연결", self.id, h.device_name, h.pixel_width, h.pixel_height);
        let _ = stream.set_read_timeout(None);
        self.token.release();
        let request = StreamRequest { settings: h.settings, client_w: h.pixel_width, client_h: h.pixel_height };
        let device = h.device_name.clone();
        self.hello = Some(h);

        // 이전 세션을 먼저 완전히 끝낸다 (화면 캡처는 한 번에 하나만 가능)
        self.server.activate(self.id, self.conn.clone(), self.finished.clone(), &device);

        let audio_enabled = Arc::new(AtomicBool::new(request.settings.audio_enabled));
        let ctrl = Arc::new(StreamCtrl {
            stop: AtomicBool::new(false),
            last_ack: AtomicU32::new(0),
            keyframe_requested: AtomicBool::new(false),
            reconfigure_gen: AtomicU64::new(1),
            request: Mutex::new(request),
            started: AtomicBool::new(false),
            audio_enabled: audio_enabled.clone(),
        });
        self.ctrl = Some(ctrl.clone());

        let backend = self.server.backend();
        // 스트림 스레드
        {
            let (ctrl, conn, server, bounds) =
                (ctrl.clone(), self.conn.clone(), self.server.clone(), self.bounds.clone());
            let (id, device) = (self.id, device.clone());
            self.threads.push(spawn("paddesk-stream", move || {
                run_stream(id, ctrl, conn, server, bounds, device)
            }));
        }
        // 커서·클립보드 감시
        {
            let (ctrl, conn, server, bounds, input, clipboard) = (
                ctrl.clone(),
                self.conn.clone(),
                self.server.clone(),
                self.bounds.clone(),
                self.input.clone(),
                self.clipboard.clone(),
            );
            self.threads.push(spawn("paddesk-watch", move || {
                run_watcher(ctrl, conn, server, bounds, input, clipboard)
            }));
        }
        // 시스템 소리
        {
            let (stop_flag, conn, enabled) = (Arc::new(AtomicBool::new(false)), self.conn.clone(), audio_enabled);
            let stop_for_thread = stop_flag.clone();
            let backend_audio = backend.clone();
            let sink_conn = conn.clone();
            let audio = spawn("paddesk-audio", move || {
                backend_audio.run_audio(
                    stop_for_thread,
                    enabled,
                    Box::new(move |rate, channels, samples| {
                        // 네트워크가 밀리면 소리는 버린다 (늦게 재생되는 소리는 의미가 없다)
                        if sink_conn.queued_bytes() < 2_000_000 {
                            sink_conn.send(encode_audio(rate, channels, samples));
                        }
                    }),
                );
            });
            self.threads.push(audio);
            let ctrl_for_stop = ctrl.clone();
            self.threads.push(spawn("paddesk-audio-stop", move || {
                while !ctrl_for_stop.stop.load(Ordering::Relaxed) {
                    thread::sleep(Duration::from_millis(100));
                }
                stop_flag.store(true, Ordering::Relaxed);
            }));
        }
        true
    }

    fn finish(mut self) {
        if let Some(ctrl) = &self.ctrl {
            ctrl.stop.store(true, Ordering::SeqCst);
        }
        self.conn.close();
        for t in self.threads.drain(..) {
            let _ = t.join();
        }
        self.input.lock().unwrap().release_all();
        self.server.session_ended(self.id);
        self.finished.set();
    }
}

fn spawn<F: FnOnce() + Send + 'static>(name: &str, f: F) -> JoinHandle<()> {
    thread::Builder::new().name(name.into()).spawn(f).expect("스레드를 만들 수 없습니다")
}

fn run_stream(
    id: u64,
    ctrl: Arc<StreamCtrl>,
    conn: Conn,
    server: Arc<Server>,
    bounds: SharedBounds,
    device: String,
) {
    let backend = server.backend();
    let mut pipeline = match backend.make_pipeline() {
        Ok(p) => p,
        Err(e) => {
            crate::logln!("세션 {id}: 파이프라인 생성 실패: {e}");
            conn.send(encode_session_error(&e));
            return;
        }
    };
    let host_name = backend.host_name();
    let initial = *ctrl.request.lock().unwrap();
    let mut flow = FlowControl::new(initial.settings.bitrate_bps(), Instant::now());
    let mut applied = initial.settings;
    let mut seen_gen = 0u64;
    let mut seen_ack = 0u32;
    let mut started = false;
    let mut configured: Option<ConfiguredStream> = None;
    let mut retry_at: Option<Instant> = None;
    let mut last_error: Option<String> = None;
    let mut last_notice: Option<String> = None;

    let mut dirty = false;
    let mut last_encode = Instant::now() - Duration::from_secs(1);
    let mut last_change = Instant::now();
    let mut refresh_left = 0u32;
    let mut next_tick = Instant::now() + Duration::from_secs(1);
    let mut frame_interval = Duration::from_secs_f64(1.0 / initial.settings.frame_rate.clamp(1, 240) as f64);
    let mut packets: Vec<Packet> = Vec::new();

    let report_error = |conn: &Conn, last_error: &mut Option<String>, text: String| {
        if last_error.as_deref() != Some(text.as_str()) {
            crate::logln!("세션 {id}: {text}");
            conn.send(encode_session_error(&text));
            *last_error = Some(text);
        }
    };

    while !ctrl.stop.load(Ordering::Relaxed) && !conn.is_closed() {
        let now = Instant::now();

        // ── 재구성 ──
        let gen = ctrl.reconfigure_gen.load(Ordering::SeqCst);
        if gen != seen_gen || retry_at.is_some_and(|t| now >= t) {
            seen_gen = gen;
            retry_at = None;
            let req = *ctrl.request.lock().unwrap();
            if req.settings.max_bitrate_mbps != applied.max_bitrate_mbps {
                flow.set_target_bitrate(req.settings.bitrate_bps(), true);
                pipeline.set_bitrate(flow.current_bitrate());
            } else {
                flow.set_target_bitrate(req.settings.bitrate_bps(), false);
            }
            applied = req.settings;
            frame_interval = Duration::from_secs_f64(1.0 / req.settings.frame_rate.clamp(1, 240) as f64);
            match pipeline.configure(&req) {
                Ok(c) => {
                    last_error = None;
                    *bounds.write().unwrap() = c.bounds;
                    // 같은 안내를 재구성할 때마다 띄우지 않는다
                    let notice = if c.notice != last_notice { c.notice.clone() } else { None };
                    last_notice = c.notice.clone();
                    let info = HostHello {
                        host_name: host_name.clone(),
                        display_mode: c.mode,
                        display_width: c.display_w as f64,
                        display_height: c.display_h as f64,
                        notice,
                    };
                    conn.send(if started { encode_display_info(&info) } else { encode_hello_ack(&info) });
                    started = true;
                    ctrl.started.store(true, Ordering::Relaxed);
                    flow.keyframe_requested = true;
                    if pipeline.has_frame() {
                        dirty = true;
                    }
                    configured = Some(c);
                }
                Err(e) => {
                    report_error(&conn, &mut last_error, e);
                    retry_at = Some(now + Duration::from_secs(2));
                    configured = None;
                }
            }
        }
        if configured.is_none() {
            thread::sleep(Duration::from_millis(50));
            continue;
        }

        // ── iPad 응답 반영 ──
        let ack = ctrl.last_ack.load(Ordering::Relaxed);
        if ack != seen_ack {
            seen_ack = ack;
            flow.on_ack(ack, now);
        }
        if ctrl.keyframe_requested.swap(false, Ordering::Relaxed) {
            flow.keyframe_requested = true;
            if pipeline.has_frame() {
                dirty = true;
            }
        }

        // ── 인코더 출력 → 전송 ──
        let send_packets = |flow: &mut FlowControl,
                            pipeline: &mut Box<dyn VideoPipeline>,
                            packets: &mut Vec<Packet>|
         -> Result<(), String> {
            pipeline.drain(packets)?;
            flow.encoding = pipeline.pending();
            let t = Instant::now();
            for p in packets.drain(..) {
                let frame_id = flow.on_encoded(p.data.len(), t);
                conn.send(encode_video_frame(&VideoFrame {
                    frame_id,
                    is_keyframe: p.is_keyframe,
                    codec: p.codec,
                    width: p.width,
                    height: p.height,
                    parameter_sets: p.parameter_sets,
                    sample_data: p.data,
                }));
            }
            Ok(())
        };
        if let Err(e) = send_packets(&mut flow, &mut pipeline, &mut packets) {
            report_error(&conn, &mut last_error, e);
        }

        // ── 캡처 ──
        // 처리할 일이 있으면 짧게, 없으면 조금 길게 기다린다 (ACK·설정 변경에 빨리 반응하도록 8ms 상한)
        let timeout = if pipeline.pending() > 0 || dirty || flow.pending_frame { 1 } else { 8 };
        match pipeline.poll_capture(timeout) {
            Ok(CaptureEvent::NewFrame) => {
                dirty = true;
                last_change = Instant::now();
                refresh_left = REFRESH_FRAMES;
                if !flow.can_send() {
                    flow.note_skipped(); // 네트워크가 밀림: 최신 화면만 기억
                }
            }
            Ok(CaptureEvent::DisplayChanged) => {
                ctrl.reconfigure_gen.fetch_add(1, Ordering::SeqCst);
            }
            Ok(CaptureEvent::Idle) => {}
            Err(e) => {
                report_error(&conn, &mut last_error, e);
                retry_at = Some(Instant::now() + Duration::from_secs(2));
                configured = None;
                continue;
            }
        }

        // ── 인코딩 ──
        let now = Instant::now();
        if !dirty
            && refresh_left > 0
            && pipeline.has_frame()
            && now.duration_since(last_change) >= REFRESH_INTERVAL
            && now.duration_since(last_encode) >= REFRESH_INTERVAL
        {
            dirty = true;
            refresh_left -= 1;
        }
        if dirty && pipeline.has_frame() && now.duration_since(last_encode) >= frame_interval.mul_f64(0.9) && flow.can_send() {
            let force = flow.keyframe_requested;
            match pipeline.encode_latest(force, flow.current_bitrate()) {
                Ok(()) => {
                    flow.keyframe_requested = false;
                    flow.pending_frame = false;
                    dirty = false;
                    last_encode = now;
                    flow.encoding = pipeline.pending();
                }
                Err(e) => {
                    report_error(&conn, &mut last_error, e);
                    thread::sleep(Duration::from_millis(200));
                }
            }
            if let Err(e) = send_packets(&mut flow, &mut pipeline, &mut packets) {
                report_error(&conn, &mut last_error, e);
            }
        }

        // ── 1초마다: 적응형 비트레이트, 통계 ──
        if now >= next_tick {
            next_tick = now + Duration::from_secs(1);
            let r = flow.tick(now);
            if let Some(b) = r.new_bitrate {
                pipeline.set_bitrate(b);
            }
            if r.stalled {
                flow.keyframe_requested = true;
                if pipeline.has_frame() {
                    dirty = true;
                }
            }
            if let Some(c) = &configured {
                server.update_session_status(
                    id,
                    SessionStatus {
                        device: device.clone(),
                        mode: c.mode,
                        stream_w: c.stream_w,
                        stream_h: c.stream_h,
                        fps: r.fps,
                        mbps: r.mbps,
                        encoder: pipeline.encoder_name(),
                    },
                );
            }
        }
    }
    // 스레드를 끝내기 전에 파이프라인을 정리한다 (COM 해제 순서)
    drop(pipeline);
}

/// 커서 모양·위치(30Hz)와 클립보드(2Hz)를 감시한다
fn run_watcher(
    ctrl: Arc<StreamCtrl>,
    conn: Conn,
    server: Arc<Server>,
    bounds: SharedBounds,
    input: Arc<Mutex<Box<dyn InputSink>>>,
    clipboard: Arc<Mutex<Box<dyn ClipboardSync>>>,
) {
    let backend = server.backend();
    let mut cursor = backend.make_cursor_source();
    let mut last_sent: Option<(i32, i32)> = None;
    let mut tick = 0u32;
    let mut was_local = false;
    while !ctrl.stop.load(Ordering::Relaxed) && !conn.is_closed() {
        thread::sleep(Duration::from_millis(33));
        tick = tick.wrapping_add(1);
        if !ctrl.started.load(Ordering::Relaxed) {
            continue;
        }
        let local = ctrl.request.lock().unwrap().settings.local_cursor;
        if local {
            if !was_local {
                cursor.invalidate();
            }
            if let Some(image) = cursor.poll_image() {
                conn.send(encode_cursor_image(&image));
            }
            // iPad에서 막 움직인 직후에는 보내지 않는다 (iPad 쪽 커서와 싸우지 않게)
            let recently_injected = input
                .lock()
                .unwrap()
                .last_pointer_injection()
                .is_some_and(|t| t.elapsed() < Duration::from_millis(300));
            if !recently_injected {
                if let Some((x, y)) = cursor.position() {
                    let moved = last_sent.map_or(true, |(a, b)| (a - x).abs() + (b - y).abs() >= 1);
                    let b = *bounds.read().unwrap();
                    if moved && b.w > 0 && b.h > 0 {
                        last_sent = Some((x, y));
                        conn.send(encode_cursor_position(
                            (x - b.x) as f32 / b.w as f32,
                            (y - b.y) as f32 / b.h as f32,
                        ));
                    }
                }
            }
        }
        was_local = local;
        if tick % 15 == 0 && server.sync_clipboard() {
            if let Some(text) = clipboard.lock().unwrap().poll_text() {
                conn.send(encode_clipboard(&text));
            }
        }
    }
}
