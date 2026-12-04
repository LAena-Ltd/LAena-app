//! 텍스트 클립보드 공유 (Host/SystemMonitors.swift의 ClipboardMonitor에 대응).

use super::MAIN_WINDOW;
use crate::backend::ClipboardSync;
use std::sync::atomic::Ordering;
use std::time::Duration;
use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL, HWND};
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE};

const CF_UNICODETEXT: u32 = 13;
const MAX_TEXT_BYTES: usize = 4_000_000;

pub struct WinClipboard {
    last_sequence: u32,
}

impl WinClipboard {
    pub fn new() -> WinClipboard {
        WinClipboard { last_sequence: unsafe { GetClipboardSequenceNumber() } }
    }
}

/// 다른 앱이 클립보드를 잡고 있을 수 있어 잠깐 재시도한다
fn open(owner: Option<HWND>) -> bool {
    for _ in 0..5 {
        if unsafe { OpenClipboard(owner) }.is_ok() {
            return true;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
    false
}

fn owner_window() -> Option<HWND> {
    let raw = MAIN_WINDOW.load(Ordering::Relaxed);
    (raw != 0).then_some(HWND(raw as *mut _))
}

impl ClipboardSync for WinClipboard {
    fn poll_text(&mut self) -> Option<String> {
        unsafe {
            let sequence = GetClipboardSequenceNumber();
            if sequence == self.last_sequence {
                return None;
            }
            self.last_sequence = sequence;
            if !IsClipboardFormatAvailable(CF_UNICODETEXT).is_ok() || !open(owner_window()) {
                return None;
            }
            let text = (|| {
                let handle = GetClipboardData(CF_UNICODETEXT).ok()?;
                let global = HGLOBAL(handle.0);
                let size = GlobalSize(global);
                let ptr = GlobalLock(global) as *const u16;
                if ptr.is_null() {
                    return None;
                }
                let max_units = size / 2;
                let units = std::slice::from_raw_parts(ptr, max_units);
                let len = units.iter().position(|&c| c == 0).unwrap_or(max_units);
                let text = String::from_utf16_lossy(&units[..len]);
                let _ = GlobalUnlock(global);
                Some(text)
            })();
            let _ = CloseClipboard();
            text.filter(|t| !t.is_empty() && t.len() < MAX_TEXT_BYTES)
        }
    }

    fn set_text(&mut self, text: &str) {
        let units: Vec<u16> = text.encode_utf16().chain([0]).collect();
        unsafe {
            // 소유자 창 없이 비우면 SetClipboardData가 실패한다
            let Some(owner) = owner_window() else { return };
            if !open(Some(owner)) {
                crate::logln!("클립보드를 열 수 없습니다");
                return;
            }
            let _ = EmptyClipboard();
            let bytes = units.len() * 2;
            if let Ok(global) = GlobalAlloc(GMEM_MOVEABLE, bytes) {
                let ptr = GlobalLock(global) as *mut u16;
                if ptr.is_null() {
                    let _ = GlobalFree(Some(global));
                } else {
                    std::ptr::copy_nonoverlapping(units.as_ptr(), ptr, units.len());
                    let _ = GlobalUnlock(global);
                    // 성공하면 메모리는 시스템 소유가 된다
                    if SetClipboardData(CF_UNICODETEXT, Some(HANDLE(global.0))).is_err() {
                        let _ = GlobalFree(Some(global));
                    }
                }
            }
            let _ = CloseClipboard();
            // 받은 내용을 다시 iPad로 되돌려 보내지 않도록 기억
            self.last_sequence = GetClipboardSequenceNumber();
        }
    }
}
