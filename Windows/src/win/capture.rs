//! 화면 캡처.
//! - DXGI Desktop Duplication: 화면이 바뀔 때만 프레임이 오고(정지 화면 = 트래픽 0), GPU 안에서 끝나 지연이 적다
//! - GDI: Desktop Duplication을 쓸 수 없을 때(일부 원격 세션, 오래된 드라이버)의 대체 경로. 느리지만 어디서나 동작
//! VideoConverter는 GPU로 BGRA → NV12 변환과 축소를 한다.

use std::time::{Duration, Instant};
use windows::core::Interface;
use windows::Win32::Foundation::{E_ACCESSDENIED, HMODULE, RECT};
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::WindowsAndMessaging::{
    DrawIconEx, GetCursorInfo, GetIconInfo, CURSORINFO, CURSOR_SHOWING, DI_NORMAL, HICON, ICONINFO,
};

pub fn hr(what: &str, e: windows::core::Error) -> String {
    format!("{what}: {e}")
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum OutputChoice {
    Primary,
    /// 주 모니터가 아닌 첫 모니터 (보조 모니터·더미 플러그·가상 디스플레이 드라이버)
    Secondary,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct DesktopRect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

struct FoundOutput {
    adapter: IDXGIAdapter1,
    output: IDXGIOutput1,
    rect: DesktopRect,
    rotation: DXGI_MODE_ROTATION,
    vendor_id: u32,
}

fn find_output(choice: OutputChoice) -> Result<FoundOutput, String> {
    unsafe {
        let factory: IDXGIFactory1 = CreateDXGIFactory1().map_err(|e| hr("DXGI", e))?;
        let mut a = 0;
        while let Ok(adapter) = factory.EnumAdapters1(a) {
            let mut o = 0;
            while let Ok(output) = adapter.EnumOutputs(o) {
                o += 1;
                let Ok(desc) = output.GetDesc() else { continue };
                if !desc.AttachedToDesktop.as_bool() {
                    continue;
                }
                let mut info = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
                let primary = GetMonitorInfoW(desc.Monitor, &mut info).as_bool() && info.dwFlags & 1 != 0;
                if primary != (choice == OutputChoice::Primary) {
                    continue;
                }
                let Ok(output1) = output.cast::<IDXGIOutput1>() else { continue };
                let r: RECT = desc.DesktopCoordinates;
                let vendor_id = adapter.GetDesc1().map(|d| d.VendorId).unwrap_or(0);
                return Ok(FoundOutput {
                    adapter,
                    output: output1,
                    rect: DesktopRect { x: r.left, y: r.top, w: r.right - r.left, h: r.bottom - r.top },
                    rotation: desc.Rotation,
                    vendor_id,
                });
            }
            a += 1;
        }
        Err("모니터를 찾을 수 없습니다".into())
    }
}

/// 복제를 시작하지 않고 모니터 영역만 읽는다 (같은 모니터를 두 번 복제할 수는 없다)
pub fn output_rect(choice: OutputChoice) -> Option<DesktopRect> {
    find_output(choice).ok().map(|f| f.rect)
}

/// 주 모니터가 아닌 모니터가 있는지
pub fn has_secondary_output() -> bool {
    find_output(OutputChoice::Secondary).is_ok()
}

/// DXGI 없이 주 모니터 영역을 구한다 (GDI 경로용)
pub fn primary_rect_gdi() -> DesktopRect {
    use windows::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXSCREEN, SM_CYSCREEN};
    unsafe { DesktopRect { x: 0, y: 0, w: GetSystemMetrics(SM_CXSCREEN), h: GetSystemMetrics(SM_CYSCREEN) } }
}

pub struct Gpu {
    pub device: ID3D11Device,
    pub context: ID3D11DeviceContext,
    pub vendor_id: u32,
}

fn create_device(adapter: &IDXGIAdapter1, vendor_id: u32) -> Result<Gpu, String> {
    unsafe {
        let levels = [D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0];
        let mut last = String::new();
        for flags in [D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, D3D11_CREATE_DEVICE_BGRA_SUPPORT] {
            let mut device = None;
            let mut context = None;
            match D3D11CreateDevice(
                adapter,
                D3D_DRIVER_TYPE_UNKNOWN,
                HMODULE::default(),
                flags,
                Some(&levels),
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            ) {
                Ok(()) => {
                    let (Some(device), Some(context)) = (device, context) else { continue };
                    // 인코더가 다른 스레드에서 같은 장치를 쓰므로 보호를 켠다
                    if let Ok(mt) = device.cast::<ID3D11Multithread>() {
                        let _ = mt.SetMultithreadProtected(true);
                    }
                    return Ok(Gpu { device, context, vendor_id });
                }
                Err(e) => last = e.to_string(),
            }
        }
        Err(format!("D3D11 장치: {last}"))
    }
}

pub enum Poll {
    Idle,
    NewFrame,
    /// 캡처를 다시 만들어야 함 (해상도 변경, 잠금 화면 등)
    Lost,
}

/// BGRA 픽셀 접근 결과
pub struct Bgra<'a> {
    pub data: &'a [u8],
    pub stride: usize,
    pub w: usize,
    pub h: usize,
}

