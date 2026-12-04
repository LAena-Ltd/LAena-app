//! iPad 입력을 SendInput으로 주입한다 (Host/InputInjector.swift에 대응).

use super::Options;
use crate::backend::{InputSink, SharedBounds};
use crate::keymap::{self, CommandMode, KeyEvent, KeyTranslator, Repeat, WinKey};
use crate::protocol::{MomentumPhase, ScrollPhase};
use crate::wheel::WheelAccumulator;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::{
    GetSystemMetrics, SystemParametersInfoW, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN,
    SM_YVIRTUALSCREEN, SPI_GETKEYBOARDDELAY, SPI_GETKEYBOARDSPEED, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS,
};

/// 손가락 흔들림을 감안한 더블클릭 허용 거리. Windows 기본값(4픽셀)은 터치에 너무 좁다
const DOUBLE_CLICK_SLOP: i32 = 10;

fn send_inputs(inputs: &[INPUT]) {
    if inputs.is_empty() {
        return;
    }
    unsafe {
        let sent = SendInput(inputs, std::mem::size_of::<INPUT>() as i32);
        if sent as usize != inputs.len() {
            // 관리자 권한 창에 일반 권한으로 입력하면 Windows가 막는다
            static WARNED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
            if !WARNED.swap(true, Ordering::Relaxed) {
                crate::logln!("SendInput이 막혔습니다 (관리자 권한 창일 수 있음)");
            }
        }
    }
}

fn keyboard_input(wvk: u16, scan: u16, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT { wVk: VIRTUAL_KEY(wvk), wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0 },
        },
    }
}

fn key_input(event: KeyEvent) -> INPUT {
    let up = if event.down { KEYBD_EVENT_FLAGS(0) } else { KEYEVENTF_KEYUP };
    match event.key {
        WinKey::Scan { scan, extended } => {
            let ext = if extended { KEYEVENTF_EXTENDEDKEY } else { KEYBD_EVENT_FLAGS(0) };
            // 스캔 코드로 보내면 게임·입력기까지 실제 키보드처럼 받는다. 가상 키도 함께 넣어 둔다
            // (SCANCODE 플래그가 있으면 Windows는 wVk를 무시하지만, 호환 계층은 이것을 쓰기도 한다)
            let lookup = if extended { 0xE000 | scan as u32 } else { scan as u32 };
            let vk = unsafe { MapVirtualKeyW(lookup, MAPVK_VSC_TO_VK_EX) } as u16;
            keyboard_input(vk, scan, KEYEVENTF_SCANCODE | ext | up)
        }
        WinKey::Vk(vk) => keyboard_input(vk, 0, up),
    }
}

fn send_keys(events: &[KeyEvent]) {
    let inputs: Vec<INPUT> = events.iter().map(|e| key_input(*e)).collect();
    send_inputs(&inputs);
}

fn mouse_input(dx: i32, dy: i32, data: u32, flags: MOUSE_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 { mi: MOUSEINPUT { dx, dy, mouseData: data, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
    }
}

/// 픽셀 좌표 → SendInput의 절대 좌표 (가상 데스크톱 전체를 0~65535로)
fn absolute(px: i32, py: i32) -> (i32, i32) {
    unsafe {
        let vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        let vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN).max(2);
        let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN).max(2);
        (
            ((px - vx) as i64 * 65535 / (vw - 1) as i64) as i32,
            ((py - vy) as i64 * 65535 / (vh - 1) as i64) as i32,
        )
    }
}

fn move_input(px: i32, py: i32) -> INPUT {
    let (ax, ay) = absolute(px, py);
    mouse_input(ax, ay, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK)
}

// ── 키 반복 ─────────────────────────────────────────
// SendInput은 Windows가 자동 반복을 만들어주지 않으므로 직접 반복한다 (시스템 설정 속도 사용)

#[derive(Default)]
struct RepeatState {
    key: Option<WinKey>,
    next: Option<Instant>,
    interval: Duration,
    shutdown: bool,
}

struct Repeater {
    state: Arc<(Mutex<RepeatState>, Condvar)>,
}

fn repeat_timing() -> (Duration, Duration) {
    unsafe {
        let mut delay = 1u32;
        let mut speed = 31u32;
        let none = SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0);
        let _ = SystemParametersInfoW(SPI_GETKEYBOARDDELAY, 0, Some(&mut delay as *mut u32 as *mut _), none);
        let _ = SystemParametersInfoW(SPI_GETKEYBOARDSPEED, 0, Some(&mut speed as *mut u32 as *mut _), none);
        // delay: 0~3 → 250ms~1s, speed: 0~31 → 초당 약 2.5~30회
        let delay_ms = (delay.min(3) as u64 + 1) * 250;
        let per_second = 2.5 + speed.min(31) as f64 * 27.5 / 31.0;
        (Duration::from_millis(delay_ms), Duration::from_secs_f64(1.0 / per_second))
    }
}

