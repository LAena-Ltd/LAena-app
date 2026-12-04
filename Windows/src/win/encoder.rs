//! 영상 인코더. 아래 순서로 시도해서 되는 것을 쓴다.
//! 1. GPU 인코더(Media Foundation) + D3D11 표면 직접 전달: 지연·CPU 사용량이 가장 적다
//! 2. GPU 인코더 + 메모리 복사
//! 3. Windows 내장 소프트웨어 H.264 인코더
//! 4. 프로그램에 포함된 OpenH264 (미디어 기능이 없는 Windows에서도 동작)
//! 어떤 PC에서 어떤 드라이버가 실패할지 미리 알 수 없으므로, 첫 프레임이 안 나오면 다음 단계로 자동 전환한다.

use super::mf;
use crate::protocol::VideoCodec;
use std::collections::VecDeque;
use std::mem::ManuallyDrop;
use std::time::{Duration, Instant};
use windows::core::{Interface, GUID, PWSTR};
use windows::Win32::Foundation::VARIANT_TRUE;
use windows::Win32::Graphics::Direct3D11::{ID3D11Device, ID3D11Texture2D};
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::System::Variant::{VARIANT, VT_BOOL, VT_UI4};

const E_NEED_MORE_INPUT: i32 = MF_E_TRANSFORM_NEED_MORE_INPUT.0;
const E_STREAM_CHANGE: i32 = MF_E_TRANSFORM_STREAM_CHANGE.0;
const E_NO_EVENTS: i32 = MF_E_NO_EVENTS_AVAILABLE.0;
const E_NOT_ACCEPTING: i32 = MF_E_NOTACCEPTING.0;
/// 나오지 않는 입력은 인코더가 버린 것으로 보고 흐름 제어에서 뺀다 (화면이 멈췄을 때 창이 줄어들지 않게)
const PENDING_EXPIRE: Duration = Duration::from_millis(1000);

pub trait Encoder {
    fn name(&self) -> String;
    fn codec(&self) -> VideoCodec;
    fn wants_texture(&self) -> bool;
    fn submit_texture(&mut self, texture: &ID3D11Texture2D, force_key: bool, ts_100ns: i64) -> Result<(), String>;
    /// nv12: 빈틈없이 붙은 Y 평면 + UV 평면
    fn submit_nv12(&mut self, nv12: &[u8], force_key: bool, ts_100ns: i64) -> Result<(), String>;
    /// 완성된 Annex-B 묶음을 꺼낸다
    fn drain(&mut self, out: &mut Vec<Vec<u8>>) -> Result<(), String>;
    fn pending(&self) -> u32;
    fn set_bitrate(&mut self, bps: u32);
    /// 스트림 밖에 있는 SPS/PPS (Annex-B)
    fn header(&self) -> Option<Vec<u8>>;
}

fn variant_u32(v: u32) -> VARIANT {
    let mut var = VARIANT::default();
    unsafe {
        let inner = &mut *var.Anonymous.Anonymous;
        inner.vt = VT_UI4;
        inner.Anonymous.ulVal = v;
    }
    var
}

fn variant_bool(v: bool) -> VARIANT {
    let mut var = VARIANT::default();
    unsafe {
        let inner = &mut *var.Anonymous.Anonymous;
        inner.vt = VT_BOOL;
        inner.Anonymous.boolVal = if v { VARIANT_TRUE } else { windows::Win32::Foundation::VARIANT_FALSE };
    }
    var
}

fn subtype(codec: VideoCodec) -> GUID {
    match codec {
        VideoCodec::H264 => MFVideoFormat_H264,
        VideoCodec::Hevc => MFVideoFormat_HEVC,
    }
}

fn pack(hi: u32, lo: u32) -> u64 {
    ((hi as u64) << 32) | lo as u64
}

fn err(what: &str, e: windows::core::Error) -> String {
    format!("{what}: {e}")
}

pub fn friendly_name(activate: &IMFActivate) -> String {
    unsafe {
        let mut p = PWSTR::null();
        let mut len = 0u32;
        if activate.GetAllocatedString(&MFT_FRIENDLY_NAME_Attribute, &mut p, &mut len).is_ok() && !p.is_null() {
            let name = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as *const _));
            return name;
        }
        "알 수 없는 인코더".to_string()
    }
}

