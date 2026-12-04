//! 상태 창과 알림 영역 아이콘 (Host/HostMenuView.swift에 대응).
//! 비밀번호·주소·연결 상태를 보여주고 설정을 바꾼다. 창을 닫아도 알림 영역에서 계속 실행된다.

use super::{sys, Options, WinBackend, MAIN_WINDOW};
use crate::config::{self, Config};
use crate::protocol::DEFAULT_PORT;
use crate::server::{self, ListenerState, Server};
use std::cell::RefCell;
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::Arc;
use windows::core::{w, HSTRING, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, SetFocus};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

const CLASS_NAME: PCWSTR = w!("PadDeskHostWindow");
const WM_TRAY: u32 = WM_APP + 1;
/// 창을 없애는 일은 App을 빌린 상태 밖에서 해야 WM_DESTROY 정리가 제대로 돈다
const WM_REQUEST_QUIT: u32 = WM_APP + 2;
const TIMER_REFRESH: usize = 1;

const ID_PASSWORD: i32 = 101;
const ID_SAVE_PASSWORD: i32 = 102;
const ID_NEW_PASSWORD: i32 = 103;
const ID_DISCONNECT: i32 = 104;
const ID_AUTOSTART: i32 = 110;
const ID_CLIPBOARD: i32 = 111;
const ID_KEEP_AWAKE: i32 = 112;
const ID_AUTO_RESOLUTION: i32 = 113;
const ID_CMD_CTRL: i32 = 114;
const ID_CMD_WIN: i32 = 115;
const ID_FIREWALL: i32 = 120;
const ID_ADMIN: i32 = 121;
const ID_LOGS: i32 = 122;
const ID_HIDE: i32 = 123;
const ID_QUIT: i32 = 124;
const ID_TRAY_OPEN: u32 = 201;
const ID_TRAY_QUIT: u32 = 202;

struct Control {
    hwnd: HWND,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
}

struct App {
    window: HWND,
    server: Arc<Server>,
    backend: Arc<WinBackend>,
    options: Arc<Options>,
    config: Config,
    controls: Vec<Control>,
    status_label: HWND,
    address_label: HWND,
    tailscale_label: HWND,
    connection_label: HWND,
    disconnect_button: HWND,
    password_edit: HWND,
    font: HFONT,
    title_font: HFONT,
    tray_added: bool,
    last_status: String,
    last_addresses: String,
    last_tailscale: String,
    last_connection: String,
    hide_notice_shown: AtomicBool,
    dpi: u32,
}

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

/// 배경 브러시. 상태 글자를 바꾸는 도중(App이 빌려진 상태)에도 그리기 메시지가 오므로 따로 둔다
static BACKGROUND: AtomicIsize = AtomicIsize::new(0);

fn background_brush() -> HBRUSH {
    HBRUSH(BACKGROUND.load(Ordering::Relaxed) as *mut _)
}

fn wide(text: &str) -> HSTRING {
    HSTRING::from(text)
}

fn scale(value: i32, dpi: u32) -> i32 {
    (value as i64 * dpi as i64 / 96) as i32
}

fn make_font(height: i32, weight: i32, dpi: u32) -> HFONT {
    unsafe {
        CreateFontW(
            -scale(height, dpi),
            0,
            0,
            0,
            weight,
            0,
            0,
            0,
            HANGUL_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            (DEFAULT_PITCH.0 | FF_SWISS.0) as u32,
            w!("Malgun Gothic"),
        )
    }
}

impl App {
    fn add(&mut self, class: PCWSTR, text: &str, style: u32, id: i32, x: i32, y: i32, w: i32, h: i32) -> HWND {
        unsafe {
            let hinstance = GetModuleHandleW(None).unwrap_or_default();
            let hwnd = CreateWindowExW(
                WINDOW_EX_STYLE(0),
                class,
                &wide(text),
                WS_CHILD | WS_VISIBLE | WINDOW_STYLE(style),
                scale(x, self.dpi),
                scale(y, self.dpi),
                scale(w, self.dpi),
                scale(h, self.dpi),
                Some(self.window),
                Some(HMENU(id as isize as *mut _)),
                Some(hinstance.into()),
                None,
            )
            .unwrap_or_default();
            SendMessageW(hwnd, WM_SETFONT, Some(WPARAM(self.font.0 as usize)), Some(LPARAM(1)));
            self.controls.push(Control { hwnd, x, y, w, h });
            hwnd
        }
    }

