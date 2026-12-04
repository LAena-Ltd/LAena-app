//! 현재 커서 모양을 PNG로 만들어 iPad에 보낸다 → iPad가 커서를 직접 그려서 커서 지연이 없다.

use crate::backend::CursorSource;
use crate::cursorimg;
use crate::protocol::CursorImage;
use windows::Win32::Foundation::POINT;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::WindowsAndMessaging::{
    GetCursorInfo, GetCursorPos, GetIconInfo, CURSORINFO, CURSOR_SHOWING, HICON, ICONINFO,
};

pub struct WinCursor {
    last: Option<isize>,
}

impl WinCursor {
    pub fn new() -> WinCursor {
        WinCursor { last: None }
    }
}

/// 비트맵을 위→아래 순서의 32비트 BGRA로 읽는다
unsafe fn read_bitmap(dc: HDC, bitmap: HBITMAP, w: i32, h: i32) -> Option<Vec<u8>> {
    unsafe {
        let mut info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w,
                biHeight: -h,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut buf = vec![0u8; (w * h * 4) as usize];
        let lines = GetDIBits(dc, bitmap, 0, h as u32, Some(buf.as_mut_ptr() as *mut _), &mut info, DIB_RGB_COLORS);
        (lines == h).then_some(buf)
    }
}

unsafe fn bitmap_size(bitmap: HBITMAP) -> Option<(i32, i32)> {
    unsafe {
        let mut bm = BITMAP::default();
        let n = GetObjectW(bitmap.into(), std::mem::size_of::<BITMAP>() as i32, Some(&mut bm as *mut _ as *mut _));
        (n != 0 && bm.bmWidth > 0 && bm.bmHeight > 0).then_some((bm.bmWidth, bm.bmHeight))
    }
}

fn build_image(cursor: HICON) -> Option<CursorImage> {
    unsafe {
        let mut info = ICONINFO::default();
        GetIconInfo(cursor, &mut info).ok()?;
        let dc = GetDC(None);
        let result = (|| {
            let (rgba, w, h) = if !info.hbmColor.is_invalid() {
                let (w, h) = bitmap_size(info.hbmColor)?;
                let color = read_bitmap(dc, info.hbmColor, w, h)?;
                let mask = if info.hbmMask.is_invalid() {
                    None
                } else {
                    read_bitmap(dc, info.hbmMask, w, h).map(|m| m.chunks_exact(4).map(|p| p[0]).collect::<Vec<u8>>())
                };
                (cursorimg::from_color(w as usize, h as usize, &color, mask.as_deref()), w, h)
            } else {
                // 흑백 커서: 마스크 위쪽 절반이 AND, 아래쪽 절반이 XOR
                let (w, double_h) = bitmap_size(info.hbmMask)?;
                let h = double_h / 2;
                let bits = read_bitmap(dc, info.hbmMask, w, double_h)?;
                let values: Vec<u8> = bits.chunks_exact(4).map(|p| p[0]).collect();
                let split = (w * h) as usize;
                (cursorimg::from_mono(w as usize, h as usize, &values[..split], &values[split..split * 2]), w, h)
            };
            Some(CursorImage {
                hotspot_x: info.xHotspot as f32,
                hotspot_y: info.yHotspot as f32,
                width: w as f32,
                height: h as f32,
                png: cursorimg::encode_png(w as u32, h as u32, &rgba)?,
            })
        })();
        ReleaseDC(None, dc);
        if !info.hbmColor.is_invalid() {
            let _ = DeleteObject(info.hbmColor.into());
        }
        if !info.hbmMask.is_invalid() {
            let _ = DeleteObject(info.hbmMask.into());
        }
        result
    }
}

/// 앱이 커서를 숨겼을 때 (타이핑 중, 동영상 전체 화면 등) 보낼 투명한 커서
fn hidden_image() -> Option<CursorImage> {
    Some(CursorImage {
        hotspot_x: 0.0,
        hotspot_y: 0.0,
        width: 1.0,
        height: 1.0,
        png: cursorimg::encode_png(1, 1, &[0, 0, 0, 0])?,
    })
}

impl CursorSource for WinCursor {
    fn poll_image(&mut self) -> Option<CursorImage> {
        unsafe {
            let mut ci = CURSORINFO { cbSize: std::mem::size_of::<CURSORINFO>() as u32, ..Default::default() };
            GetCursorInfo(&mut ci).ok()?;
            let visible = ci.flags.0 & CURSOR_SHOWING.0 != 0 && !ci.hCursor.is_invalid();
            let id = if visible { ci.hCursor.0 as isize } else { -1 };
            if self.last == Some(id) {
                return None;
            }
            let image = if visible { build_image(HICON(ci.hCursor.0)) } else { hidden_image() };
            // 만들지 못한 커서를 매번 다시 시도하지 않는다 (iPad는 이전 모양을 유지)
            self.last = Some(id);
            image
        }
    }

    fn invalidate(&mut self) {
        self.last = None;
    }

    fn position(&self) -> Option<(i32, i32)> {
        unsafe {
            let mut p = POINT::default();
            GetCursorPos(&mut p).ok()?;
            Some((p.x, p.y))
        }
    }
}
