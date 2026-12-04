//! iPad는 키를 macOS 키코드(kVK_*)로 보낸다. 여기서 Windows 스캔 코드로 바꾸고,
//! Mac 단축키 습관(⌘C 등)과 툴바 버튼(⌘⇥, Mission Control)을 Windows 동작으로 옮긴다.
//! SendInput 호출과 분리해 두어 Windows 없이도 테스트할 수 있다.

use std::collections::BTreeSet;
use std::time::{Duration, Instant};

pub mod mac {
    pub const TAB: u16 = 0x30;
    pub const RIGHT_COMMAND: u16 = 0x36;
    pub const COMMAND: u16 = 0x37;
    pub const SHIFT: u16 = 0x38;
    pub const CAPS_LOCK: u16 = 0x39;
    pub const OPTION: u16 = 0x3A;
    pub const CONTROL: u16 = 0x3B;
    pub const RIGHT_SHIFT: u16 = 0x3C;
    pub const RIGHT_OPTION: u16 = 0x3D;
    pub const RIGHT_CONTROL: u16 = 0x3E;
    pub const FUNCTION: u16 = 0x3F;
    pub const UP_ARROW: u16 = 0x7E;
}

/// Windows로 보낼 키 한 건
#[derive(Clone, Copy, PartialEq, Eq, Debug, PartialOrd, Ord)]
#[allow(dead_code)]
pub enum WinKey {
    Scan { scan: u16, extended: bool },
    /// 스캔 코드로 표현이 어려운 키 (한/영, 한자, Pause)
    Vk(u16),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct KeyEvent {
    pub key: WinKey,
    pub down: bool,
}

const fn s(scan: u16) -> Option<WinKey> {
    Some(WinKey::Scan { scan, extended: false })
}
const fn e(scan: u16) -> Option<WinKey> {
    Some(WinKey::Scan { scan, extended: true })
}

pub const VK_HANGUL: u16 = 0x15;
pub const VK_HANJA: u16 = 0x19;
const VK_PAUSE: u16 = 0x13;

pub const LCTRL: WinKey = WinKey::Scan { scan: 0x1D, extended: false };
pub const RCTRL: WinKey = WinKey::Scan { scan: 0x1D, extended: true };
pub const LALT: WinKey = WinKey::Scan { scan: 0x38, extended: false };
pub const LWIN: WinKey = WinKey::Scan { scan: 0x5B, extended: true };
pub const RWIN: WinKey = WinKey::Scan { scan: 0x5C, extended: true };
pub const TAB: WinKey = WinKey::Scan { scan: 0x0F, extended: false };
pub const KEY_V: WinKey = WinKey::Scan { scan: 0x2F, extended: false };
pub const ENTER: WinKey = WinKey::Scan { scan: 0x1C, extended: false };

/// macOS 키코드 → Windows 키. Fn처럼 대응 키가 없으면 None
pub fn win_key(mac_code: u16) -> Option<WinKey> {
    match mac_code {
        // 문자
        0x00 => s(0x1E), // A
        0x01 => s(0x1F), // S
        0x02 => s(0x20), // D
        0x03 => s(0x21), // F
        0x04 => s(0x23), // H
        0x05 => s(0x22), // G
        0x06 => s(0x2C), // Z
        0x07 => s(0x2D), // X
        0x08 => s(0x2E), // C
        0x09 => s(0x2F), // V
        0x0A => s(0x56), // ISO 추가 키
        0x0B => s(0x30), // B
        0x0C => s(0x10), // Q
        0x0D => s(0x11), // W
        0x0E => s(0x12), // E
        0x0F => s(0x13), // R
        0x10 => s(0x15), // Y
        0x11 => s(0x14), // T
        0x12 => s(0x02), // 1
        0x13 => s(0x03), // 2
        0x14 => s(0x04), // 3
        0x15 => s(0x05), // 4
        0x16 => s(0x07), // 6
        0x17 => s(0x06), // 5
        0x18 => s(0x0D), // =
        0x19 => s(0x0A), // 9
        0x1A => s(0x08), // 7
        0x1B => s(0x0C), // -
        0x1C => s(0x09), // 8
        0x1D => s(0x0B), // 0
        0x1E => s(0x1B), // ]
        0x1F => s(0x18), // O
        0x20 => s(0x16), // U
        0x21 => s(0x1A), // [
        0x22 => s(0x17), // I
        0x23 => s(0x19), // P
        0x24 => s(0x1C), // Return
        0x25 => s(0x26), // L
        0x26 => s(0x24), // J
        0x27 => s(0x28), // '
        0x28 => s(0x25), // K
        0x29 => s(0x27), // ;
        0x2A => s(0x2B), // \
        0x2B => s(0x33), // ,
        0x2C => s(0x35), // /
        0x2D => s(0x31), // N
        0x2E => s(0x32), // M
        0x2F => s(0x34), // .
        0x30 => s(0x0F), // Tab
        0x31 => s(0x39), // Space
        0x32 => s(0x29), // `
        0x33 => s(0x0E), // Backspace
        0x35 => s(0x01), // Esc
        // 수정자 (Command는 KeyTranslator가 따로 처리)
        0x36 => Some(RWIN),
        0x37 => Some(LWIN),
        0x38 => s(0x2A), // Shift
        0x39 => s(0x3A), // Caps Lock
        0x3A => s(0x38), // Option → Alt
        0x3B => s(0x1D), // Control
        0x3C => s(0x36), // 오른쪽 Shift
        0x3D => e(0x38), // 오른쪽 Option → 오른쪽 Alt (한국어 배열에서는 한/영)
        0x3E => e(0x1D), // 오른쪽 Control
        0x3F => None,    // Fn
        // 키패드
        0x41 => s(0x53), // .
        0x43 => s(0x37), // *
        0x45 => s(0x4E), // +
        0x47 => s(0x45), // Clear → Num Lock
        0x4B => e(0x35), // /
        0x4C => e(0x1C), // Enter
        0x4E => s(0x4A), // -
        0x51 => s(0x59), // =
        0x52 => s(0x52), // 0
        0x53 => s(0x4F), // 1
        0x54 => s(0x50), // 2
        0x55 => s(0x51), // 3
        0x56 => s(0x4B), // 4
        0x57 => s(0x4C), // 5
        0x58 => s(0x4D), // 6
        0x59 => s(0x47), // 7
        0x5B => s(0x48), // 8
        0x5C => s(0x49), // 9
        // 볼륨
        0x48 => e(0x30), // 볼륨 올림
        0x49 => e(0x2E), // 볼륨 내림
        0x4A => e(0x20), // 음소거
        // 기능 키
        0x60 => s(0x3F), // F5
        0x61 => s(0x40), // F6
        0x62 => s(0x41), // F7
        0x63 => s(0x3D), // F3
        0x64 => s(0x42), // F8
        0x65 => s(0x43), // F9
        0x67 => s(0x57), // F11
        0x6D => s(0x44), // F10
        0x6F => s(0x58), // F12
        0x76 => s(0x3E), // F4
        0x78 => s(0x3C), // F2
        0x7A => s(0x3B), // F1
        // iPad 앱이 PrintScreen/ScrollLock/Pause를 F13/F14/F15로 보낸다
        0x69 => e(0x37),            // PrintScreen
        0x6B => s(0x46),            // Scroll Lock
        0x71 => Some(WinKey::Vk(VK_PAUSE)),
        0x6A => s(0x67), // F16
        0x40 => s(0x68), // F17
        0x4F => s(0x69), // F18
        0x50 => s(0x6A), // F19
        0x5A => s(0x6B), // F20
        0x6E => e(0x5D), // Menu(앱 키)
        // 탐색
        0x72 => e(0x52), // Help/Insert
        0x73 => e(0x47), // Home
        0x74 => e(0x49), // Page Up
        0x75 => e(0x53), // Delete
        0x77 => e(0x4F), // End
        0x79 => e(0x51), // Page Down
        0x7B => e(0x4B), // ←
        0x7C => e(0x4D), // →
        0x7D => e(0x50), // ↓
        0x7E => e(0x48), // ↑
        // 국제 키
        0x5D => s(0x7D),                  // ¥
        0x5E => s(0x73),                  // _
        0x5F => s(0x7E),                  // 키패드 ,
        0x66 => Some(WinKey::Vk(VK_HANJA)), // 한국어 키보드의 한자 키
        0x68 => Some(WinKey::Vk(VK_HANGUL)),
        _ => None,
    }
}

fn is_modifier(code: u16) -> bool {
    matches!(
        code,
        mac::COMMAND
            | mac::RIGHT_COMMAND
            | mac::SHIFT
            | mac::RIGHT_SHIFT
            | mac::OPTION
            | mac::RIGHT_OPTION
            | mac::CONTROL
            | mac::RIGHT_CONTROL
            | mac::CAPS_LOCK
            | mac::FUNCTION
    )
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum CommandMode {
    /// ⌘+글자는 Ctrl+글자로 (Mac 습관 그대로 ⌘C 복사), ⌘만 눌렀다 떼면 시작 메뉴
    LikeCtrl,
    /// ⌘를 Windows 키로 (PC 키보드를 iPad에 연결한 경우)
    WinKey,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Repeat {
    None,
    Start(WinKey),
    Stop,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Translated {
    pub events: Vec<KeyEvent>,
    pub repeat: Repeat,
}

/// 툴바 버튼은 수정키와 일반 키를 한꺼번에 보내므로 간격이 사람 손보다 훨씬 짧다
const TOOLBAR_BURST: Duration = Duration::from_millis(8);

pub struct KeyTranslator {
    pub mode: CommandMode,
    command_down: Option<u16>,
    command_used: bool,
    ctrl_from_command: Option<WinKey>,
    alt_tab_active: bool,
    control_down_at: Option<Instant>,
    swallow_up_arrow_up: bool,
    swallow_control_up: bool,
    repeating: Option<u16>,
    /// 내려가 있는 키 (연결이 끊기면 전부 뗀다)
    held: BTreeSet<WinKey>,
}

impl KeyTranslator {
    pub fn new(mode: CommandMode) -> Self {
        KeyTranslator {
            mode,
            command_down: None,
            command_used: false,
            ctrl_from_command: None,
            alt_tab_active: false,
            control_down_at: None,
            swallow_up_arrow_up: false,
            swallow_control_up: false,
            repeating: None,
            held: BTreeSet::new(),
        }
    }

    fn emit(&mut self, out: &mut Vec<KeyEvent>, key: WinKey, down: bool) {
        if down {
            self.held.insert(key);
        } else {
            self.held.remove(&key);
        }
        out.push(KeyEvent { key, down });
    }

    fn tap(&mut self, out: &mut Vec<KeyEvent>, key: WinKey) {
        self.emit(out, key, true);
        self.emit(out, key, false);
    }

    /// ⌘를 누른 채 클릭하면 Ctrl+클릭이 되도록 먼저 Ctrl을 내린다
    pub fn before_mouse_button(&mut self) -> Vec<KeyEvent> {
        let mut out = Vec::new();
        self.press_ctrl_for_command(&mut out);
        out
    }

    fn press_ctrl_for_command(&mut self, out: &mut Vec<KeyEvent>) {
        let Some(code) = self.command_down else { return };
        self.command_used = true;
        if self.ctrl_from_command.is_none() && !self.alt_tab_active {
            let ctrl = if code == mac::RIGHT_COMMAND { RCTRL } else { LCTRL };
            self.emit(out, ctrl, true);
            self.ctrl_from_command = Some(ctrl);
        }
    }

    pub fn key(&mut self, code: u16, down: bool, now: Instant) -> Translated {
        let mut out = Vec::new();
        let mut repeat = Repeat::None;

        if (code == mac::COMMAND || code == mac::RIGHT_COMMAND) && self.mode == CommandMode::LikeCtrl {
            if down {
                self.command_down = Some(code);
                self.command_used = false;
            } else if self.command_down.is_some() {
                self.command_down = None;
                if self.alt_tab_active {
                    self.alt_tab_active = false;
                    self.emit(&mut out, LALT, false);
                } else if let Some(ctrl) = self.ctrl_from_command.take() {
                    self.emit(&mut out, ctrl, false);
                } else if !self.command_used {
                    self.tap(&mut out, LWIN); // 단독으로 눌렀다 떼면 시작 메뉴
                }
            }
            return Translated { events: out, repeat };
        }

        if code == mac::CONTROL {
            if down {
                self.control_down_at = Some(now);
            } else if self.swallow_control_up {
                self.swallow_control_up = false;
                return Translated { events: out, repeat };
            }
        }

        if code == mac::UP_ARROW {
            if !down && self.swallow_up_arrow_up {
                self.swallow_up_arrow_up = false;
                return Translated { events: out, repeat };
            }
            // 툴바의 Mission Control 버튼(Ctrl+↑를 한 번에 보냄) → 작업 보기(Win+Tab)
            if down {
                if let Some(t) = self.control_down_at {
                    if now.duration_since(t) < TOOLBAR_BURST && self.held.contains(&LCTRL) {
                        self.emit(&mut out, LCTRL, false);
                        self.emit(&mut out, LWIN, true);
                        self.tap(&mut out, TAB);
                        self.emit(&mut out, LWIN, false);
                        self.control_down_at = None;
                        self.swallow_up_arrow_up = true;
                        self.swallow_control_up = true;
                        return Translated { events: out, repeat };
                    }
                }
            }
        }

        let Some(key) = win_key(code) else {
            return Translated { events: out, repeat };
        };

        if self.command_down.is_some() {
            if code == mac::TAB {
                // 툴바의 ⌘⇥ → Alt+Tab. ⌘를 뗄 때 Alt를 올려 전환을 끝낸다
                if down {
                    if let Some(ctrl) = self.ctrl_from_command.take() {
                        self.emit(&mut out, ctrl, false);
                    }
                    if !self.alt_tab_active {
                        self.emit(&mut out, LALT, true);
                        self.alt_tab_active = true;
                    }
                    self.command_used = true;
                }
                self.emit(&mut out, TAB, down);
                return Translated { events: out, repeat };
            }
            if is_modifier(code) {
                self.command_used = true;
            } else if down {
                self.press_ctrl_for_command(&mut out);
            }
        }

        self.emit(&mut out, key, down);

        if !is_modifier(code) {
            if down {
                self.repeating = Some(code);
                repeat = Repeat::Start(key);
            } else if self.repeating == Some(code) {
                self.repeating = None;
                repeat = Repeat::Stop;
            }
        }
        Translated { events: out, repeat }
    }

    /// 연결이 끊기면 눌린 키를 모두 떼서 "키가 눌린 채로 남는" 문제를 막는다
    pub fn release_all(&mut self) -> Vec<KeyEvent> {
        let held: Vec<WinKey> = self.held.iter().copied().collect();
        self.held.clear();
        self.command_down = None;
        self.command_used = false;
        self.ctrl_from_command = None;
        self.alt_tab_active = false;
        self.control_down_at = None;
        self.swallow_up_arrow_up = false;
        self.swallow_control_up = false;
        self.repeating = None;
        held.into_iter().map(|key| KeyEvent { key, down: false }).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn down(key: WinKey) -> KeyEvent {
        KeyEvent { key, down: true }
    }
    fn up(key: WinKey) -> KeyEvent {
        KeyEvent { key, down: false }
    }
    const C: u16 = 0x08;
    const KEY_C: WinKey = WinKey::Scan { scan: 0x2E, extended: false };
    const UP: WinKey = WinKey::Scan { scan: 0x48, extended: true };

    #[test]
    fn plain_key_passes_through_and_repeats() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        let a = t.key(C, true, n);
        assert_eq!(a.events, vec![down(KEY_C)]);
        assert_eq!(a.repeat, Repeat::Start(KEY_C));
        let b = t.key(C, false, n);
        assert_eq!(b.events, vec![up(KEY_C)]);
        assert_eq!(b.repeat, Repeat::Stop);
    }

    #[test]
    fn command_c_becomes_ctrl_c() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        assert!(t.key(mac::COMMAND, true, n).events.is_empty());
        assert_eq!(t.key(C, true, n).events, vec![down(LCTRL), down(KEY_C)]);
        assert_eq!(t.key(C, false, n).events, vec![up(KEY_C)]);
        assert_eq!(t.key(mac::COMMAND, false, n).events, vec![up(LCTRL)]);
    }

    #[test]
    fn command_alone_opens_start_menu() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::COMMAND, true, n);
        assert_eq!(t.key(mac::COMMAND, false, n).events, vec![down(LWIN), up(LWIN)]);
    }

    #[test]
    fn command_with_shift_does_not_open_start_menu() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::COMMAND, true, n);
        t.key(mac::SHIFT, true, n);
        t.key(mac::SHIFT, false, n);
        assert!(t.key(mac::COMMAND, false, n).events.is_empty());
    }

    #[test]
    fn toolbar_command_tab_becomes_alt_tab() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::COMMAND, true, n);
        assert_eq!(t.key(mac::TAB, true, n).events, vec![down(LALT), down(TAB)]);
        assert_eq!(t.key(mac::TAB, false, n).events, vec![up(TAB)]);
        assert_eq!(t.key(mac::COMMAND, false, n).events, vec![up(LALT)]);
    }

    #[test]
    fn win_mode_maps_command_directly() {
        let mut t = KeyTranslator::new(CommandMode::WinKey);
        let n = Instant::now();
        assert_eq!(t.key(mac::COMMAND, true, n).events, vec![down(LWIN)]);
        assert_eq!(t.key(C, true, n).events, vec![down(KEY_C)]);
        assert_eq!(t.key(C, false, n).events, vec![up(KEY_C)]);
        assert_eq!(t.key(mac::COMMAND, false, n).events, vec![up(LWIN)]);
    }

    #[test]
    fn toolbar_mission_control_burst_becomes_task_view() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        assert_eq!(t.key(mac::CONTROL, true, n).events, vec![down(LCTRL)]);
        assert_eq!(
            t.key(mac::UP_ARROW, true, n + Duration::from_millis(1)).events,
            vec![up(LCTRL), down(LWIN), down(TAB), up(TAB), up(LWIN)]
        );
        assert!(t.key(mac::UP_ARROW, false, n).events.is_empty());
        assert!(t.key(mac::CONTROL, false, n).events.is_empty());
    }

    #[test]
    fn human_ctrl_up_stays_ctrl_up() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::CONTROL, true, n);
        assert_eq!(t.key(mac::UP_ARROW, true, n + Duration::from_millis(60)).events, vec![down(UP)]);
        assert_eq!(t.key(mac::UP_ARROW, false, n).events, vec![up(UP)]);
        assert_eq!(t.key(mac::CONTROL, false, n).events, vec![up(LCTRL)]);
    }

    #[test]
    fn command_click_presses_ctrl_first() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::COMMAND, true, n);
        assert_eq!(t.before_mouse_button(), vec![down(LCTRL)]);
        assert!(t.before_mouse_button().is_empty());
        assert_eq!(t.key(mac::COMMAND, false, n).events, vec![up(LCTRL)]);
    }

    #[test]
    fn release_all_lifts_everything_held() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        t.key(mac::COMMAND, true, n);
        t.key(C, true, n);
        let mut released = t.release_all();
        released.sort_by_key(|e| e.key);
        assert_eq!(released, vec![up(LCTRL), up(KEY_C)]);
        assert!(t.release_all().is_empty());
    }

    #[test]
    fn modifiers_do_not_repeat_and_fn_is_ignored() {
        let mut t = KeyTranslator::new(CommandMode::LikeCtrl);
        let n = Instant::now();
        assert_eq!(t.key(mac::SHIFT, true, n).repeat, Repeat::None);
        assert!(t.key(mac::FUNCTION, true, n).events.is_empty());
    }
}