// ── DXGI ─────────────────────────────────────────

pub struct DxgiCapture {
    pub gpu: Gpu,
    dup: IDXGIOutputDuplication,
    pub rect: DesktopRect,
    pub rotation: DXGI_MODE_ROTATION,
    show_cursor: bool,
    /// 최신 화면 (커서를 합성한 경우 합성 결과)
    pub latest: Option<ID3D11Texture2D>,
    clean: Option<ID3D11Texture2D>,
    staging: Option<ID3D11Texture2D>,
    tex_w: u32,
    tex_h: u32,
    mapped: bool,
    in_system_memory: bool,
    created: Instant,
}

/// 화면이 멈춰 있으면 Desktop Duplication이 첫 프레임을 주지 않거나 빈 프레임을 주는 경우가 있다.
/// 이만큼 기다려도 안 오면 GDI로 한 번 읽어 채운다 (안 그러면 화면이 바뀔 때까지 iPad가 검게 나온다)
const FIRST_FRAME_WAIT: Duration = Duration::from_millis(250);

/// 왜 Desktop Duplication을 시작하지 못했는지
pub enum DxgiError {
    /// 잠금 화면·UAC 창 등으로 지금만 불가능 (곧 다시 시도)
    Temporary(String),
    /// 이 환경에서는 쓸 수 없음 (GDI로 전환)
    Unsupported(String),
}

impl DxgiCapture {
    pub fn new(choice: OutputChoice, show_cursor: bool) -> Result<DxgiCapture, DxgiError> {
        let found = find_output(choice).map_err(DxgiError::Unsupported)?;
        let gpu = create_device(&found.adapter, found.vendor_id).map_err(DxgiError::Unsupported)?;
        let dup = unsafe { found.output.DuplicateOutput(&gpu.device) }.map_err(|e| {
            let text = format!("DuplicateOutput: {e}");
            let code = e.code();
            if code == E_ACCESSDENIED || code == DXGI_ERROR_NOT_CURRENTLY_AVAILABLE || code == DXGI_ERROR_SESSION_DISCONNECTED {
                DxgiError::Temporary(text)
            } else {
                DxgiError::Unsupported(text)
            }
        })?;
        let desc = unsafe { dup.GetDesc() };
        Ok(DxgiCapture {
            gpu,
            dup,
            rect: found.rect,
            rotation: found.rotation,
            show_cursor,
            latest: None,
            clean: None,
            staging: None,
            tex_w: desc.ModeDesc.Width,
            tex_h: desc.ModeDesc.Height,
            mapped: false,
            in_system_memory: desc.DesktopImageInSystemMemory.as_bool(),
            created: Instant::now(),
        })
    }

    pub fn vendor_id(&self) -> u32 {
        self.gpu.vendor_id
    }

    pub fn texture_size(&self) -> (u32, u32) {
        (self.tex_w, self.tex_h)
    }

