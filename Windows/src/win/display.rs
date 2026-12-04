//! 연결 중에 모니터 해상도를 iPad 비율에 맞게 잠시 바꾼다.
//! CDS_FULLSCREEN은 임시 변경이라 레지스트리에 저장되지 않고, 프로그램이 비정상 종료해도 Windows가 되돌린다.

use crate::modepick::{self, Mode};
use std::sync::Mutex;
use windows::core::PCWSTR;
use windows::Win32::Graphics::Gdi::{
    ChangeDisplaySettingsExW, EnumDisplayDevicesW, EnumDisplaySettingsW, CDS_FULLSCREEN, CDS_TYPE,
    DEVMODEW, DISPLAY_DEVICEW, DISPLAY_DEVICE_ATTACHED_TO_DESKTOP, DISPLAY_DEVICE_PRIMARY_DEVICE,
    DISP_CHANGE_SUCCESSFUL, DM_BITSPERPEL, DM_DISPLAYFREQUENCY, DM_PELSHEIGHT, DM_PELSWIDTH,
    ENUM_CURRENT_SETTINGS, ENUM_DISPLAY_SETTINGS_MODE,
};

fn primary_device() -> Option<Vec<u16>> {
    unsafe {
        let mut i = 0;
        loop {
            let mut dd = DISPLAY_DEVICEW { cb: std::mem::size_of::<DISPLAY_DEVICEW>() as u32, ..Default::default() };
            if !EnumDisplayDevicesW(PCWSTR::null(), i, &mut dd, 0).as_bool() {
                return None;
            }
            if (dd.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP).0 != 0 && (dd.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE).0 != 0 {
                let len = dd.DeviceName.iter().position(|&c| c == 0).unwrap_or(dd.DeviceName.len());
                let mut name = dd.DeviceName[..len].to_vec();
                name.push(0);
                return Some(name);
            }
            i += 1;
        }
    }
}

fn new_devmode() -> DEVMODEW {
    DEVMODEW { dmSize: std::mem::size_of::<DEVMODEW>() as u16, ..Default::default() }
}

fn to_mode(d: &DEVMODEW) -> Mode {
    Mode { w: d.dmPelsWidth, h: d.dmPelsHeight, hz: d.dmDisplayFrequency, bpp: d.dmBitsPerPel }
}

fn current_mode(device: &[u16]) -> Option<Mode> {
    unsafe {
        let mut d = new_devmode();
        EnumDisplaySettingsW(PCWSTR(device.as_ptr()), ENUM_CURRENT_SETTINGS, &mut d).as_bool().then(|| to_mode(&d))
    }
}

fn list_modes(device: &[u16]) -> Vec<Mode> {
    let mut out = Vec::new();
    unsafe {
        let mut i = 0;
        loop {
            let mut d = new_devmode();
            if !EnumDisplaySettingsW(PCWSTR(device.as_ptr()), ENUM_DISPLAY_SETTINGS_MODE(i), &mut d).as_bool() {
                break;
            }
            let m = to_mode(&d);
            if !out.contains(&m) {
                out.push(m);
            }
            i += 1;
        }
    }
    out
}

#[derive(Default)]
struct State {
    changed_device: Option<Vec<u16>>,
}

pub struct DisplayManager {
    state: Mutex<State>,
}

/// 해상도를 맞춘 결과
pub enum FitResult {
    /// 이미 맞거나 더 나은 모드가 없어 그대로
    Unchanged,
    Changed { w: u32, h: u32 },
    Failed(String),
}

impl DisplayManager {
    pub fn new() -> DisplayManager {
        DisplayManager { state: Mutex::new(State::default()) }
    }

    pub fn fit_primary(&self, client_w: i64, client_h: i64, scale: f64) -> FitResult {
        let mut state = self.state.lock().unwrap();
        let Some(device) = primary_device() else {
            return FitResult::Failed("주 모니터를 찾을 수 없습니다".into());
        };
        let Some(current) = current_mode(&device) else {
            return FitResult::Failed("현재 해상도를 읽을 수 없습니다".into());
        };
        let modes = list_modes(&device);
        let Some(mode) = modepick::pick_mode(&modes, current, client_w, client_h, scale, state.changed_device.is_some()) else {
            return FitResult::Unchanged;
        };
        crate::logln!("해상도 변경 {}x{} → {}x{}@{}", current.w, current.h, mode.w, mode.h, mode.hz);
        unsafe {
            let mut d = new_devmode();
            d.dmPelsWidth = mode.w;
            d.dmPelsHeight = mode.h;
            d.dmBitsPerPel = mode.bpp;
            d.dmDisplayFrequency = mode.hz;
            d.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYFREQUENCY;
            let r = ChangeDisplaySettingsExW(PCWSTR(device.as_ptr()), Some(&d), None, CDS_FULLSCREEN, None);
            if r != DISP_CHANGE_SUCCESSFUL {
                return FitResult::Failed(format!("해상도를 바꾸지 못했습니다 ({})", r.0));
            }
        }
        state.changed_device = Some(device);
        FitResult::Changed { w: mode.w, h: mode.h }
    }

    /// 바꾼 해상도를 레지스트리에 저장된 원래 값으로 되돌린다
    pub fn restore(&self) {
        let mut state = self.state.lock().unwrap();
        if let Some(device) = state.changed_device.take() {
            crate::logln!("해상도 복원");
            unsafe {
                let r = ChangeDisplaySettingsExW(PCWSTR(device.as_ptr()), None, None, CDS_TYPE(0), None);
                if r != DISP_CHANGE_SUCCESSFUL {
                    crate::logln!("해상도 복원 실패 ({})", r.0);
                }
            }
        }
    }
}
