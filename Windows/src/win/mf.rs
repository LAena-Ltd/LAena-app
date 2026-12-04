//! Media Foundation 함수를 실행 중에 불러온다.
//! 미디어 기능이 빠진 Windows N 에디션에는 mfplat.dll이 없다. 일반 링크를 쓰면 프로그램이 아예 켜지지 않으므로
//! 필요할 때 불러오고, 없으면 내장 소프트웨어 인코더(OpenH264)로 넘어간다.

use std::ffi::c_void;
use std::sync::OnceLock;
use windows::core::{s, w, Interface, GUID, HRESULT};
use windows::Win32::Graphics::Direct3D11::ID3D11Texture2D;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};

type StartupFn = unsafe extern "system" fn(u32, u32) -> HRESULT;
type EnumExFn = unsafe extern "system" fn(
    GUID,
    u32,
    *const MFT_REGISTER_TYPE_INFO,
    *const MFT_REGISTER_TYPE_INFO,
    *mut *mut *mut c_void,
    *mut u32,
) -> HRESULT;
type CreateOutFn = unsafe extern "system" fn(*mut *mut c_void) -> HRESULT;
type CreateMemoryBufferFn = unsafe extern "system" fn(u32, *mut *mut c_void) -> HRESULT;
type CreateSurfaceBufferFn =
    unsafe extern "system" fn(*const GUID, *mut c_void, u32, i32, *mut *mut c_void) -> HRESULT;
type CreateManagerFn = unsafe extern "system" fn(*mut u32, *mut *mut c_void) -> HRESULT;

pub struct MfApi {
    enum_ex: EnumExFn,
    create_media_type: CreateOutFn,
    create_sample: CreateOutFn,
    create_memory_buffer: CreateMemoryBufferFn,
    create_surface_buffer: CreateSurfaceBufferFn,
    create_manager: CreateManagerFn,
}

static API: OnceLock<Option<MfApi>> = OnceLock::new();

fn load() -> Option<MfApi> {
    unsafe {
        let module = LoadLibraryW(w!("mfplat.dll")).ok()?;
        let startup: StartupFn = std::mem::transmute(GetProcAddress(module, s!("MFStartup"))?);
        let api = MfApi {
            enum_ex: std::mem::transmute(GetProcAddress(module, s!("MFTEnumEx"))?),
            create_media_type: std::mem::transmute(GetProcAddress(module, s!("MFCreateMediaType"))?),
            create_sample: std::mem::transmute(GetProcAddress(module, s!("MFCreateSample"))?),
            create_memory_buffer: std::mem::transmute(GetProcAddress(module, s!("MFCreateMemoryBuffer"))?),
            create_surface_buffer: std::mem::transmute(GetProcAddress(module, s!("MFCreateDXGISurfaceBuffer"))?),
            create_manager: std::mem::transmute(GetProcAddress(module, s!("MFCreateDXGIDeviceManager"))?),
        };
        startup(MF_VERSION, MFSTARTUP_FULL).ok().ok()?;
        Some(api)
    }
}

pub fn api() -> Option<&'static MfApi> {
    let api = API.get_or_init(|| {
        let loaded = load();
        if loaded.is_none() {
            crate::logln!("Media Foundation을 쓸 수 없습니다 (Windows N 에디션일 수 있음)");
        }
        loaded
    });
    api.as_ref()
}

impl MfApi {
    pub fn enumerate(&self, flags: MFT_ENUM_FLAG, subtype: GUID) -> Vec<IMFActivate> {
        unsafe {
            let input = MFT_REGISTER_TYPE_INFO { guidMajorType: MFMediaType_Video, guidSubtype: MFVideoFormat_NV12 };
            let output = MFT_REGISTER_TYPE_INFO { guidMajorType: MFMediaType_Video, guidSubtype: subtype };
            let mut array: *mut *mut c_void = std::ptr::null_mut();
            let mut count = 0u32;
            let hr = (self.enum_ex)(MFT_CATEGORY_VIDEO_ENCODER, flags.0 as u32, &input, &output, &mut array, &mut count);
            if hr.is_err() || array.is_null() {
                return Vec::new();
            }
            let mut out = Vec::with_capacity(count as usize);
            for i in 0..count as usize {
                out.push(IMFActivate::from_raw(*array.add(i)));
            }
            CoTaskMemFree(Some(array as *const _));
            out
        }
    }

    pub fn media_type(&self) -> windows::core::Result<IMFMediaType> {
        unsafe {
            let mut p = std::ptr::null_mut();
            (self.create_media_type)(&mut p).ok()?;
            Ok(IMFMediaType::from_raw(p))
        }
    }

    pub fn sample(&self) -> windows::core::Result<IMFSample> {
        unsafe {
            let mut p = std::ptr::null_mut();
            (self.create_sample)(&mut p).ok()?;
            Ok(IMFSample::from_raw(p))
        }
    }

    pub fn memory_buffer(&self, size: u32) -> windows::core::Result<IMFMediaBuffer> {
        unsafe {
            let mut p = std::ptr::null_mut();
            (self.create_memory_buffer)(size, &mut p).ok()?;
            Ok(IMFMediaBuffer::from_raw(p))
        }
    }

    pub fn surface_buffer(&self, texture: &ID3D11Texture2D) -> windows::core::Result<IMFMediaBuffer> {
        unsafe {
            let mut p = std::ptr::null_mut();
            (self.create_surface_buffer)(&ID3D11Texture2D::IID, texture.as_raw(), 0, 0, &mut p).ok()?;
            Ok(IMFMediaBuffer::from_raw(p))
        }
    }

    pub fn device_manager(&self) -> windows::core::Result<(u32, IMFDXGIDeviceManager)> {
        unsafe {
            let mut token = 0u32;
            let mut p = std::ptr::null_mut();
            (self.create_manager)(&mut token, &mut p).ok()?;
            Ok((token, IMFDXGIDeviceManager::from_raw(p)))
        }
    }
}
