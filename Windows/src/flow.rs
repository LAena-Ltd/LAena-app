//! 영상 흐름 제어와 적응형 비트레이트 (Host/ClientSession.swift와 같은 규칙).
//! 네트워크가 밀리면 인코딩 전에 건너뛰어 지연이 쌓이지 않게 하고, 밀림이 생기면 비트레이트를 낮춘다.

use std::time::{Duration, Instant};

/// 네트워크에 쌓아둘 수 있는 최대 프레임 수. 작을수록 지연이 짧다
pub const MAX_FRAMES_IN_FLIGHT: u32 = 3;
const ACK_STALL: Duration = Duration::from_millis(2500);
pub const MIN_BITRATE: u32 = 2_000_000;

pub struct FlowControl {
    next_frame_id: u32,
    last_acked: u32,
    last_ack_time: Instant,
    pub encoding: u32,
    pub pending_frame: bool,
    pub keyframe_requested: bool,
    target_bitrate: u32,
    current_bitrate: u32,
    congestion_skips: u32,
    calm_seconds: u32,
    frames_this_second: u32,
    bytes_this_second: u64,
}

#[derive(Debug, Default, PartialEq)]
pub struct TickResult {
    pub new_bitrate: Option<u32>,
    pub stalled: bool,
    pub fps: u32,
    pub mbps: f64,
}

impl FlowControl {
    pub fn new(bitrate: u32, now: Instant) -> Self {
        FlowControl {
            next_frame_id: 1,
            last_acked: 0,
            last_ack_time: now,
            encoding: 0,
            pending_frame: false,
            keyframe_requested: true,
            target_bitrate: bitrate,
            current_bitrate: bitrate,
            congestion_skips: 0,
            calm_seconds: 0,
            frames_this_second: 0,
            bytes_this_second: 0,
        }
    }

    pub fn current_bitrate(&self) -> u32 {
        self.current_bitrate
    }

    pub fn frames_in_flight(&self) -> u32 {
        self.next_frame_id.wrapping_sub(1).wrapping_sub(self.last_acked)
    }

    pub fn can_send(&self) -> bool {
        self.frames_in_flight() + self.encoding < MAX_FRAMES_IN_FLIGHT
    }

    /// 새 화면을 받았는데 지금은 보낼 수 없을 때 (최신 화면만 기억하고 건너뜀)
    pub fn note_skipped(&mut self) {
        self.pending_frame = true;
        self.congestion_skips += 1;
    }

    /// 인코더에서 묶음이 나왔을 때. 보낼 프레임 번호를 돌려준다
    pub fn on_encoded(&mut self, bytes: usize, now: Instant) -> u32 {
        let id = self.next_frame_id;
        self.next_frame_id = self.next_frame_id.wrapping_add(1);
        if self.frames_in_flight() == 1 {
            self.last_ack_time = now;
        }
        self.frames_this_second += 1;
        self.bytes_this_second += bytes as u64;
        id
    }

    pub fn on_ack(&mut self, id: u32, now: Instant) {
        // 순환(wrap) 안전 비교
        if id.wrapping_sub(self.last_acked) < 0x8000_0000 {
            self.last_acked = id;
            self.last_ack_time = now;
        }
    }

    pub fn set_target_bitrate(&mut self, bitrate: u32, reset_current: bool) {
        self.target_bitrate = bitrate;
        if reset_current {
            self.current_bitrate = bitrate;
        }
    }

    /// 1초마다 호출
    pub fn tick(&mut self, now: Instant) -> TickResult {
        let mut result = TickResult::default();
        // 밀림이 생기면 낮추고, 3초간 원활하면 서서히 올림
        if self.congestion_skips > 2 {
            self.current_bitrate = MIN_BITRATE.max((self.current_bitrate as f64 * 0.8) as u32);
            result.new_bitrate = Some(self.current_bitrate);
            self.calm_seconds = 0;
        } else {
            self.calm_seconds += 1;
            if self.calm_seconds >= 3 && self.current_bitrate < self.target_bitrate {
                self.current_bitrate =
                    self.target_bitrate.min((self.current_bitrate as f64 * 1.15) as u32);
                result.new_bitrate = Some(self.current_bitrate);
            }
        }
        self.congestion_skips = 0;

        // ACK가 오래 안 오면 막힘 해소
        if self.frames_in_flight() > 0 && now.duration_since(self.last_ack_time) > ACK_STALL {
            self.last_acked = self.next_frame_id.wrapping_sub(1);
            self.last_ack_time = now;
            result.stalled = true;
        }

        result.fps = self.frames_this_second;
        result.mbps = self.bytes_this_second as f64 * 8.0 / 1_000_000.0;
        self.frames_this_second = 0;
        self.bytes_this_second = 0;
        result
    }
}

