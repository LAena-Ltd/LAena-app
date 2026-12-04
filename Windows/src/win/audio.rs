//! WASAPI 루프백으로 시스템 소리를 캡처한다 (Windows에는 추가 권한이 필요 없다).
//! 압축하지 않으므로 인코딩 지연이 0 (스테레오 약 1.5Mbps).

use crate::audiofmt::{self, SampleFormat};
use crate::backend::AudioSink;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use windows::core::GUID;
use windows::Win32::Media::Audio::*;
use windows::Win32::Media::KernelStreaming::{KSDATAFORMAT_SUBTYPE_PCM, WAVE_FORMAT_EXTENSIBLE};
use windows::Win32::Media::Multimedia::{KSDATAFORMAT_SUBTYPE_IEEE_FLOAT, WAVE_FORMAT_IEEE_FLOAT};
use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED};

const WAVE_FORMAT_PCM_TAG: u16 = 1;
/// 내부 버퍼 길이 (100ns 단위) = 20ms
const BUFFER_100NS: i64 = 200_000;

pub fn run(stop: Arc<AtomicBool>, enabled: Arc<AtomicBool>, mut sink: AudioSink) {
    unsafe {
        let com = CoInitializeEx(None, COINIT_MULTITHREADED);
        let mut reported = false;
        while !stop.load(Ordering::Relaxed) {
            if let Err(e) = capture_once(&stop, &enabled, &mut sink) {
                if !reported {
                    crate::logln!("소리 캡처를 쓸 수 없습니다: {e}");
                    reported = true;
                }
                // 장치가 바뀌었거나 아직 없음 → 잠시 뒤 다시 시도
                for _ in 0..20 {
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(100));
                }
            } else {
                reported = false;
            }
        }
        if com.is_ok() {
            CoUninitialize();
        }
    }
}

struct Format {
    sample: SampleFormat,
    rate: u32,
    channels: usize,
    block_align: usize,
}

unsafe fn parse_format(f: *const WAVEFORMATEX) -> Option<Format> {
    unsafe {
        let wf = f.read_unaligned();
        let bits = wf.wBitsPerSample;
        let tag = wf.wFormatTag;
        let (is_float, is_pcm) = if tag == WAVE_FORMAT_EXTENSIBLE as u16 {
            let ext = (f as *const WAVEFORMATEXTENSIBLE).read_unaligned();
            let sub: GUID = ext.SubFormat;
            (sub == KSDATAFORMAT_SUBTYPE_IEEE_FLOAT, sub == KSDATAFORMAT_SUBTYPE_PCM)
        } else {
            (tag == WAVE_FORMAT_IEEE_FLOAT as u16, tag == WAVE_FORMAT_PCM_TAG)
        };
        let sample = match (is_float, is_pcm, bits) {
            (true, _, 32) => SampleFormat::F32,
            (_, true, 16) => SampleFormat::I16,
            (_, true, 24) => SampleFormat::I24,
            (_, true, 32) => SampleFormat::I32,
            _ => return None,
        };
        Some(Format {
            sample,
            rate: wf.nSamplesPerSec,
            channels: wf.nChannels as usize,
            block_align: wf.nBlockAlign as usize,
        })
    }
}

unsafe fn capture_once(stop: &AtomicBool, enabled: &AtomicBool, sink: &mut AudioSink) -> Result<(), String> {
    unsafe {
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).map_err(|e| format!("장치 목록: {e}"))?;
        let device = enumerator.GetDefaultAudioEndpoint(eRender, eConsole).map_err(|e| format!("기본 출력 장치: {e}"))?;
        let client: IAudioClient = device.Activate(CLSCTX_ALL, None).map_err(|e| format!("Activate: {e}"))?;
        let mix = client.GetMixFormat().map_err(|e| format!("형식: {e}"))?;
        let format = parse_format(mix);
        let init = client.Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, BUFFER_100NS, 0, mix, None);
        CoTaskMemFree(Some(mix as *const _));
        init.map_err(|e| format!("Initialize: {e}"))?;
        let format = format.ok_or("지원하지 않는 소리 형식")?;
        let capture: IAudioCaptureClient = client.GetService().map_err(|e| format!("GetService: {e}"))?;
        client.Start().map_err(|e| format!("Start: {e}"))?;
        crate::logln!("소리 캡처 시작 {}Hz {}ch {:?}", format.rate, format.channels, format.sample);

        let mut out = Vec::new();
        let result = loop {
            if stop.load(Ordering::Relaxed) {
                break Ok(());
            }
            let mut next = match capture.GetNextPacketSize() {
                Ok(n) => n,
                Err(e) => break Err(format!("장치 변경: {e}")),
            };
            if next == 0 {
                std::thread::sleep(Duration::from_millis(5));
                continue;
            }
            while next > 0 {
                let mut data: *mut u8 = std::ptr::null_mut();
                let mut frames = 0u32;
                let mut flags = 0u32;
                if let Err(e) = capture.GetBuffer(&mut data, &mut frames, &mut flags, None, None) {
                    return Err(format!("GetBuffer: {e}"));
                }
                let silent = flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0;
                if !silent && enabled.load(Ordering::Relaxed) && !data.is_null() && frames > 0 {
                    let bytes = frames as usize * format.block_align;
                    let slice = std::slice::from_raw_parts(data, bytes);
                    let ch = audiofmt::to_i16_interleaved(slice, frames as usize, format.channels, format.sample, format.block_align, &mut out);
                    if ch > 0 {
                        sink(format.rate, ch, &out);
                    }
                }
                let _ = capture.ReleaseBuffer(frames);
                next = capture.GetNextPacketSize().unwrap_or(0);
            }
        };
        let _ = client.Stop();
        result
    }
}