    fn label(&mut self, text: &str, x: i32, y: i32, w: i32, h: i32) -> HWND {
        self.add(WC_STATICW, text, 0, 0, x, y, w, h)
    }

    fn button(&mut self, text: &str, id: i32, x: i32, y: i32, w: i32, h: i32) -> HWND {
        self.add(WC_BUTTONW, text, (BS_PUSHBUTTON | WS_TABSTOP.0 as i32) as u32, id, x, y, w, h)
    }

    fn check(&mut self, text: &str, id: i32, checked: bool, x: i32, y: i32, w: i32) -> HWND {
        let hwnd = self.add(WC_BUTTONW, text, (BS_AUTOCHECKBOX | WS_TABSTOP.0 as i32) as u32, id, x, y, w, 22);
        set_checked(hwnd, checked);
        hwnd
    }

    fn radio(&mut self, text: &str, id: i32, checked: bool, first: bool, x: i32, y: i32, w: i32) -> HWND {
        let group = if first { WS_GROUP.0 } else { 0 };
        let hwnd = self.add(WC_BUTTONW, text, BS_AUTORADIOBUTTON as u32 | WS_TABSTOP.0 | group, id, x, y, w, 22);
        set_checked(hwnd, checked);
        hwnd
    }

    fn build(&mut self) {
        const M: i32 = 18;
        const W: i32 = 444; // 내용 폭
        let mut y = 14;
        self.status_label = self.label("시작하는 중…", M, y, W, 26);
        unsafe {
            SendMessageW(self.status_label, WM_SETFONT, Some(WPARAM(self.title_font.0 as usize)), Some(LPARAM(1)));
        }
        y += 36;

        self.label("접속 비밀번호", M, y + 4, 92, 20);
        let password = self.server.password();
        self.password_edit =
            self.add(WC_EDITW, &password, (WS_BORDER.0 | WS_TABSTOP.0) | ES_AUTOHSCROLL as u32, ID_PASSWORD, M + 96, y, 116, 26);
        self.button("저장", ID_SAVE_PASSWORD, M + 220, y, 60, 26);
        self.button("새로 만들기", ID_NEW_PASSWORD, M + 288, y, 96, 26);
        y += 36;

        self.label("이 PC 주소", M, y, 92, 20);
        self.address_label = self.label("", M + 96, y, W - 96, 20);
        y += 22;
        self.label("Tailscale", M, y, 92, 20);
        self.tailscale_label = self.label("", M + 96, y, W - 96, 20);
        y += 22;
        self.label("iPad 앱에 PC가 안 보이면 위 주소를 직접 입력하세요. 밖에서는 Tailscale 주소를 씁니다.", M, y, W, 38);
        y += 42;

        self.connection_label = self.label("연결된 iPad가 없습니다.", M, y, W - 92, 44);
        self.disconnect_button = self.button("연결 끊기", ID_DISCONNECT, M + W - 84, y + 2, 84, 26);
        y += 50;

        let autostart = sys::autostart_enabled();
        let (clip, awake, res, cmd) = (
            self.config.sync_clipboard,
            self.config.keep_awake,
            self.config.auto_resolution,
            self.config.command_like_ctrl,
        );
        self.check("Windows를 켤 때 자동 실행", ID_AUTOSTART, autostart, M, y, W);
        y += 24;
        self.check("iPad와 클립보드 공유 (텍스트)", ID_CLIPBOARD, clip, M, y, W);
        y += 24;
        self.check("원격 접속을 기다리는 동안 잠들지 않기", ID_KEEP_AWAKE, awake, M, y, W);
        y += 24;
        self.check("연결 중 모니터 해상도를 iPad 비율에 맞추기 (끊으면 복원)", ID_AUTO_RESOLUTION, res, M, y, W);
        y += 30;
        self.label("Mac 키보드의 ⌘ 키", M, y, W, 20);
        y += 22;
        self.radio("Ctrl처럼 쓰기 (⌘C로 복사, ⌘만 누르면 시작 메뉴)", ID_CMD_CTRL, cmd, true, M + 8, y, W - 8);
        y += 24;
        self.radio("Windows 키로 쓰기 (PC용 키보드를 연결했을 때)", ID_CMD_WIN, !cmd, false, M + 8, y, W - 8);
        y += 34;

        self.button("방화벽 허용 추가", ID_FIREWALL, M, y, 136, 28);
        self.button("관리자 권한으로 실행", ID_ADMIN, M + 144, y, 160, 28);
        self.button("로그 폴더", ID_LOGS, M + 312, y, 132, 28);
        y += 36;
        self.button("창 닫기", ID_HIDE, M + 256, y, 90, 28);
        self.button("종료", ID_QUIT, M + 354, y, 90, 28);
        self.refresh();
    }