fn even(v: f64) -> u32 {
    ((v.round() as i64).max(2) as u32) & !1
}

/// 스트림 크기: 화면 비율을 유지하며 iPad 픽셀 안에 맞춘다.
/// Windows에는 HiDPI 미러링이 없어서 화면 픽셀보다 크게 키워 봐야 선명해지지 않으므로 확대는 하지 않는다.
pub fn stream_size(display_w: u32, display_h: u32, client_w: i64, client_h: i64, resolution: f64) -> (u32, u32) {
    let client_w = client_w.max(320) as f64;
    let client_h = client_h.max(240) as f64;
    let res = resolution.clamp(0.25, 1.0);
    let dw = display_w.max(2) as f64;
    let dh = display_h.max(2) as f64;
    let fit = (client_w * res / dw).min(client_h * res / dh).min(1.0);
    (even(dw * fit), even(dh * fit))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stops_at_three_frames_until_acked() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        for i in 1..=3u32 {
            assert!(f.can_send());
            assert_eq!(f.on_encoded(100, t), i);
        }
        assert!(!f.can_send());
        f.on_ack(1, t);
        assert!(f.can_send());
        assert_eq!(f.frames_in_flight(), 2);
    }

    #[test]
    fn encoding_counts_against_the_window() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        f.encoding = 3;
        assert!(!f.can_send());
    }

    #[test]
    fn old_ack_is_ignored() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        for _ in 0..3 {
            f.on_encoded(1, t);
        }
        f.on_ack(3, t);
        f.on_ack(1, t);
        assert_eq!(f.frames_in_flight(), 0);
    }

    #[test]
    fn frame_ids_survive_wraparound() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        f.next_frame_id = u32::MAX;
        f.last_acked = u32::MAX - 1;
        assert_eq!(f.frames_in_flight(), 0);
        assert_eq!(f.on_encoded(1, t), u32::MAX);
        assert_eq!(f.on_encoded(1, t), 0);
        assert_eq!(f.frames_in_flight(), 2);
        f.on_ack(0, t);
        assert_eq!(f.frames_in_flight(), 0);
    }

    #[test]
    fn congestion_lowers_then_calm_recovers() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        for _ in 0..3 {
            f.note_skipped();
        }
        assert_eq!(f.tick(t).new_bitrate, Some(24_000_000));
        assert_eq!(f.tick(t).new_bitrate, None);
        assert_eq!(f.tick(t).new_bitrate, None);
        let recovered = f.tick(t).new_bitrate.unwrap();
        assert!((27_599_000..=27_600_000).contains(&recovered), "{recovered}");
    }

    #[test]
    fn bitrate_has_a_floor() {
        let t = Instant::now();
        let mut f = FlowControl::new(2_100_000, t);
        for _ in 0..3 {
            f.note_skipped();
        }
        assert_eq!(f.tick(t).new_bitrate, Some(MIN_BITRATE));
    }

    #[test]
    fn stall_releases_the_window() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        for _ in 0..3 {
            f.on_encoded(1, t);
        }
        assert!(!f.tick(t + Duration::from_secs(1)).stalled);
        assert!(f.tick(t + Duration::from_secs(3)).stalled);
        assert!(f.can_send());
    }

    #[test]
    fn stats_reset_every_second() {
        let t = Instant::now();
        let mut f = FlowControl::new(30_000_000, t);
        f.on_encoded(125_000, t);
        let r = f.tick(t);
        assert_eq!(r.fps, 1);
        assert!((r.mbps - 1.0).abs() < 1e-9);
        assert_eq!(f.tick(t).fps, 0);
    }

    #[test]
    fn stream_size_fits_and_does_not_upscale() {
        // 1080p 화면, 11인치 iPad: 가로에 맞춰 줄지 않고 그대로
        assert_eq!(stream_size(1920, 1080, 2388, 1668, 1.0), (1920, 1080));
        // 4K 화면은 iPad 안으로 축소
        assert_eq!(stream_size(3840, 2160, 2388, 1668, 1.0), (2388, 1342));
        // 해상도 75%
        assert_eq!(stream_size(3840, 2160, 2388, 1668, 0.75), (1790, 1006));
        // 항상 짝수
        let (w, h) = stream_size(1367, 769, 1000, 1000, 1.0);
        assert_eq!((w % 2, h % 2), (0, 0));
    }
}