    fn make_textures(&mut self, w: u32, h: u32) -> Result<(), String> {
        unsafe {
            let mut desc = D3D11_TEXTURE2D_DESC {
                Width: w,
                Height: h,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Usage: D3D11_USAGE_DEFAULT,
                BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_SHADER_RESOURCE.0) as u32,
                CPUAccessFlags: 0,
                MiscFlags: 0,
            };
            if self.show_cursor {
                let mut clean = None;
                self.gpu.device.CreateTexture2D(&desc, None, Some(&mut clean)).map_err(|e| hr("화면 텍스처", e))?;
                self.clean = clean;
                desc.MiscFlags = D3D11_RESOURCE_MISC_GDI_COMPATIBLE.0 as u32; // 커서를 GDI로 그린다
            }
            let mut latest = None;
            self.gpu.device.CreateTexture2D(&desc, None, Some(&mut latest)).map_err(|e| hr("화면 텍스처", e))?;
            self.latest = latest;
            self.staging = None;
            self.tex_w = w;
            self.tex_h = h;
            Ok(())
        }
    }

    pub fn poll(&mut self, timeout_ms: u32) -> Result<Poll, String> {
        unsafe {
            let mut info = DXGI_OUTDUPL_FRAME_INFO::default();
            let mut resource: Option<IDXGIResource> = None;
            if let Err(e) = self.dup.AcquireNextFrame(timeout_ms, &mut info, &mut resource) {
                if e.code() == DXGI_ERROR_WAIT_TIMEOUT {
                    if self.latest.is_none() && self.created.elapsed() > FIRST_FRAME_WAIT && self.seed_from_gdi() {
                        return Ok(Poll::NewFrame);
                    }
                    return Ok(Poll::Idle);
                }
                crate::logln!("AcquireNextFrame: {e}");
                return Ok(Poll::Lost);
            }
            let result = self.handle_frame(&info, resource);
            let _ = self.dup.ReleaseFrame();
            result
        }
    }

    unsafe fn handle_frame(&mut self, info: &DXGI_OUTDUPL_FRAME_INFO, resource: Option<IDXGIResource>) -> Result<Poll, String> {
        unsafe {
            let has_image = info.LastPresentTime != 0 || info.AccumulatedFrames > 0;
            if !has_image && self.latest.is_none() && self.seed_from_gdi() {
                return Ok(Poll::NewFrame);
            }
            let image_changed = has_image || self.latest.is_none();
            let pointer_changed = info.LastMouseUpdateTime != 0;
            if !image_changed && !(self.show_cursor && pointer_changed) {
                return Ok(Poll::Idle);
            }
            if image_changed {
                if self.in_system_memory {
                    self.copy_from_system_memory()?;
                } else {
                    let Some(resource) = resource else { return Ok(Poll::Idle) };
                    let texture: ID3D11Texture2D = resource.cast().map_err(|e| hr("화면 프레임", e))?;
                    let mut desc = D3D11_TEXTURE2D_DESC::default();
                    texture.GetDesc(&mut desc);
                    if self.latest.is_none() || desc.Width != self.tex_w || desc.Height != self.tex_h {
                        self.make_textures(desc.Width, desc.Height)?;
                    }
                    let target = if self.show_cursor { self.clean.as_ref() } else { self.latest.as_ref() };
                    if let Some(target) = target {
                        self.gpu.context.CopyResource(target, &texture);
                    }
                }
            }
            if self.show_cursor {
                self.composite_cursor();
            }
            Ok(Poll::NewFrame)
        }
    }

    unsafe fn copy_from_system_memory(&mut self) -> Result<(), String> {
        unsafe {
            if self.latest.is_none() {
                self.make_textures(self.tex_w, self.tex_h)?;
            }
            let mapped = self.dup.MapDesktopSurface().map_err(|e| hr("MapDesktopSurface", e))?;
            let target = if self.show_cursor { self.clean.as_ref() } else { self.latest.as_ref() };
            if let Some(target) = target {
                self.gpu.context.UpdateSubresource(target, 0, None, mapped.pBits as *const _, mapped.Pitch as u32, 0);
            }
            let _ = self.dup.UnMapDesktopSurface();
            Ok(())
        }
    }

    /// 현재 화면을 GDI로 한 번 읽어 첫 화면으로 쓴다. 회전된 모니터는 표면과 방향이 달라 건너뛴다
    fn seed_from_gdi(&mut self) -> bool {
        if self.rotation != DXGI_MODE_ROTATION_IDENTITY && self.rotation != DXGI_MODE_ROTATION_UNSPECIFIED {
            return false;
        }
        if self.rect.w as u32 != self.tex_w || self.rect.h as u32 != self.tex_h {
            return false;
        }
        let Ok(mut grab) = GdiCapture::new(self.rect, 30, false) else { return false };
        if !matches!(grab.poll(0), Ok(Poll::NewFrame)) {
            return false;
        }
        let Some(image) = grab.bgra() else { return false };
        if self.latest.is_none() && self.make_textures(self.tex_w, self.tex_h).is_err() {
            return false;
        }
        unsafe {
            let target = if self.show_cursor { self.clean.as_ref() } else { self.latest.as_ref() };
            if let Some(target) = target {
                self.gpu.context.UpdateSubresource(target, 0, None, image.data.as_ptr() as *const _, image.stride as u32, 0);
            }
            if self.show_cursor {
                self.composite_cursor();
            }
        }
        crate::logln!("첫 화면을 GDI로 채웠습니다");
        true
    }

    /// iPad에서 커서를 그리지 않는 설정일 때 영상에 커서를 넣는다
    unsafe fn composite_cursor(&mut self) {
        unsafe {
            let (Some(latest), Some(clean)) = (&self.latest, &self.clean) else { return };
            self.gpu.context.CopyResource(latest, clean);
            let Ok(surface) = latest.cast::<IDXGISurface1>() else { return };
            let Ok(dc) = surface.GetDC(false) else { return };
            draw_cursor(dc, self.rect.x, self.rect.y);
            let _ = surface.ReleaseDC(None);
        }
    }

    /// 최신 화면을 CPU에서 읽는다. 다 쓰면 unmap을 불러야 한다
    pub fn map_bgra(&mut self) -> Result<Bgra<'_>, String> {
        unsafe {
            let latest = self.latest.as_ref().ok_or("아직 화면이 없습니다")?;
            if self.staging.is_none() {
                let mut desc = D3D11_TEXTURE2D_DESC::default();
                latest.GetDesc(&mut desc);
                desc.Usage = D3D11_USAGE_STAGING;
                desc.BindFlags = 0;
                desc.MiscFlags = 0;
                desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
                let mut staging = None;
                self.gpu.device.CreateTexture2D(&desc, None, Some(&mut staging)).map_err(|e| hr("읽기 텍스처", e))?;
                self.staging = staging;
            }
            let staging = self.staging.as_ref().ok_or("읽기 텍스처 없음")?;
            self.gpu.context.CopyResource(staging, latest);
            let mut map = D3D11_MAPPED_SUBRESOURCE::default();
            self.gpu.context.Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut map)).map_err(|e| hr("Map", e))?;
            self.mapped = true;
            Ok(Bgra {
                data: std::slice::from_raw_parts(map.pData as *const u8, map.RowPitch as usize * self.tex_h as usize),
                stride: map.RowPitch as usize,
                w: self.tex_w as usize,
                h: self.tex_h as usize,
            })
        }
    }

    pub fn unmap(&mut self) {
        if self.mapped {
            self.mapped = false;
            if let Some(staging) = &self.staging {
                unsafe { self.gpu.context.Unmap(staging, 0) };
            }
        }
    }
}

