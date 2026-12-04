//! 시스템 소리 형식을 iPad가 받는 16비트 인터리브드 PCM으로 바꾼다 (채널이 많으면 앞의 둘만).

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum SampleFormat {
    F32,
    I16,
    I24,
    I32,
}

impl SampleFormat {
    pub fn bytes(self) -> usize {
        match self {
            SampleFormat::F32 | SampleFormat::I32 => 4,
            SampleFormat::I16 => 2,
            SampleFormat::I24 => 3,
        }
    }
}

/// 잘못된 인자면 빈 결과. out은 재사용 버퍼
pub fn to_i16_interleaved(data: &[u8], frames: usize, channels: usize, fmt: SampleFormat, block_align: usize, out: &mut Vec<u8>) -> u8 {
    out.clear();
    if channels == 0 || frames == 0 {
        return 0;
    }
    let bytes = fmt.bytes();
    let stride = block_align.max(channels * bytes);
    if data.len() < frames * stride {
        return 0;
    }
    let out_channels = channels.min(2);
    out.reserve(frames * out_channels * 2);
    for frame in data.chunks_exact(stride).take(frames) {
        for ch in 0..out_channels {
            let s = &frame[ch * bytes..(ch + 1) * bytes];
            let v: i16 = match fmt {
                SampleFormat::F32 => {
                    let f = f32::from_le_bytes([s[0], s[1], s[2], s[3]]);
                    let f = if f.is_finite() { f.clamp(-1.0, 1.0) } else { 0.0 };
                    (f * 32767.0) as i16
                }
                SampleFormat::I16 => i16::from_le_bytes([s[0], s[1]]),
                SampleFormat::I24 => i16::from_le_bytes([s[1], s[2]]),
                SampleFormat::I32 => i16::from_le_bytes([s[2], s[3]]),
            };
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    out_channels as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn float_stereo_is_scaled_and_clamped() {
        let mut d = vec![];
        for v in [1.0f32, -1.0, 2.0, f32::NAN] {
            d.extend_from_slice(&v.to_le_bytes());
        }
        let mut out = vec![];
        assert_eq!(to_i16_interleaved(&d, 2, 2, SampleFormat::F32, 8, &mut out), 2);
        let s: Vec<i16> = out.chunks(2).map(|b| i16::from_le_bytes([b[0], b[1]])).collect();
        assert_eq!(s, vec![32767, -32767, 32767, 0]);
    }

    #[test]
    fn surround_keeps_front_left_right() {
        let mut d = vec![];
        for v in [1i16, 2, 3, 4, 5, 6] {
            d.extend_from_slice(&v.to_le_bytes());
        }
        let mut out = vec![];
        assert_eq!(to_i16_interleaved(&d, 1, 6, SampleFormat::I16, 12, &mut out), 2);
        assert_eq!(out, vec![1, 0, 2, 0]);
    }

    #[test]
    fn i24_and_i32_keep_top_bits() {
        let mut out = vec![];
        to_i16_interleaved(&[0x11, 0x22, 0x33], 1, 1, SampleFormat::I24, 3, &mut out);
        assert_eq!(out, vec![0x22, 0x33]);
        to_i16_interleaved(&[0x11, 0x22, 0x33, 0x44], 1, 1, SampleFormat::I32, 4, &mut out);
        assert_eq!(out, vec![0x33, 0x44]);
    }

    #[test]
    fn short_buffer_is_rejected() {
        let mut out = vec![];
        assert_eq!(to_i16_interleaved(&[0; 3], 1, 2, SampleFormat::I16, 4, &mut out), 0);
        assert!(out.is_empty());
    }
}