impl Repeater {
    fn new() -> Repeater {
        let state = Arc::new((Mutex::new(RepeatState::default()), Condvar::new()));
        let shared = state.clone();
        let _ = std::thread::Builder::new().name("paddesk-keyrepeat".into()).spawn(move || {
            let (lock, cv) = &*shared;
            let mut s = lock.lock().unwrap();
            loop {
                if s.shutdown {
                    return;
                }
                match (s.key, s.next) {
                    (Some(key), Some(next)) => {
                        let now = Instant::now();
                        if now >= next {
                            s.next = Some(now + s.interval);
                            send_keys(&[KeyEvent { key, down: true }]);
                        } else {
                            s = cv.wait_timeout(s, next - now).unwrap().0;
                        }
                    }
                    _ => s = cv.wait(s).unwrap(),
                }
            }
        });
        Repeater { state }
    }

    fn start(&self, key: WinKey) {
        let (delay, interval) = repeat_timing();
        let mut s = self.state.0.lock().unwrap();
        s.key = Some(key);
        s.interval = interval;
        s.next = Some(Instant::now() + delay);
        self.state.1.notify_all();
    }

    fn stop(&self) {
        let mut s = self.state.0.lock().unwrap();
        s.key = None;
        s.next = None;
        self.state.1.notify_all();
    }
}

impl Drop for Repeater {
    fn drop(&mut self) {
        let mut s = self.state.0.lock().unwrap();
        s.shutdown = true;
        self.state.1.notify_all();
    }
}

// ── 주입기 ─────────────────────────────────────────

pub struct WinInput {
    bounds: SharedBounds,
    options: Arc<Options>,
    translator: KeyTranslator,
    repeater: Repeater,
    wheel: WheelAccumulator,
    buttons_down: Vec<u8>,
    last_point: (i32, i32),
    last_click: Option<(Instant, u8, i32, i32)>,
    last_injection: Option<Instant>,
}

impl WinInput {
    pub fn new(bounds: SharedBounds, options: Arc<Options>) -> WinInput {
        let mode = Self::command_mode(&options);
        WinInput {
            bounds,
            options,
            translator: KeyTranslator::new(mode),
            repeater: Repeater::new(),
            wheel: WheelAccumulator::default(),
            buttons_down: Vec::new(),
            last_point: (0, 0),
            last_click: None,
            last_injection: None,
        }
    }

    fn command_mode(options: &Options) -> CommandMode {
        if options.command_like_ctrl.load(Ordering::Relaxed) {
            CommandMode::LikeCtrl
        } else {
            CommandMode::WinKey
        }
    }

    fn to_pixel(&self, x: f32, y: f32) -> (i32, i32) {
        let b = *self.bounds.read().unwrap();
        let nx = if x.is_finite() { x.clamp(0.0, 1.0) } else { 0.5 };
        let ny = if y.is_finite() { y.clamp(0.0, 1.0) } else { 0.5 };
        (
            b.x + (nx as f64 * (b.w - 1).max(0) as f64).round() as i32,
            b.y + (ny as f64 * (b.h - 1).max(0) as f64).round() as i32,
        )
    }

    fn button_flags(button: u8, down: bool) -> (MOUSE_EVENT_FLAGS, u32) {
        match (button, down) {
            (0, true) => (MOUSEEVENTF_LEFTDOWN, 0),
            (0, false) => (MOUSEEVENTF_LEFTUP, 0),
            (1, true) => (MOUSEEVENTF_RIGHTDOWN, 0),
            (1, false) => (MOUSEEVENTF_RIGHTUP, 0),
            (2, true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
            (2, false) => (MOUSEEVENTF_MIDDLEUP, 0),
            (b, true) => (MOUSEEVENTF_XDOWN, if b == 3 { 1 } else { 2 }),
            (b, false) => (MOUSEEVENTF_XUP, if b == 3 { 1 } else { 2 }),
        }
    }
}

impl InputSink for WinInput {
    fn key(&mut self, code: u16, down: bool, now: Instant) {
        // 창에서 ⌘ 설정을 바꾸면 눌린 키가 없을 때 반영
        self.translator.mode = Self::command_mode(&self.options);
        let t = self.translator.key(code, down, now);
        send_keys(&t.events);
        match t.repeat {
            Repeat::Start(key) => self.repeater.start(key),
            Repeat::Stop => self.repeater.stop(),
            Repeat::None => {}
        }
    }