/// 현재 커서를 DC에 그린다. origin은 DC 왼쪽 위의 데스크톱 좌표
unsafe fn draw_cursor(dc: HDC, origin_x: i32, origin_y: i32) {
    unsafe {
        let mut ci = CURSORINFO { cbSize: std::mem::size_of::<CURSORINFO>() as u32, ..Default::default() };
        if GetCursorInfo(&mut ci).is_err() || ci.flags.0 & CURSOR_SHOWING.0 == 0 || ci.hCursor.is_invalid() {
            return;
        }
        let icon = HICON(ci.hCursor.0);
        let mut info = ICONINFO::default();
        if GetIconInfo(icon, &mut info).is_err() {
            return;
        }
        let _ = DrawIconEx(
            dc,
            ci.ptScreenPos.x - origin_x - info.xHotspot as i32,
            ci.ptScreenPos.y - origin_y - info.yHotspot as i32,
            icon,
            0,
            0,
            0,
            None,
            DI_NORMAL,
        );
        if !info.hbmColor.is_invalid() {
            let _ = DeleteObject(info.hbmColor.into());
        }
        if !info.hbmMask.is_invalid() {
            let _ = DeleteObject(info.hbmMask.into());
        }
    }
}

// ── GDI ─────────────────────────────────────────

pub struct GdiCapture {
    pub rect: DesktopRect,
    screen: HDC,
    memory: HDC,
    bitmap: HBITMAP,
    previous_object: HGDIOBJ,
    bits: *mut u8,
    previous: Vec<u8>,
    latest: Vec<u8>,
    interval: Duration,
    next_grab: Instant,
    show_cursor: bool,
    has_frame: bool,
}