/// 어댑터 제조사와 맞는 인코더인지. 노트북처럼 GPU가 둘이면 화면을 그리는 쪽 인코더만 표면을 직접 받을 수 있다
pub fn matches_vendor(activate: &IMFActivate, vendor_id: u32) -> bool {
    unsafe {
        let mut p = PWSTR::null();
        let mut len = 0u32;
        if activate.GetAllocatedString(&MFT_ENUM_HARDWARE_VENDOR_ID_Attribute, &mut p, &mut len).is_ok() && !p.is_null() {
            let text = p.to_string().unwrap_or_default().to_uppercase();
            CoTaskMemFree(Some(p.0 as *const _));
            return text.contains(&format!("{vendor_id:04X}"));
        }
        false
    }
}

pub struct MfEncoder {
    activate: IMFActivate,
    transform: IMFTransform,
    events: Option<IMFMediaEventGenerator>,
    codec_api: Option<ICodecAPI>,
    _manager: Option<IMFDXGIDeviceManager>,
    uses_texture: bool,
    codec: VideoCodec,
    width: u32,
    height: u32,
    frame_duration: i64,
    name: String,
    input_credits: u32,
    queued_input: Option<IMFSample>,
    in_flight: VecDeque<(i64, Instant)>,
    /// 인코더가 출력 샘플을 스스로 만들지 않을 때 돌려 쓰는 샘플
    output_sample: Option<(IMFSample, IMFMediaBuffer)>,
    /// 입력 전에 먼저 꺼내 둔 출력
    stash: Vec<Vec<u8>>,
}

impl MfEncoder {
    pub fn new(
        activate: IMFActivate,
        codec: VideoCodec,
        width: u32,
        height: u32,
        fps: u32,
        bitrate: u32,
        device: Option<&ID3D11Device>,
    ) -> Result<MfEncoder, String> {
        let result = Self::create(activate.clone(), codec, width, height, fps, bitrate, device);
        if result.is_err() {
            // 다음 시도에서 같은 인코더를 깨끗한 상태로 다시 만들 수 있게 한다
            unsafe {
                let _ = activate.ShutdownObject();
            }
        }
        result
    }

