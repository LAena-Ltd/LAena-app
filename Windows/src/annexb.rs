//! 인코더의 Annex-B 출력(시작 코드 구분)을 iPad 디코더가 받는 AVCC(4바이트 길이 접두)로 바꾼다.
//! VideoToolbox와 달리 Media Foundation·OpenH264는 SPS/PPS를 스트림 안에 넣어 주므로 따로 꺼낸다.

use crate::protocol::VideoCodec;

#[derive(Debug, Default, Clone)]
pub struct Converted {
    pub is_keyframe: bool,
    /// 이번 묶음에 들어 있던 VPS/SPS/PPS (순서: VPS, SPS, PPS)
    pub parameter_sets: Vec<Vec<u8>>,
    pub avcc: Vec<u8>,
}

/// 시작 코드(00 00 01, 00 00 00 01)로 NAL 유닛을 나눈다. 뒤에 붙은 0은 시작 코드의 일부로 본다
pub fn split_nals(data: &[u8]) -> Vec<&[u8]> {
    let mut starts: Vec<(usize, usize)> = Vec::new(); // (시작 코드 위치, NAL 위치)
    let mut i = 0;
    while i + 3 <= data.len() {
        if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 {
            let code_start = if i > 0 && data[i - 1] == 0 { i - 1 } else { i };
            starts.push((code_start, i + 3));
            i += 3;
        } else {
            i += 1;
        }
    }
    let mut out = Vec::with_capacity(starts.len());
    for (idx, &(_, nal)) in starts.iter().enumerate() {
        let mut end = starts.get(idx + 1).map_or(data.len(), |s| s.0);
        // trailing_zero_8bits 제거
        while end > nal && data[end - 1] == 0 {
            end -= 1;
        }
        if end > nal {
            out.push(&data[nal..end]);
        }
    }
    out
}

#[derive(PartialEq, Eq, Clone, Copy)]
enum NalRole {
    ParameterVps,
    ParameterSps,
    ParameterPps,
    Delimiter,
    Idr,
    Other,
}

fn role(codec: VideoCodec, nal: &[u8]) -> NalRole {
    match codec {
        VideoCodec::H264 => match nal[0] & 0x1f {
            5 => NalRole::Idr,
            7 => NalRole::ParameterSps,
            8 => NalRole::ParameterPps,
            9 => NalRole::Delimiter,
            _ => NalRole::Other,
        },
        VideoCodec::Hevc => match (nal[0] >> 1) & 0x3f {
            19 | 20 | 21 => NalRole::Idr,
            32 => NalRole::ParameterVps,
            33 => NalRole::ParameterSps,
            34 => NalRole::ParameterPps,
            35 => NalRole::Delimiter,
            _ => NalRole::Other,
        },
    }
}

/// Annex-B 한 묶음을 변환한다. 시작 코드가 하나도 없으면 빈 결과
pub fn convert(codec: VideoCodec, data: &[u8]) -> Converted {
    let mut out = Converted::default();
    out.avcc.reserve(data.len() + 16);
    let mut vps = Vec::new();
    let mut sps = Vec::new();
    let mut pps = Vec::new();
    for nal in split_nals(data) {
        match role(codec, nal) {
            NalRole::ParameterVps => vps.push(nal.to_vec()),
            NalRole::ParameterSps => sps.push(nal.to_vec()),
            NalRole::ParameterPps => pps.push(nal.to_vec()),
            NalRole::Delimiter => {}
            r => {
                if r == NalRole::Idr {
                    out.is_keyframe = true;
                }
                out.avcc.extend_from_slice(&(nal.len() as u32).to_be_bytes());
                out.avcc.extend_from_slice(nal);
            }
        }
    }
    out.parameter_sets.extend(vps);
    out.parameter_sets.extend(sps);
    out.parameter_sets.extend(pps);
    out
}

/// 키프레임에 항상 파라미터 세트를 붙여 보내기 위한 캐시. 인코더가 첫 프레임에만 넣어 주는 경우에 대비한다
#[derive(Default)]
pub struct ParameterCache {
    sets: Vec<Vec<u8>>,
}

impl ParameterCache {
    pub fn update(&mut self, sets: &[Vec<u8>]) {
        if !sets.is_empty() {
            self.sets = sets.to_vec();
        }
    }
    pub fn seed_from_annexb(&mut self, codec: VideoCodec, header: &[u8]) {
        let c = convert(codec, header);
        self.update(&c.parameter_sets);
    }
    pub fn get(&self) -> &[Vec<u8>] {
        &self.sets
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SPS: [u8; 4] = [0x67, 0x64, 0x00, 0x1f];
    const PPS: [u8; 2] = [0x68, 0xee];
    const IDR: [u8; 3] = [0x65, 0x88, 0x84];
    const SLICE: [u8; 3] = [0x41, 0x9a, 0x02];

    fn annexb(parts: &[&[u8]]) -> Vec<u8> {
        let mut v = vec![];
        for (i, p) in parts.iter().enumerate() {
            if i % 2 == 0 {
                v.extend_from_slice(&[0, 0, 0, 1]);
            } else {
                v.extend_from_slice(&[0, 0, 1]);
            }
            v.extend_from_slice(p);
        }
        v
    }

    #[test]
    fn keyframe_splits_parameter_sets_and_drops_delimiter() {
        let data = annexb(&[&[0x09, 0x10], &SPS, &PPS, &IDR]);
        let c = convert(VideoCodec::H264, &data);
        assert!(c.is_keyframe);
        assert_eq!(c.parameter_sets, vec![SPS.to_vec(), PPS.to_vec()]);
        assert_eq!(c.avcc, [&[0, 0, 0, 3][..], &IDR[..]].concat());
    }

    #[test]
    fn delta_frame_is_not_keyframe() {
        let c = convert(VideoCodec::H264, &annexb(&[&SLICE]));
        assert!(!c.is_keyframe);
        assert!(c.parameter_sets.is_empty());
        assert_eq!(c.avcc, [&[0, 0, 0, 3][..], &SLICE[..]].concat());
    }

    #[test]
    fn multiple_slices_each_get_a_length() {
        let c = convert(VideoCodec::H264, &annexb(&[&IDR, &IDR]));
        assert_eq!(c.avcc.len(), 2 * (4 + IDR.len()));
    }

    #[test]
    fn trailing_zeros_and_garbage_are_safe() {
        assert!(split_nals(&[]).is_empty());
        assert!(split_nals(&[0, 0]).is_empty());
        assert!(split_nals(&[1, 2, 3, 4]).is_empty());
        assert!(split_nals(&[0, 0, 1]).is_empty());
        let mut d = annexb(&[&SLICE]);
        d.extend_from_slice(&[0, 0, 0]);
        assert_eq!(split_nals(&d), vec![&SLICE[..]]);
    }

    #[test]
    fn hevc_roles() {
        let vps = [0x40u8, 1];
        let sps = [0x42u8, 1];
        let pps = [0x44u8, 1];
        let idr = [0x26u8, 1, 9];
        let c = convert(VideoCodec::Hevc, &annexb(&[&vps, &sps, &pps, &idr]));
        assert!(c.is_keyframe);
        assert_eq!(c.parameter_sets, vec![vps.to_vec(), sps.to_vec(), pps.to_vec()]);
    }

    #[test]
    fn cache_keeps_last_sets() {
        let mut cache = ParameterCache::default();
        cache.seed_from_annexb(VideoCodec::H264, &annexb(&[&SPS, &PPS]));
        assert_eq!(cache.get().len(), 2);
        cache.update(&[]);
        assert_eq!(cache.get().len(), 2);
    }
}