impl GdiCapture {
    pub fn new(rect: DesktopRect, fps: u32, show_cursor: bool) -> Result<GdiCapture, String> {
        if rect.w <= 0 || rect.h <= 0 {
            return Err("화면 크기를 알 수 없습니다".into());
        }
        unsafe {
            let screen = GetDC(None);
            if screen.is_invalid() {
                return Err("화면 DC를 얻지 못했습니다".into());
            }
            let memory = CreateCompatibleDC(Some(screen));
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: rect.w,
                    biHeight: -rect.h,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits = std::ptr::null_mut();
            let bitmap = CreateDIBSection(Some(memory), &info, DIB_RGB_COLORS, &mut bits, None, 0).map_err(|e| hr("DIB", e))?;
            let previous_object = SelectObject(memory, bitmap.into());
            let size = rect.w as usize * rect.h as usize * 4;
            // GDI는 비싸므로 30fps로 제한
            let fps = fps.clamp(1, 30);
            Ok(GdiCapture {
                rect,
                screen,
                memory,
                bitmap,
                previous_object,
                bits: bits as *mut u8,
                previous: vec![0; size],
                latest: vec![0; size],
                interval: Duration::from_secs_f64(1.0 / fps as f64),
                next_grab: Instant::now(),
                show_cursor,
                has_frame: false,
            })
        }
    }

    pub fn poll(&mut self, timeout_ms: u32) -> Result<Poll, String> {
        let now = Instant::now();
        if now < self.next_grab {
            let wait = (self.next_grab - now).min(Duration::from_millis(timeout_ms as u64));
            std::thread::sleep(wait);
            if Instant::now() < self.next_grab {
                return Ok(Poll::Idle);
            }
        }
        self.next_grab = Instant::now() + self.interval;
        unsafe {
            let (w, h) = (self.rect.w, self.rect.h);
            if BitBlt(self.memory, 0, 0, w, h, Some(self.screen), self.rect.x, self.rect.y, SRCCOPY | CAPTUREBLT).is_err() {
                return Ok(Poll::Lost);
            }
            let _ = GdiFlush();
            if self.show_cursor {
                draw_cursor(self.memory, self.rect.x, self.rect.y);
                let _ = GdiFlush();
            }
            let size = self.latest.len();
            let current = std::slice::from_raw_parts(self.bits, size);
            if self.has_frame && current == self.previous.as_slice() {
                return Ok(Poll::Idle); // 바뀐 것이 없으면 보내지 않는다
            }
            self.previous.copy_from_slice(current);
            self.latest.copy_from_slice(current);
            self.has_frame = true;
            Ok(Poll::NewFrame)
        }
    }

    pub fn bgra(&self) -> Option<Bgra<'_>> {
        self.has_frame.then(|| Bgra {
            data: &self.latest,
            stride: self.rect.w as usize * 4,
            w: self.rect.w as usize,
            h: self.rect.h as usize,
        })
    }
}

impl Drop for GdiCapture {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.memory, self.previous_object);
            let _ = DeleteObject(self.bitmap.into());
            let _ = DeleteDC(self.memory);
            ReleaseDC(None, self.screen);
        }
    }
}

// ── GPU 색 변환 ─────────────────────────────────────────

const POOL_SIZE: usize = 8;

/// BGRA 화면 → NV12 + 스트림 크기로 축소
pub struct VideoConverter {
    video_context: ID3D11VideoContext,
    processor: ID3D11VideoProcessor,
    input_view: ID3D11VideoProcessorInputView,
    outputs: Vec<(ID3D11Texture2D, ID3D11VideoProcessorOutputView)>,
    staging: Option<ID3D11Texture2D>,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    next: usize,
    width: u32,
    height: u32,
}

/// D3D11_VIDEO_PROCESSOR_COLOR_SPACE 비트 필드: YCbCr_Matrix(2번)=BT.709, Nominal_Range(4~5번)=16-235
const OUTPUT_COLOR_BITS: u32 = (1 << 2) | (1 << 4);