    /// 화면 키보드에서 온 완성된 글자를 유니코드로 입력
    fn text(&mut self, text: &str) {
        let mut inputs = Vec::with_capacity(text.len() * 2);
        for ch in text.chars() {
            match ch {
                '\n' | '\r' => {
                    inputs.push(key_input(KeyEvent { key: keymap::ENTER, down: true }));
                    inputs.push(key_input(KeyEvent { key: keymap::ENTER, down: false }));
                }
                '\t' => {
                    inputs.push(key_input(KeyEvent { key: keymap::TAB, down: true }));
                    inputs.push(key_input(KeyEvent { key: keymap::TAB, down: false }));
                }
                _ => {
                    let mut units = [0u16; 2];
                    for unit in ch.encode_utf16(&mut units) {
                        inputs.push(keyboard_input(0, *unit, KEYEVENTF_UNICODE));
                        inputs.push(keyboard_input(0, *unit, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
                    }
                }
            }
        }
        send_inputs(&inputs);
    }

    fn pointer_move(&mut self, x: f32, y: f32) {
        let p = self.to_pixel(x, y);
        send_inputs(&[move_input(p.0, p.1)]);
        self.last_point = p;
        self.last_injection = Some(Instant::now());
    }

    fn pointer_button(&mut self, button: u8, down: bool, x: f32, y: f32) {
        let mut p = self.to_pixel(x, y);
        if down {
            let now = Instant::now();
            let double_click = Duration::from_millis(unsafe { GetDoubleClickTime() } as u64);
            if let Some((t, b, lx, ly)) = self.last_click {
                // 두 번째 클릭을 첫 번째 위치로 맞춰 손가락이 살짝 움직여도 더블클릭으로 인식되게 한다
                if b == button
                    && now.duration_since(t) <= double_click
                    && (p.0 - lx).abs() <= DOUBLE_CLICK_SLOP
                    && (p.1 - ly).abs() <= DOUBLE_CLICK_SLOP
                {
                    p = (lx, ly);
                }
            }
            self.last_click = Some((now, button, p.0, p.1));
            let modifiers = self.translator.before_mouse_button();
            send_keys(&modifiers);
            if !self.buttons_down.contains(&button) {
                self.buttons_down.push(button);
            }
        } else {
            if !self.buttons_down.contains(&button) {
                return;
            }
            self.buttons_down.retain(|b| *b != button);
        }
        let (flags, data) = Self::button_flags(button, down);
        let mut batch = Vec::with_capacity(2);
        if p != self.last_point {
            batch.push(move_input(p.0, p.1));
        }
        batch.push(mouse_input(0, 0, data, flags));
        send_inputs(&batch);
        self.last_point = p;
        self.last_injection = Some(Instant::now());
    }

    fn scroll(&mut self, dx: f32, dy: f32, phase: ScrollPhase, momentum: MomentumPhase) {
        let (vertical, horizontal) = self.wheel.add(dx, dy, phase, momentum);
        let mut batch = Vec::with_capacity(2);
        if vertical != 0 {
            batch.push(mouse_input(0, 0, vertical as u32, MOUSEEVENTF_WHEEL));
        }
        if horizontal != 0 {
            batch.push(mouse_input(0, 0, horizontal as u32, MOUSEEVENTF_HWHEEL));
        }
        send_inputs(&batch);
    }

    /// 한/영 전환. 한국어 입력기가 켜져 있으면 한/영 키 한 번으로 바뀐다
    fn input_source_toggle(&mut self) {
        send_keys(&[
            KeyEvent { key: WinKey::Vk(keymap::VK_HANGUL), down: true },
            KeyEvent { key: WinKey::Vk(keymap::VK_HANGUL), down: false },
        ]);
    }

    fn paste_shortcut(&mut self) {
        send_keys(&[
            KeyEvent { key: keymap::LCTRL, down: true },
            KeyEvent { key: keymap::KEY_V, down: true },
            KeyEvent { key: keymap::KEY_V, down: false },
            KeyEvent { key: keymap::LCTRL, down: false },
        ]);
    }

    /// 연결이 끊기면 눌린 키/버튼을 모두 뗀다
    fn release_all(&mut self) {
        self.repeater.stop();
        let released = self.translator.release_all();
        send_keys(&released);
        let buttons = std::mem::take(&mut self.buttons_down);
        let batch: Vec<INPUT> = buttons
            .into_iter()
            .map(|b| {
                let (flags, data) = Self::button_flags(b, false);
                mouse_input(0, 0, data, flags)
            })
            .collect();
        send_inputs(&batch);
    }

    fn last_pointer_injection(&self) -> Option<Instant> {
        self.last_injection
    }
}