    fn layout(&mut self) {
        unsafe {
            for c in &self.controls {
                let _ = MoveWindow(c.hwnd, scale(c.x, self.dpi), scale(c.y, self.dpi), scale(c.w, self.dpi), scale(c.h, self.dpi), true);
            }
        }
    }

    fn set_dpi(&mut self, dpi: u32) {
        self.dpi = dpi;
        unsafe {
            let _ = DeleteObject(self.font.into());
            let _ = DeleteObject(self.title_font.into());
        }
        self.font = make_font(13, FW_NORMAL.0 as i32, dpi);
        self.title_font = make_font(17, FW_SEMIBOLD.0 as i32, dpi);
        unsafe {
            for c in &self.controls {
                let font = if c.hwnd == self.status_label { self.title_font } else { self.font };
                SendMessageW(c.hwnd, WM_SETFONT, Some(WPARAM(font.0 as usize)), Some(LPARAM(1)));
            }
        }
        self.layout();
    }

    fn set_text_if_changed(hwnd: HWND, last: &mut String, text: String) {
        if *last != text {
            unsafe {
                let _ = SetWindowTextW(hwnd, &wide(&text));
            }
            *last = text;
        }
    }

    /// 1초마다 상태 표시를 갱신
    fn refresh(&mut self) {
        let listener = self.server.listener_state();
        let connected = self.server.connected_device();
        let port = match listener {
            ListenerState::Listening(p) => Some(p),
            _ => None,
        };
        let status = match (&listener, &connected) {
            (ListenerState::Failed(e), _) => format!("● 문제 발생: {e}"),
            (ListenerState::Starting, _) => "● 시작하는 중…".to_string(),
            (_, Some((device, _))) => format!("● 연결됨: {device}"),
            (ListenerState::Listening(_), None) => "● 실행 중 · iPad 연결 대기".to_string(),
        };
        Self::set_text_if_changed(self.status_label, &mut self.last_status, status);

        let (local, tailscale) = server::address_groups();
        let suffix = match port {
            Some(p) if p != DEFAULT_PORT => format!(":{p}"),
            _ => String::new(),
        };
        let join = |list: &[String]| list.iter().map(|a| format!("{a}{suffix}")).collect::<Vec<_>>().join("  ");
        let addresses = if local.is_empty() { "네트워크에 연결되어 있지 않습니다".to_string() } else { join(&local) };
        Self::set_text_if_changed(self.address_label, &mut self.last_addresses, addresses);
        let tail = if tailscale.is_empty() { "꺼져 있음".to_string() } else { join(&tailscale) };
        Self::set_text_if_changed(self.tailscale_label, &mut self.last_tailscale, tail);

        let connection = match &connected {
            None => "연결된 iPad가 없습니다.".to_string(),
            Some((device, None)) => format!("{device} 연결 중…"),
            Some((device, Some(s))) => format!(
                "{device} · {} · {}×{}\n{}fps · {:.1}Mbps · {}",
                s.mode.title(),
                s.stream_w,
                s.stream_h,
                s.fps,
                s.mbps,
                s.encoder
            ),
        };
        Self::set_text_if_changed(self.connection_label, &mut self.last_connection, connection);

        unsafe {
            let _ = EnableWindow(self.disconnect_button, connected.is_some());
        }
    }