impl VideoConverter {
    pub fn new(
        gpu: &Gpu,
        input: &ID3D11Texture2D,
        in_w: u32,
        in_h: u32,
        out_w: u32,
        out_h: u32,
        rotation: DXGI_MODE_ROTATION,
        fps: u32,
    ) -> Result<VideoConverter, String> {
        unsafe {
            let video_device: ID3D11VideoDevice = gpu.device.cast().map_err(|e| hr("비디오 장치", e))?;
            let video_context: ID3D11VideoContext = gpu.context.cast().map_err(|e| hr("비디오 컨텍스트", e))?;
            let rate = DXGI_RATIONAL { Numerator: fps.max(1), Denominator: 1 };
            let content = D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
                InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
                InputFrameRate: rate,
                InputWidth: in_w,
                InputHeight: in_h,
                OutputFrameRate: rate,
                OutputWidth: out_w,
                OutputHeight: out_h,
                Usage: D3D11_VIDEO_USAGE_OPTIMAL_SPEED,
            };
            let enumerator = video_device.CreateVideoProcessorEnumerator(&content).map_err(|e| hr("변환기 목록", e))?;
            let support = enumerator.CheckVideoProcessorFormat(DXGI_FORMAT_NV12).map_err(|e| hr("NV12 확인", e))?;
            if support & D3D11_VIDEO_PROCESSOR_FORMAT_SUPPORT_OUTPUT.0 as u32 == 0 {
                return Err("GPU가 NV12 출력을 지원하지 않습니다".into());
            }
            let processor = video_device.CreateVideoProcessor(&enumerator, 0).map_err(|e| hr("변환기", e))?;

            let input_desc = D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC {
                FourCC: 0,
                ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D,
                Anonymous: D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC_0 {
                    Texture2D: D3D11_TEX2D_VPIV { MipSlice: 0, ArraySlice: 0 },
                },
            };
            let mut input_view = None;
            video_device
                .CreateVideoProcessorInputView(input, &enumerator, &input_desc, Some(&mut input_view))
                .map_err(|e| hr("입력 뷰", e))?;
            let input_view = input_view.ok_or("입력 뷰 없음")?;

            let mut outputs = Vec::with_capacity(POOL_SIZE);
            for _ in 0..POOL_SIZE {
                let texture = Self::make_output_texture(&gpu.device, out_w, out_h)?;
                let output_desc = D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC {
                    ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D,
                    Anonymous: D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC_0 { Texture2D: D3D11_TEX2D_VPOV { MipSlice: 0 } },
                };
                let mut view = None;
                video_device
                    .CreateVideoProcessorOutputView(&texture, &enumerator, &output_desc, Some(&mut view))
                    .map_err(|e| hr("출력 뷰", e))?;
                outputs.push((texture, view.ok_or("출력 뷰 없음")?));
            }

            video_context.VideoProcessorSetStreamFrameFormat(&processor, 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
            video_context.VideoProcessorSetStreamAutoProcessingMode(&processor, 0, false);
            let source = RECT { left: 0, top: 0, right: in_w as i32, bottom: in_h as i32 };
            let dest = RECT { left: 0, top: 0, right: out_w as i32, bottom: out_h as i32 };
            video_context.VideoProcessorSetStreamSourceRect(&processor, 0, true, Some(&source));
            video_context.VideoProcessorSetStreamDestRect(&processor, 0, true, Some(&dest));
            video_context.VideoProcessorSetOutputTargetRect(&processor, true, Some(&dest));
            let rotate = if rotation == DXGI_MODE_ROTATION_ROTATE90 {
                Some(D3D11_VIDEO_PROCESSOR_ROTATION_90)
            } else if rotation == DXGI_MODE_ROTATION_ROTATE180 {
                Some(D3D11_VIDEO_PROCESSOR_ROTATION_180)
            } else if rotation == DXGI_MODE_ROTATION_ROTATE270 {
                Some(D3D11_VIDEO_PROCESSOR_ROTATION_270)
            } else {
                None
            };
            if let Some(r) = rotate {
                video_context.VideoProcessorSetStreamRotation(&processor, 0, true, r);
            }
            if let Ok(ctx1) = video_context.cast::<ID3D11VideoContext1>() {
                ctx1.VideoProcessorSetStreamColorSpace1(&processor, 0, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
                ctx1.VideoProcessorSetOutputColorSpace1(&processor, DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709);
            } else {
                let output_space = D3D11_VIDEO_PROCESSOR_COLOR_SPACE { _bitfield: OUTPUT_COLOR_BITS };
                let input_space = D3D11_VIDEO_PROCESSOR_COLOR_SPACE { _bitfield: 0 };
                video_context.VideoProcessorSetStreamColorSpace(&processor, 0, &input_space);
                video_context.VideoProcessorSetOutputColorSpace(&processor, &output_space);
            }

            Ok(VideoConverter {
                video_context,
                processor,
                input_view,
                outputs,
                staging: None,
                device: gpu.device.clone(),
                context: gpu.context.clone(),
                next: 0,
                width: out_w,
                height: out_h,
            })
        }
    }

    fn make_output_texture(device: &ID3D11Device, w: u32, h: u32) -> Result<ID3D11Texture2D, String> {
        unsafe {
            let mut desc = D3D11_TEXTURE2D_DESC {
                Width: w,
                Height: h,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_NV12,
                SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                Usage: D3D11_USAGE_DEFAULT,
                BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_VIDEO_ENCODER.0) as u32,
                CPUAccessFlags: 0,
                MiscFlags: 0,
            };
            let mut texture = None;
            if device.CreateTexture2D(&desc, None, Some(&mut texture)).is_err() {
                desc.BindFlags = D3D11_BIND_RENDER_TARGET.0 as u32;
                device.CreateTexture2D(&desc, None, Some(&mut texture)).map_err(|e| hr("NV12 텍스처", e))?;
            }
            texture.ok_or_else(|| "NV12 텍스처 없음".to_string())
        }
    }