    fn create(
        activate: IMFActivate,
        codec: VideoCodec,
        width: u32,
        height: u32,
        fps: u32,
        bitrate: u32,
        device: Option<&ID3D11Device>,
    ) -> Result<MfEncoder, String> {
        let api = mf::api().ok_or("Media Foundation 없음")?;
        let name = friendly_name(&activate);
        unsafe {
            let transform: IMFTransform = activate.ActivateObject().map_err(|e| err("ActivateObject", e))?;
            let attributes = transform.GetAttributes().ok();
            let is_async = attributes.as_ref().and_then(|a| a.GetUINT32(&MF_TRANSFORM_ASYNC).ok()).unwrap_or(0) != 0;
            if let Some(a) = &attributes {
                if is_async {
                    a.SetUINT32(&MF_TRANSFORM_ASYNC_UNLOCK, 1).map_err(|e| err("비동기 잠금 해제", e))?;
                }
                let _ = a.SetUINT32(&MF_LOW_LATENCY, 1);
            }

            let mut manager = None;
            if let Some(device) = device {
                let aware = attributes.as_ref().and_then(|a| a.GetUINT32(&MF_SA_D3D11_AWARE).ok()).unwrap_or(0) != 0;
                if !aware {
                    return Err("D3D11 표면을 받지 못하는 인코더".into());
                }
                let (token, m) = api.device_manager().map_err(|e| err("장치 관리자", e))?;
                m.ResetDevice(device, token).map_err(|e| err("ResetDevice", e))?;
                transform
                    .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, m.as_raw() as usize)
                    .map_err(|e| err("D3D 관리자 설정", e))?;
                manager = Some(m);
            }

            let codec_api: Option<ICodecAPI> = transform.cast().ok();
            // 일부 드라이버는 형식을 정하기 전에만 이 값들을 받는다
            Self::apply_settings(codec_api.as_ref(), bitrate);

            let output = api.media_type().map_err(|e| err("출력 형식", e))?;
            output.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video).map_err(|e| err("출력 형식", e))?;
            output.SetGUID(&MF_MT_SUBTYPE, &subtype(codec)).map_err(|e| err("출력 형식", e))?;
            output.SetUINT32(&MF_MT_AVG_BITRATE, bitrate).map_err(|e| err("출력 형식", e))?;
            output.SetUINT64(&MF_MT_FRAME_SIZE, pack(width, height)).map_err(|e| err("출력 형식", e))?;
            output.SetUINT64(&MF_MT_FRAME_RATE, pack(fps, 1)).map_err(|e| err("출력 형식", e))?;
            output.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pack(1, 1)).map_err(|e| err("출력 형식", e))?;
            output.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32).map_err(|e| err("출력 형식", e))?;
            if codec == VideoCodec::H264 {
                let _ = output.SetUINT32(&MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_High.0 as u32);
            }
            // iPad가 색을 정확히 해석하도록 BT.709 제한 범위임을 스트림에 표시
            let _ = output.SetUINT32(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709.0 as u32);
            let _ = output.SetUINT32(&MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709.0 as u32);
            let _ = output.SetUINT32(&MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709.0 as u32);
            let _ = output.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235.0 as u32);
            transform.SetOutputType(0, &output, 0).map_err(|e| err("SetOutputType", e))?;

            let input = Self::find_nv12_input(api, &transform).map_err(|e| err("입력 형식", e))?;
            input.SetUINT64(&MF_MT_FRAME_SIZE, pack(width, height)).map_err(|e| err("입력 형식", e))?;
            input.SetUINT64(&MF_MT_FRAME_RATE, pack(fps, 1)).map_err(|e| err("입력 형식", e))?;
            input.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pack(1, 1)).map_err(|e| err("입력 형식", e))?;
            input.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32).map_err(|e| err("입력 형식", e))?;
            let _ = input.SetUINT32(&MF_MT_DEFAULT_STRIDE, width);
            let _ = input.SetUINT32(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709.0 as u32);
            let _ = input.SetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235.0 as u32);
            transform.SetInputType(0, &input, 0).map_err(|e| err("SetInputType", e))?;

            Self::apply_settings(codec_api.as_ref(), bitrate);

            transform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0).ok();
            transform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0).map_err(|e| err("BEGIN_STREAMING", e))?;
            transform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0).map_err(|e| err("START_OF_STREAM", e))?;

            let events: Option<IMFMediaEventGenerator> =
                if is_async { Some(transform.cast().map_err(|e| err("이벤트", e))?) } else { None };

            crate::logln!("인코더 준비: {name} {}x{} {fps}fps async={is_async} d3d={}", width, height, device.is_some());
            Ok(MfEncoder {
                activate,
                transform,
                events,
                codec_api,
                _manager: manager,
                uses_texture: device.is_some(),
                codec,
                width,
                height,
                frame_duration: 10_000_000 / fps.max(1) as i64,
                name,
                input_credits: 0,
                queued_input: None,
                in_flight: VecDeque::new(),
                output_sample: None,
                stash: Vec::new(),
            })
        }
    }

    unsafe fn find_nv12_input(api: &mf::MfApi, transform: &IMFTransform) -> windows::core::Result<IMFMediaType> {
        unsafe {
            let mut i = 0;
            while let Ok(t) = transform.GetInputAvailableType(0, i) {
                if t.GetGUID(&MF_MT_SUBTYPE).is_ok_and(|g| g == MFVideoFormat_NV12) {
                    return Ok(t);
                }
                i += 1;
            }
            let t = api.media_type()?;
            t.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
            t.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_NV12)?;
            Ok(t)
        }
    }

    /// 지연을 최소로. 드라이버마다 지원하는 값이 달라 실패는 무시한다
    fn apply_settings(api: Option<&ICodecAPI>, bitrate: u32) {
        let Some(api) = api else { return };
        unsafe {
            let _ = api.SetValue(&CODECAPI_AVLowLatencyMode, &variant_bool(true));
            if api
                .SetValue(&CODECAPI_AVEncCommonRateControlMode, &variant_u32(eAVEncCommonRateControlMode_LowDelayVBR.0 as u32))
                .is_err()
            {
                let _ = api.SetValue(&CODECAPI_AVEncCommonRateControlMode, &variant_u32(eAVEncCommonRateControlMode_CBR.0 as u32));
            }
            let _ = api.SetValue(&CODECAPI_AVEncCommonMeanBitRate, &variant_u32(bitrate));
            let _ = api.SetValue(&CODECAPI_AVEncMPVDefaultBPictureCount, &variant_u32(0));
            // TCP라 패킷 손실이 없으므로 키프레임은 요청 시에만 필요 (1분에 한 번은 복구용)
            let _ = api.SetValue(&CODECAPI_AVEncMPVGOPSize, &variant_u32(3600));
            let _ = api.SetValue(&CODECAPI_AVEncCommonQualityVsSpeed, &variant_u32(30));
        }
    }

    fn feed(&mut self, sample: &IMFSample) -> Result<(), String> {
        unsafe { self.transform.ProcessInput(0, sample, 0).map_err(|e| err("ProcessInput", e)) }
    }

    fn submit(&mut self, sample: IMFSample, force_key: bool, ts: i64) -> Result<(), String> {
        unsafe {
            sample.SetSampleTime(ts).map_err(|e| err("SetSampleTime", e))?;
            sample.SetSampleDuration(self.frame_duration).map_err(|e| err("SetSampleDuration", e))?;
            if force_key {
                if let Some(api) = &self.codec_api {
                    let _ = api.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &variant_u32(1));
                }
            }
        }
        if self.events.is_some() {
            if self.input_credits > 0 {
                self.input_credits -= 1;
                self.feed(&sample)?;
            } else {
                // 인코더가 아직 받을 준비가 안 됨. 더 새로운 화면이 오면 이것은 버린다
                if self.queued_input.replace(sample).is_some() {
                    self.in_flight.pop_back();
                }
            }
        } else {
            let first = unsafe { self.transform.ProcessInput(0, &sample, 0) };
            if let Err(e) = first {
                if e.code().0 != E_NOT_ACCEPTING {
                    return Err(err("ProcessInput", e));
                }
                // 출력이 밀려 있으면 먼저 꺼내고 다시 넣는다
                let mut stash = std::mem::take(&mut self.stash);
                let drained = loop {
                    match self.process_output(&mut stash) {
                        Ok(true) => continue,
                        Ok(false) => break Ok(()),
                        Err(e) => break Err(e),
                    }
                };
                self.stash = stash;
                drained?;
                self.feed(&sample)?;
            }
        }
        self.in_flight.push_back((ts, Instant::now()));
        Ok(())
    }

    /// 출력 하나를 꺼낸다. false면 더 나올 것이 없음
    fn process_output(&mut self, out: &mut Vec<Vec<u8>>) -> Result<bool, String> {
        unsafe {
            let info = self.transform.GetOutputStreamInfo(0).map_err(|e| err("GetOutputStreamInfo", e))?;
            let provides = info.dwFlags
                & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 as u32 | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0 as u32)
                != 0;
            let mut sample = None;
            if !provides {
                if self.output_sample.is_none() {
                    let api = mf::api().ok_or("Media Foundation 없음")?;
                    let size = info.cbSize.max(self.width * self.height * 2);
                    let s = api.sample().map_err(|e| err("MFCreateSample", e))?;
                    let b = api.memory_buffer(size).map_err(|e| err("출력 버퍼", e))?;
                    s.AddBuffer(&b).map_err(|e| err("AddBuffer", e))?;
                    self.output_sample = Some((s, b));
                }
                if let Some((s, b)) = &self.output_sample {
                    let _ = b.SetCurrentLength(0);
                    sample = Some(s.clone());
                }
            }
            let mut buffers = [MFT_OUTPUT_DATA_BUFFER {
                dwStreamID: 0,
                pSample: ManuallyDrop::new(sample),
                dwStatus: 0,
                pEvents: ManuallyDrop::new(None),
            }];
            let mut status = 0u32;
            let result = self.transform.ProcessOutput(0, &mut buffers, &mut status);
            let [buffer] = buffers;
            let sample = ManuallyDrop::into_inner(buffer.pSample);
            drop(ManuallyDrop::into_inner(buffer.pEvents));
            if let Err(e) = result {
                let code = e.code().0;
                if code == E_NEED_MORE_INPUT {
                    return Ok(false);
                }
                if code == E_STREAM_CHANGE {
                    // 인코더가 형식을 다시 정하자고 요청 (첫 프레임에서 흔함)
                    let t = self.transform.GetOutputAvailableType(0, 0).map_err(|e| err("형식 재협상", e))?;
                    self.transform.SetOutputType(0, &t, 0).map_err(|e| err("형식 재협상", e))?;
                    return Ok(true);
                }
                return Err(err("ProcessOutput", e));
            }
            let Some(sample) = sample else { return Ok(true) };
            let time = sample.GetSampleTime().ok();
            let contiguous = sample.ConvertToContiguousBuffer().map_err(|e| err("출력 버퍼", e))?;
            let mut data = std::ptr::null_mut();
            let mut len = 0u32;
            contiguous.Lock(&mut data, None, Some(&mut len)).map_err(|e| err("Lock", e))?;
            if !data.is_null() && len > 0 {
                out.push(std::slice::from_raw_parts(data, len as usize).to_vec());
            }
            let _ = contiguous.Unlock();
            match time {
                // 인코더가 프레임을 버렸어도 이 시각 이전 입력은 끝난 것
                Some(t) => {
                    while self.in_flight.front().is_some_and(|f| f.0 <= t) {
                        self.in_flight.pop_front();
                    }
                }
                None => {
                    self.in_flight.pop_front();
                }
            }
            Ok(true)
        }
    }
}