    fn save_config(&mut self) {
        sys::save_config(&self.config);
    }

    fn store_password(&mut self, password: String) {
        self.config.password_protected = sys::protect(&password);
        self.save_config();
        self.server.set_password(password);
    }

    fn command(&mut self, id: i32) {
        match id {
            ID_SAVE_PASSWORD => {
                let text = read_text(self.password_edit);
                let trimmed = text.trim().to_string();
                if trimmed.chars().count() < 4 {
                    message(self.window, "비밀번호는 4자 이상이어야 합니다.");
                    return;
                }
                if trimmed != self.server.password() {
                    self.store_password(trimmed);
                    message(self.window, "비밀번호를 바꿨습니다. iPad에서 다시 접속할 때 새 비밀번호를 입력하세요.");
                }
            }
            ID_NEW_PASSWORD => {
                let password = config::random_password();
                unsafe {
                    let _ = SetWindowTextW(self.password_edit, &wide(&password));
                }
                self.store_password(password);
            }
            ID_DISCONNECT => self.server.disconnect_client(),
            ID_AUTOSTART => sys::set_autostart(is_checked(self.window, ID_AUTOSTART)),
            ID_CLIPBOARD => {
                let on = is_checked(self.window, ID_CLIPBOARD);
                self.config.sync_clipboard = on;
                self.server.set_sync_clipboard(on);
                self.save_config();
            }
            ID_KEEP_AWAKE => {
                let on = is_checked(self.window, ID_KEEP_AWAKE);
                self.config.keep_awake = on;
                self.options.keep_awake.store(on, Ordering::Relaxed);
                self.backend.refresh_power();
                self.save_config();
            }
            ID_AUTO_RESOLUTION => {
                let on = is_checked(self.window, ID_AUTO_RESOLUTION);
                self.config.auto_resolution = on;
                self.options.auto_resolution.store(on, Ordering::Relaxed);
                self.save_config();
            }
            ID_CMD_CTRL | ID_CMD_WIN => {
                let on = is_checked(self.window, ID_CMD_CTRL);
                self.config.command_like_ctrl = on;
                self.options.command_like_ctrl.store(on, Ordering::Relaxed);
                self.save_config();
            }
            ID_FIREWALL => sys::add_firewall_rule(self.window),
            ID_ADMIN => {
                // 새 프로세스가 --replace로 이 프로세스의 종료를 기다린다
                if sys::relaunch_as_admin(self.window) {
                    self.request_quit();
                }
            }
            ID_LOGS => sys::open_folder(&sys::app_dir()),
            ID_HIDE => self.hide(),
            ID_QUIT => self.request_quit(),
            _ => {}
        }
    }

    fn request_quit(&self) {
        unsafe {
            let _ = PostMessageW(Some(self.window), WM_REQUEST_QUIT, WPARAM(0), LPARAM(0));
        }
    }

    fn hide(&mut self) {
        unsafe {
            let _ = ShowWindow(self.window, SW_HIDE);
        }
        if !self.hide_notice_shown.swap(true, Ordering::Relaxed) {
            self.balloon("PadDesk Host는 계속 실행됩니다", "알림 영역 아이콘을 누르면 창이 다시 열립니다.");
        }
    }

    fn show(&mut self) {
        unsafe {
            let _ = ShowWindow(self.window, SW_SHOWNORMAL);
            let _ = SetForegroundWindow(self.window);
        }
        self.refresh();
    }