    /// 최신 화면을 변환한다. 인코더가 아직 쓰고 있을 수 있어 표면을 돌려가며 쓴다
    pub fn convert(&mut self) -> Result<ID3D11Texture2D, String> {
        unsafe {
            let index = self.next;
            self.next = (self.next + 1) % self.outputs.len();
            let (texture, view) = &self.outputs[index];
            let stream = D3D11_VIDEO_PROCESSOR_STREAM {
                Enable: true.into(),
                OutputIndex: 0,
                InputFrameOrField: 0,
                PastFrames: 0,
                FutureFrames: 0,
                ppPastSurfaces: std::ptr::null_mut(),
                pInputSurface: std::mem::ManuallyDrop::new(Some(self.input_view.clone())),
                ppFutureSurfaces: std::ptr::null_mut(),
                ppPastSurfacesRight: std::ptr::null_mut(),
                pInputSurfaceRight: std::mem::ManuallyDrop::new(None),
                ppFutureSurfacesRight: std::ptr::null_mut(),
            };
            let streams = [stream];
            let result = self.video_context.VideoProcessorBlt(&self.processor, view, 0, &streams);
            let [stream] = streams;
            drop(std::mem::ManuallyDrop::into_inner(stream.pInputSurface));
            result.map_err(|e| hr("VideoProcessorBlt", e))?;
            self.context.Flush();
            Ok(texture.clone())
        }
    }

    /// 변환 결과를 메모리로 읽어 빈틈없는 NV12로 복사한다
    pub fn read_nv12(&mut self, texture: &ID3D11Texture2D, out: &mut Vec<u8>) -> Result<(), String> {
        unsafe {
            if self.staging.is_none() {
                let mut desc = D3D11_TEXTURE2D_DESC::default();
                texture.GetDesc(&mut desc);
                desc.Usage = D3D11_USAGE_STAGING;
                desc.BindFlags = 0;
                desc.MiscFlags = 0;
                desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
                let mut staging = None;
                self.device.CreateTexture2D(&desc, None, Some(&mut staging)).map_err(|e| hr("NV12 읽기 텍스처", e))?;
                self.staging = staging;
            }
            let staging = self.staging.as_ref().ok_or("NV12 읽기 텍스처 없음")?;
            self.context.CopyResource(staging, texture);
            let mut map = D3D11_MAPPED_SUBRESOURCE::default();
            self.context.Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut map)).map_err(|e| hr("Map", e))?;
            let (w, h) = (self.width as usize, self.height as usize);
            let pitch = map.RowPitch as usize;
            out.resize(w * h * 3 / 2, 0);
            let base = map.pData as *const u8;
            for row in 0..h {
                std::ptr::copy_nonoverlapping(base.add(row * pitch), out.as_mut_ptr().add(row * w), w);
            }
            // UV 평면은 Y 평면 바로 뒤(높이 h행)에 있다
            for row in 0..h / 2 {
                std::ptr::copy_nonoverlapping(base.add((h + row) * pitch), out.as_mut_ptr().add(w * h + row * w), w);
            }
            self.context.Unmap(staging, 0);
            Ok(())
        }
    }
}