impl Encoder for MfEncoder {
    fn name(&self) -> String {
        self.name.clone()
    }

    fn codec(&self) -> VideoCodec {
        self.codec
    }

    fn wants_texture(&self) -> bool {
        self.uses_texture
    }

    fn submit_texture(&mut self, texture: &ID3D11Texture2D, force_key: bool, ts: i64) -> Result<(), String> {
        let api = mf::api().ok_or("Media Foundation 없음")?;
        unsafe {
            let buffer = api.surface_buffer(texture).map_err(|e| err("표면 버퍼", e))?;
            if let Ok(b2) = buffer.cast::<IMF2DBuffer>() {
                if let Ok(len) = b2.GetContiguousLength() {
                    let _ = buffer.SetCurrentLength(len);
                }
            }
            let sample = api.sample().map_err(|e| err("MFCreateSample", e))?;
            sample.AddBuffer(&buffer).map_err(|e| err("AddBuffer", e))?;
            self.submit(sample, force_key, ts)
        }
    }

    fn submit_nv12(&mut self, nv12: &[u8], force_key: bool, ts: i64) -> Result<(), String> {
        let api = mf::api().ok_or("Media Foundation 없음")?;
        unsafe {
            let buffer = api.memory_buffer(nv12.len() as u32).map_err(|e| err("입력 버퍼", e))?;
            let mut p = std::ptr::null_mut();
            buffer.Lock(&mut p, None, None).map_err(|e| err("Lock", e))?;
            std::ptr::copy_nonoverlapping(nv12.as_ptr(), p, nv12.len());
            let _ = buffer.Unlock();
            buffer.SetCurrentLength(nv12.len() as u32).map_err(|e| err("SetCurrentLength", e))?;
            let sample = api.sample().map_err(|e| err("MFCreateSample", e))?;
            sample.AddBuffer(&buffer).map_err(|e| err("AddBuffer", e))?;
            self.submit(sample, force_key, ts)
        }
    }