    fn tray_data(&self) -> NOTIFYICONDATAW {
        let mut data = NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: self.window,
            uID: 1,
            ..Default::default()
        };
        data.uCallbackMessage = WM_TRAY;
        data
    }

    fn add_tray(&mut self) {
        unsafe {
            let mut data = self.tray_data();
            data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
            data.hIcon = app_icon();
            copy_wide(&mut data.szTip, "PadDesk Host");
            self.tray_added = Shell_NotifyIconW(NIM_ADD, &data).as_bool();
        }
    }

    fn remove_tray(&mut self) {
        if self.tray_added {
            unsafe {
                let data = self.tray_data();
                let _ = Shell_NotifyIconW(NIM_DELETE, &data);
            }
            self.tray_added = false;
        }
    }

    fn balloon(&self, title: &str, text: &str) {
        unsafe {
            let mut data = self.tray_data();
            data.uFlags = NIF_INFO;
            copy_wide(&mut data.szInfoTitle, title);
            copy_wide(&mut data.szInfo, text);
            let _ = Shell_NotifyIconW(NIM_MODIFY, &data);
        }
    }

    fn tray_menu(&mut self) {
        unsafe {
            let Ok(menu) = CreatePopupMenu() else { return };
            let _ = AppendMenuW(menu, MF_STRING, ID_TRAY_OPEN as usize, w!("열기"));
            let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
            let _ = AppendMenuW(menu, MF_STRING, ID_TRAY_QUIT as usize, w!("종료"));
            let mut p = POINT::default();
            let _ = GetCursorPos(&mut p);
            let _ = SetForegroundWindow(self.window);
            let _ = TrackPopupMenu(menu, TPM_RIGHTBUTTON, p.x, p.y, None, self.window, None);
            let _ = DestroyMenu(menu);
        }
    }
}

fn copy_wide(dst: &mut [u16], text: &str) {
    let units: Vec<u16> = text.encode_utf16().take(dst.len() - 1).collect();
    dst[..units.len()].copy_from_slice(&units);
    dst[units.len()] = 0;
}

fn set_checked(hwnd: HWND, on: bool) {
    unsafe {
        SendMessageW(hwnd, BM_SETCHECK, Some(WPARAM(if on { 1 } else { 0 })), None);
    }
}

fn is_checked(parent: HWND, id: i32) -> bool {
    unsafe { IsDlgButtonChecked(parent, id) == 1 }
}

fn read_text(hwnd: HWND) -> String {
    unsafe {
        let len = GetWindowTextLengthW(hwnd);
        let mut buf = vec![0u16; len as usize + 1];
        let n = GetWindowTextW(hwnd, &mut buf);
        String::from_utf16_lossy(&buf[..n as usize])
    }
}

fn message(owner: HWND, text: &str) {
    unsafe {
        MessageBoxW(Some(owner), &wide(text), w!("PadDesk Host"), MB_OK | MB_ICONINFORMATION);
    }
}

fn app_icon() -> HICON {
    unsafe {
        let hinstance = GetModuleHandleW(None).unwrap_or_default();
        LoadIconW(Some(hinstance.into()), PCWSTR(1 as *const u16)).unwrap_or_else(|_| LoadIconW(None, IDI_APPLICATION).unwrap_or_default())
    }
}

fn with_app<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|a| {
        // 메시지 처리 중 다시 들어오면(MessageBox 등) 건너뛴다
        let mut guard = a.try_borrow_mut().ok()?;
        guard.as_mut().map(f)
    })
}

