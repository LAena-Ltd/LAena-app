//! iPad의 픽셀 단위 스크롤을 Windows 휠 값으로 바꾼다.
//! Windows 앱은 대개 120(한 칸) = 3줄 ≈ 100픽셀로 움직이므로 손가락이 움직인 만큼 콘텐츠가 움직이게 환산한다.

use crate::protocol::{MomentumPhase, ScrollPhase};

const WHEEL_PER_PIXEL: f32 = 1.2;
/// 너무 잘게 보내면 일부 앱이 무시하고 이벤트만 많아진다
const MIN_STEP: f32 = 12.0;

#[derive(Default)]
pub struct WheelAccumulator {
    x: f32,
    y: f32,
}

impl WheelAccumulator {
    /// (세로 휠 값, 가로 휠 값). 0이면 보내지 않는다
    pub fn add(&mut self, dx: f32, dy: f32, phase: ScrollPhase, momentum: MomentumPhase) -> (i32, i32) {
        if !dx.is_finite() || !dy.is_finite() {
            return (0, 0);
        }
        // iPad: 손가락을 아래로(dy>0) 밀면 콘텐츠가 아래로 = Windows 휠 위로(+)
        self.y += dy * WHEEL_PER_PIXEL;
        // iPad: 손가락을 오른쪽으로(dx>0) 밀면 콘텐츠가 오른쪽으로 = Windows 가로 휠 왼쪽(-)
        self.x -= dx * WHEEL_PER_PIXEL;
        let vertical = Self::take(&mut self.y);
        let horizontal = Self::take(&mut self.x);
        if matches!(phase, ScrollPhase::Ended | ScrollPhase::Cancelled) || momentum == MomentumPhase::End {
            self.x = 0.0;
            self.y = 0.0;
        }
        (vertical, horizontal)
    }

    fn take(value: &mut f32) -> i32 {
        if value.abs() < MIN_STEP {
            return 0;
        }
        let whole = value.trunc();
        *value -= whole;
        whole as i32
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const P: ScrollPhase = ScrollPhase::Changed;
    const M: MomentumPhase = MomentumPhase::None;

    #[test]
    fn hundred_pixels_is_one_notch() {
        let mut w = WheelAccumulator::default();
        assert_eq!(w.add(0.0, 100.0, P, M), (120, 0));
    }

    #[test]
    fn directions_match_windows() {
        let mut w = WheelAccumulator::default();
        assert!(w.add(0.0, 50.0, P, M).0 > 0); // 콘텐츠 아래로 = 휠 위로
        assert!(w.add(0.0, -50.0, P, M).0 < 0);
        assert!(w.add(50.0, 0.0, P, M).1 < 0); // 콘텐츠 오른쪽으로 = 왼쪽 스크롤
    }

    #[test]
    fn small_moves_accumulate_without_loss() {
        let mut w = WheelAccumulator::default();
        let mut sum = 0;
        for _ in 0..100 {
            sum += w.add(0.0, 1.0, P, M).0;
        }
        assert!((108..=120).contains(&sum), "{sum}");
    }

    #[test]
    fn end_of_gesture_clears_remainder() {
        let mut w = WheelAccumulator::default();
        assert_eq!(w.add(0.0, 5.0, ScrollPhase::Ended, M), (0, 0));
        assert_eq!(w.add(0.0, 5.0, P, M), (0, 0));
    }

    #[test]
    fn nan_is_ignored() {
        let mut w = WheelAccumulator::default();
        assert_eq!(w.add(f32::NAN, f32::INFINITY, P, M), (0, 0));
        assert_eq!(w.add(0.0, 100.0, P, M), (120, 0));
    }
}