    fn drain(&mut self, out: &mut Vec<Vec<u8>>) -> Result<(), String> {
        out.append(&mut self.stash);
        if let Some(events) = self.events.clone() {
            loop {
                let event = match unsafe { events.GetEvent(MF_EVENT_FLAG_NO_WAIT) } {
                    Ok(e) => e,
                    Err(e) if e.code().0 == E_NO_EVENTS => break,
                    Err(e) => return Err(err("GetEvent", e)),
                };
                let kind = unsafe { event.GetType() }.map_err(|e| err("이벤트 종류", e))?;
                if kind == METransformNeedInput.0 as u32 {
                    if let Some(sample) = self.queued_input.take() {
                        self.feed(&sample)?;
                    } else {
                        self.input_credits += 1;
                    }
                } else if kind == METransformHaveOutput.0 as u32 {
                    self.process_output(out)?;
                } else if kind == MEError.0 as u32 {
                    let status = unsafe { event.GetStatus() }.map(|h| h.0).unwrap_or(0);
                    return Err(format!("인코더 오류 0x{status:08x}"));
                }
            }
        } else if !self.in_flight.is_empty() {
            while self.process_output(out)? {}
        }
        let now = Instant::now();
        while self.in_flight.front().is_some_and(|f| now.duration_since(f.1) > PENDING_EXPIRE) {
            self.in_flight.pop_front();
        }
        Ok(())
    }

    fn pending(&self) -> u32 {
        self.in_flight.len() as u32
    }

    fn set_bitrate(&mut self, bps: u32) {
        if let Some(api) = &self.codec_api {
            unsafe {
                let _ = api.SetValue(&CODECAPI_AVEncCommonMeanBitRate, &variant_u32(bps));
            }
        }
    }

    fn header(&self) -> Option<Vec<u8>> {
        unsafe {
            let t = self.transform.GetOutputCurrentType(0).ok()?;
            let size = t.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER).ok()?;
            let mut buf = vec![0u8; size as usize];
            t.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut buf, None).ok()?;
            Some(buf)
        }
    }
}

impl Drop for MfEncoder {
    fn drop(&mut self) {
        unsafe {
            let _ = self.transform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
            let _ = self.transform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
            let _ = self.activate.ShutdownObject();
        }
    }
}