unsafe extern "system" fn window_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    unsafe {
        match msg {
            WM_COMMAND => {
                let id = (wparam.0 & 0xffff) as u32;
                match id {
                    ID_TRAY_OPEN => {
                        with_app(|a| a.show());
                    }
                    ID_TRAY_QUIT => {
                        let _ = DestroyWindow(hwnd);
                    }
                    _ => {
                        let code = ((wparam.0 >> 16) & 0xffff) as u32;
                        if code == BN_CLICKED {
                            with_app(|a| a.command(id as i32));
                        }
                    }
                }
                LRESULT(0)
            }
            WM_REQUEST_QUIT => {
                let _ = DestroyWindow(hwnd);
                LRESULT(0)
            }
            WM_TIMER => {
                if wparam.0 == TIMER_REFRESH {
                    with_app(|a| a.refresh());
                }
                LRESULT(0)
            }
            WM_TRAY => {
                match (lparam.0 & 0xffff) as u32 {
                    WM_LBUTTONUP | WM_LBUTTONDBLCLK => {
                        with_app(|a| a.show());
                    }
                    WM_RBUTTONUP => {
                        with_app(|a| a.tray_menu());
                    }
                    _ => {}
                }
                LRESULT(0)
            }
            WM_CTLCOLORSTATIC => {
                let dc = HDC(wparam.0 as *mut _);
                SetBkMode(dc, TRANSPARENT);
                LRESULT(background_brush().0 as isize)
            }
            WM_ERASEBKGND => {
                let dc = HDC(wparam.0 as *mut _);
                let mut rect = RECT::default();
                let _ = GetClientRect(hwnd, &mut rect);
                FillRect(dc, &rect, background_brush());
                LRESULT(1)
            }
            WM_DPICHANGED => {
                let dpi = (wparam.0 & 0xffff) as u32;
                with_app(|a| a.set_dpi(dpi));
                let r = &*(lparam.0 as *const RECT);
                let _ = SetWindowPos(hwnd, None, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
                LRESULT(0)
            }
            WM_CLOSE => {
                with_app(|a| a.hide());
                LRESULT(0)
            }
            WM_ENDSESSION => {
                // Windows 종료·로그오프: 해상도를 되돌리고 끝낸다
                if wparam.0 != 0 {
                    with_app(|a| a.server.shutdown());
                }
                LRESULT(0)
            }
            WM_DESTROY => {
                with_app(|a| {
                    a.remove_tray();
                    a.server.shutdown();
                });
                PostQuitMessage(0);
                LRESULT(0)
            }
            _ => {
                if msg == taskbar_created_message() {
                    // 탐색기가 다시 시작되면 알림 영역 아이콘을 다시 등록
                    with_app(|a| a.add_tray());
                    return LRESULT(0);
                }
                DefWindowProcW(hwnd, msg, wparam, lparam)
            }
        }
    }
}

fn taskbar_created_message() -> u32 {
    use std::sync::OnceLock;
    static MESSAGE: OnceLock<u32> = OnceLock::new();
    *MESSAGE.get_or_init(|| unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) })
}

/// 이미 실행 중이면 그 창을 앞으로 가져온다. true면 이 프로세스는 끝내야 함
fn already_running(replace: bool) -> bool {
    unsafe {
        let _ = CreateMutexW(None, false, w!("Local\\PadDeskHostInstance"));
        if GetLastError() != ERROR_ALREADY_EXISTS {
            return false;
        }
        if replace {
            // 관리자 권한으로 다시 실행하는 경우: 이전 프로세스가 끝나기를 잠시 기다린다
            for _ in 0..50 {
                std::thread::sleep(std::time::Duration::from_millis(100));
                if FindWindowW(CLASS_NAME, None).is_err() {
                    return false;
                }
            }
        }
        if let Ok(existing) = FindWindowW(CLASS_NAME, None) {
            let _ = ShowWindow(existing, SW_SHOWNORMAL);
            let _ = SetForegroundWindow(existing);
        }
        true
    }
}

