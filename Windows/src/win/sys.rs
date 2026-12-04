//! 시스템 기능 모음: 파일 위치, 비밀번호 암호화, 자동 실행, 방화벽, 잠자기 방지.

use crate::config::{self, Config};
use std::path::PathBuf;
use std::sync::mpsc::{channel, Sender};
use std::sync::atomic::{AtomicBool, Ordering};
use windows::core::{w, HSTRING, PCWSTR, PWSTR};
use windows::Win32::Foundation::{HLOCAL, HWND, LocalFree};
use windows::Win32::Media::{timeBeginPeriod, timeEndPeriod};
use windows::Win32::Security::Cryptography::{
    CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
};
use windows::Win32::System::Power::{
    SetThreadExecutionState, ES_CONTINUOUS, ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED,
};
use windows::Win32::System::Registry::{
    RegDeleteKeyValueW, RegGetValueW, RegSetKeyValueW, HKEY_CURRENT_USER, REG_SZ, RRF_RT_REG_SZ,
};
use windows::Win32::System::SystemInformation::{ComputerNamePhysicalDnsHostname, GetComputerNameExW};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::{SW_HIDE, SW_SHOWNORMAL};

const RUN_KEY: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const RUN_VALUE: PCWSTR = w!("PadDesk Host");

pub fn app_dir() -> PathBuf {
    let base = std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("PadDesk")
}

pub fn log_path() -> PathBuf {
    app_dir().join("host.log")
}

fn config_path() -> PathBuf {
    app_dir().join("config.json")
}

pub fn load_config() -> Config {
    std::fs::read_to_string(config_path()).map(|t| Config::parse(&t)).unwrap_or_default()
}

pub fn save_config(c: &Config) {
    let _ = std::fs::create_dir_all(app_dir());
    if let Err(e) = std::fs::write(config_path(), c.to_text()) {
        crate::logln!("설정 저장 실패: {e}");
    }
}

/// 비밀번호를 이 Windows 계정만 풀 수 있게 암호화
pub fn protect(secret: &str) -> Option<String> {
    unsafe {
        let input = CRYPT_INTEGER_BLOB { cbData: secret.len() as u32, pbData: secret.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB::default();
        CryptProtectData(&input, w!("PadDesk"), None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
        let bytes = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        let _ = LocalFree(Some(HLOCAL(out.pbData as *mut _)));
        Some(config::to_hex(&bytes))
    }
}

pub fn unprotect(stored: &str) -> Option<String> {
    let data = config::from_hex(stored)?;
    unsafe {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB::default();
        CryptUnprotectData(&input, None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out).ok()?;
        let bytes = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        let _ = LocalFree(Some(HLOCAL(out.pbData as *mut _)));
        String::from_utf8(bytes).ok()
    }
}

pub fn computer_name() -> String {
    unsafe {
        let mut size = 0u32;
        let _ = GetComputerNameExW(ComputerNamePhysicalDnsHostname, None, &mut size);
        let mut buf = vec![0u16; size as usize + 1];
        if size > 0 && GetComputerNameExW(ComputerNamePhysicalDnsHostname, Some(PWSTR(buf.as_mut_ptr())), &mut size).is_ok() {
            let name = String::from_utf16_lossy(&buf[..size as usize]);
            if !name.is_empty() {
                return name;
            }
        }
        "Windows PC".to_string()
    }
}

fn exe_path() -> String {
    std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default()
}

pub fn autostart_enabled() -> bool {
    unsafe {
        let mut size = 0u32;
        RegGetValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE, RRF_RT_REG_SZ, None, None, Some(&mut size)).is_ok()
    }
}

pub fn set_autostart(on: bool) {
    unsafe {
        if on {
            let value: Vec<u16> = format!("\"{}\" --background", exe_path()).encode_utf16().chain([0]).collect();
            let r = RegSetKeyValueW(
                HKEY_CURRENT_USER,
                RUN_KEY,
                RUN_VALUE,
                REG_SZ.0,
                Some(value.as_ptr() as *const _),
                (value.len() * 2) as u32,
            );
            if r.is_err() {
                crate::logln!("자동 실행 등록 실패: {r:?}");
            }
        } else {
            let _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, RUN_KEY, RUN_VALUE);
        }
    }
}

/// 방화벽에 이 프로그램을 허용한다 (관리자 확인 창이 뜬다). 공용 네트워크 프로필에서도 접속되도록 전체 프로필에 추가
pub fn add_firewall_rule(owner: HWND) {
    let args = format!(
        "advfirewall firewall add rule name=\"PadDesk Host\" dir=in action=allow program=\"{}\" enable=yes profile=any",
        exe_path()
    );
    unsafe {
        let r = ShellExecuteW(Some(owner), w!("runas"), w!("netsh.exe"), &HSTRING::from(args), None, SW_HIDE);
        crate::logln!("방화벽 규칙 추가 요청: {}", r.0 as isize);
    }
}

/// 관리자 권한 창도 조작할 수 있게 다시 실행
pub fn relaunch_as_admin(owner: HWND) -> bool {
    unsafe {
        let exe = HSTRING::from(exe_path());
        let r = ShellExecuteW(Some(owner), w!("runas"), &exe, w!("--replace"), None, SW_SHOWNORMAL);
        r.0 as isize > 32
    }
}

pub fn open_folder(path: &std::path::Path) {
    unsafe {
        let p = HSTRING::from(path.display().to_string());
        let _ = ShellExecuteW(None, w!("open"), &p, None, None, SW_SHOWNORMAL);
    }
}

static PRECISE_TIMERS: AtomicBool = AtomicBool::new(false);

/// 연결 중에만 타이머 해상도를 1ms로 (캡처·전송 대기가 정확해진다)
pub fn set_precise_timers(on: bool) {
    if PRECISE_TIMERS.swap(on, Ordering::SeqCst) != on {
        unsafe {
            if on {
                timeBeginPeriod(1);
            } else {
                timeEndPeriod(1);
            }
        }
    }
}

/// 잠자기 방지. SetThreadExecutionState는 스레드 단위이므로 전용 스레드에서 유지한다
pub struct PowerGuard {
    tx: Sender<(bool, bool)>,
}

impl PowerGuard {
    pub fn new() -> PowerGuard {
        let (tx, rx) = channel::<(bool, bool)>();
        let _ = std::thread::Builder::new().name("paddesk-power".into()).spawn(move || {
            for (system, display) in rx {
                let mut flags = ES_CONTINUOUS;
                if system {
                    flags |= ES_SYSTEM_REQUIRED;
                }
                if display {
                    flags |= ES_DISPLAY_REQUIRED;
                }
                unsafe {
                    SetThreadExecutionState(flags);
                }
            }
        });
        PowerGuard { tx }
    }

    pub fn update(&self, prevent_system_sleep: bool, prevent_display_sleep: bool) {
        let _ = self.tx.send((prevent_system_sleep, prevent_display_sleep));
    }
}