// ── OpenH264 ─────────────────────────────────────────

use openh264::encoder::{BitRate, Encoder as H264, EncoderConfig, FrameRate, IntraFramePeriod, RateControlMode, UsageType, VuiConfig};
use openh264::formats::YUVSource;
use openh264::OpenH264API;

struct I420 {
    w: usize,
    h: usize,
    y: Vec<u8>,
    u: Vec<u8>,
    v: Vec<u8>,
}

impl YUVSource for I420 {
    fn dimensions(&self) -> (usize, usize) {
        (self.w, self.h)
    }
    fn strides(&self) -> (usize, usize, usize) {
        (self.w, self.w / 2, self.w / 2)
    }
    fn y(&self) -> &[u8] {
        &self.y
    }
    fn u(&self) -> &[u8] {
        &self.u
    }
    fn v(&self) -> &[u8] {
        &self.v
    }
}

pub struct SoftwareEncoder {
    encoder: H264,
    frame: I420,
    fps: u32,
    ready: Vec<Vec<u8>>,
    wanted_bitrate: Option<u32>,
}

impl SoftwareEncoder {
    fn make(fps: u32, bitrate: u32) -> Result<H264, String> {
        let config = EncoderConfig::new()
            .bitrate(BitRate::from_bps(bitrate))
            .max_frame_rate(FrameRate::from_hz(fps as f32))
            .rate_control_mode(RateControlMode::Bitrate)
            .usage_type(UsageType::ScreenContentRealTime)
            .skip_frames(false)
            .intra_frame_period(IntraFramePeriod::from_num_frames(3600))
            .vui(VuiConfig::bt709());
        H264::with_api_config(OpenH264API::from_source(), config).map_err(|e| format!("OpenH264: {e}"))
    }

    pub fn new(width: u32, height: u32, fps: u32, bitrate: u32) -> Result<SoftwareEncoder, String> {
        let (w, h) = (width as usize, height as usize);
        crate::logln!("인코더 준비: OpenH264 {width}x{height} {fps}fps");
        Ok(SoftwareEncoder {
            encoder: Self::make(fps, bitrate)?,
            frame: I420 { w, h, y: vec![0; w * h], u: vec![128; w * h / 4], v: vec![128; w * h / 4] },
            fps,
            ready: Vec::new(),
            wanted_bitrate: None,
        })
    }
}

impl Encoder for SoftwareEncoder {
    fn name(&self) -> String {
        "OpenH264 (소프트웨어)".into()
    }

    fn codec(&self) -> VideoCodec {
        VideoCodec::H264
    }

    fn wants_texture(&self) -> bool {
        false
    }

    fn submit_texture(&mut self, _texture: &ID3D11Texture2D, _force_key: bool, _ts: i64) -> Result<(), String> {
        Err("소프트웨어 인코더는 표면을 받지 않습니다".into())
    }

    fn submit_nv12(&mut self, nv12: &[u8], force_key: bool, _ts: i64) -> Result<(), String> {
        let (w, h) = (self.frame.w, self.frame.h);
        if nv12.len() < w * h * 3 / 2 {
            return Err("NV12 크기가 맞지 않습니다".into());
        }
        self.frame.y.copy_from_slice(&nv12[..w * h]);
        let uv = &nv12[w * h..w * h * 3 / 2];
        for (i, pair) in uv.chunks_exact(2).enumerate() {
            self.frame.u[i] = pair[0];
            self.frame.v[i] = pair[1];
        }
        let mut force = force_key;
        if let Some(b) = self.wanted_bitrate.take() {
            // 실행 중 비트레이트 변경이 없어 다시 만든다 (다음 프레임은 키프레임)
            self.encoder = Self::make(self.fps, b)?;
            force = true;
        }
        if force {
            self.encoder.force_intra_frame();
        }
        let stream = self.encoder.encode(&self.frame).map_err(|e| format!("OpenH264: {e}"))?;
        let data = stream.to_vec();
        if !data.is_empty() {
            self.ready.push(data);
        }
        Ok(())
    }

    fn drain(&mut self, out: &mut Vec<Vec<u8>>) -> Result<(), String> {
        out.append(&mut self.ready);
        Ok(())
    }

    fn pending(&self) -> u32 {
        self.ready.len() as u32
    }

    fn set_bitrate(&mut self, bps: u32) {
        self.wanted_bitrate = Some(bps);
    }

    fn header(&self) -> Option<Vec<u8>> {
        None
    }
}