pub fn run() {
    let args: Vec<String> = std::env::args().collect();
    let background = args.iter().any(|a| a == "--background");
    let replace = args.iter().any(|a| a == "--replace");

    unsafe {
        // 화면 좌표가 실제 픽셀과 일치해야 캡처·입력이 어긋나지 않는다 (매니페스트에도 선언)
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    }
    // 실행 중인 호스트의 로그를 건드리지 않도록 먼저 확인한다
    if already_running(replace) {
        return;
    }
    crate::log::init(sys::log_path());
    std::panic::set_hook(Box::new(|info| {
        crate::logln!("치명적 오류: {info}");
    }));
    crate::logln!("PadDesk Host {} 시작", env!("CARGO_PKG_VERSION"));

    let mut config = sys::load_config();
    let password = config.password_protected.as_deref().and_then(sys::unprotect);
    let password = match password {
        Some(p) if !p.is_empty() => p,
        _ => {
            let p = config::random_password();
            config.password_protected = sys::protect(&p);
            sys::save_config(&config);
            p
        }
    };

    let options = Arc::new(Options {
        auto_resolution: AtomicBool::new(config.auto_resolution),
        command_like_ctrl: AtomicBool::new(config.command_like_ctrl),
        keep_awake: AtomicBool::new(config.keep_awake),
    });
    let backend = Arc::new(WinBackend::new(options.clone()));
    backend.refresh_power();
    let server = Server::new(backend.clone(), password, config.sync_clipboard);

    unsafe {
        let hinstance = GetModuleHandleW(None).unwrap_or_default();
        let icc = INITCOMMONCONTROLSEX {
            dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
            dwICC: ICC_STANDARD_CLASSES,
        };
        let _ = InitCommonControlsEx(&icc);
        let icon = app_icon();
        let class = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(window_proc),
            hInstance: hinstance.into(),
            hIcon: icon,
            hIconSm: icon,
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            lpszClassName: CLASS_NAME,
            ..Default::default()
        };
        RegisterClassExW(&class);

        let style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
        // 창 크기는 현재 모니터 DPI에 맞춰 계산
        let system_dpi = GetDpiForSystem().max(96);
        let mut rect = RECT { left: 0, top: 0, right: scale(480, system_dpi), bottom: scale(510, system_dpi) };
        let _ = AdjustWindowRectExForDpi(&mut rect, style, false, WINDOW_EX_STYLE(0), system_dpi);
        let window = match CreateWindowExW(
            WINDOW_EX_STYLE(0),
            CLASS_NAME,
            w!("PadDesk Host"),
            style,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            rect.right - rect.left,
            rect.bottom - rect.top,
            None,
            None,
            Some(hinstance.into()),
            None,
        ) {
            Ok(w) => w,
            Err(e) => {
                crate::logln!("창을 만들 수 없습니다: {e}");
                return;
            }
        };
        MAIN_WINDOW.store(window.0 as isize, Ordering::Relaxed);
        BACKGROUND.store(GetSysColorBrush(COLOR_WINDOW).0 as isize, Ordering::Relaxed);
        let dpi = GetDpiForWindow(window).max(96);

        let mut app = App {
            window,
            server: server.clone(),
            backend,
            options,
            config,
            controls: Vec::new(),
            status_label: HWND::default(),
            address_label: HWND::default(),
            tailscale_label: HWND::default(),
            connection_label: HWND::default(),
            disconnect_button: HWND::default(),
            password_edit: HWND::default(),
            font: make_font(13, FW_NORMAL.0 as i32, dpi),
            title_font: make_font(17, FW_SEMIBOLD.0 as i32, dpi),
            tray_added: false,
            last_status: String::new(),
            last_addresses: String::new(),
            last_tailscale: String::new(),
            last_connection: String::new(),
            hide_notice_shown: AtomicBool::new(false),
            dpi,
        };
        app.build();
        app.add_tray();
        APP.with(|a| *a.borrow_mut() = Some(app));

        server.start();
        SetTimer(Some(window), TIMER_REFRESH, 1000, None);
        if !background {
            let _ = ShowWindow(window, SW_SHOWNORMAL);
            let _ = SetForegroundWindow(window);
            let _ = SetFocus(None);
        }

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            // Tab 키로 컨트롤 이동
            if IsDialogMessageW(window, &msg).as_bool() {
                continue;
            }
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    crate::logln!("종료");
    // 스레드가 많아 정리를 기다리지 않고 끝낸다 (Windows가 임시 해상도도 함께 되돌린다)
    std::process::exit(0);
}
