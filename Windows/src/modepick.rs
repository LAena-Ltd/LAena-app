//! "iPad 전용 화면" 모드에서 고를 해상도를 정한다.
//! Windows에는 macOS의 가상 디스플레이 같은 기능이 없어, 모니터가 지원하는 해상도 중
//! iPad 비율에 가장 가까운 것으로 잠시 바꾼다. (Windows를 건드리지 않고 고르는 부분만 분리)

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Mode {
    pub w: u32,
    pub h: u32,
    pub hz: u32,
    pub bpp: u32,
}

/// 비율이 이 정도 안쪽으로 맞으면 같은 비율로 본다 (자연로그 차이)
const SAME_ASPECT: f64 = 0.01;
/// 지금 해상도가 최선과 이만큼 안쪽이면 굳이 바꾸지 않는다 (화면이 깜빡이고 창이 흐트러지므로)
const WORTH_CHANGING: f64 = 0.03;
/// Windows는 macOS와 달리 2배수 Retina 표시가 없어 그대로 쓰면 흐릿하므로 조금 넓게 잡는다
const SHARPNESS_FACTOR: f64 = 1.2;

fn aspect_error(w: f64, h: f64, target: f64) -> f64 {
    ((w / h).ln() - target.ln()).abs()
}

/// 바꿀 해상도. 지금 그대로가 좋으면 None
/// `scale`은 iPad 설정의 "화면 크기" 값(2.0이 기본, 1.0이 가장 넓게)
pub fn pick_mode(modes: &[Mode], current: Mode, client_w: i64, client_h: i64, scale: f64, already_changed: bool) -> Option<Mode> {
    if client_w <= 0 || client_h <= 0 {
        return None;
    }
    let target = client_w as f64 / client_h as f64;
    let scale = scale.clamp(1.0, 3.0);
    let want_area = (client_w as f64 * SHARPNESS_FACTOR / scale) * (client_h as f64 * SHARPNESS_FACTOR / scale);

    let min_hz = current.hz.min(59);
    let candidates: Vec<&Mode> = modes
        .iter()
        .filter(|m| m.bpp == 32 && m.w >= 640 && m.h >= 480 && m.hz >= min_hz)
        .collect();
    let best_aspect = candidates
        .iter()
        .map(|m| aspect_error(m.w as f64, m.h as f64, target))
        .fold(f64::INFINITY, f64::min);
    if !best_aspect.is_finite() {
        return None;
    }

    // 이미 비율이 맞는 모니터이고 기본 크기면 그대로 쓴다
    let current_aspect = aspect_error(current.w as f64, current.h as f64, target);
    let default_scale = (scale - 2.0).abs() < 0.01;
    if !already_changed && default_scale && current_aspect <= best_aspect + WORTH_CHANGING {
        return None;
    }

    let area_error = |m: &Mode| ((m.w as f64 * m.h as f64) / want_area).ln().abs();
    let hz_error = |m: &Mode| (m.hz as i64 - current.hz as i64).abs();
    let best = candidates
        .iter()
        .filter(|m| aspect_error(m.w as f64, m.h as f64, target) <= best_aspect + SAME_ASPECT)
        .min_by(|a, b| {
            area_error(a)
                .partial_cmp(&area_error(b))
                .unwrap_or(std::cmp::Ordering::Equal)
                .then(hz_error(a).cmp(&hz_error(b)))
                .then(b.hz.cmp(&a.hz))
        })?;
    if best.w == current.w && best.h == current.h {
        return None;
    }
    Some(**best)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn m(w: u32, h: u32) -> Mode {
        Mode { w, h, hz: 60, bpp: 32 }
    }

    fn typical() -> Vec<Mode> {
        vec![
            m(800, 600),
            m(1024, 768),
            m(1152, 864),
            m(1280, 720),
            m(1280, 800),
            m(1280, 960),
            m(1366, 768),
            m(1400, 1050),
            m(1600, 900),
            m(1600, 1200),
            m(1920, 1080),
            m(1920, 1200),
        ]
    }

    #[test]
    fn fhd_monitor_with_11_inch_ipad_picks_4_3() {
        let p = pick_mode(&typical(), m(1920, 1080), 2388, 1668, 2.0, false).unwrap();
        assert_eq!((p.w, p.h), (1400, 1050));
    }

    #[test]
    fn widest_setting_picks_largest_matching_mode() {
        let p = pick_mode(&typical(), m(1920, 1080), 2388, 1668, 1.0, false).unwrap();
        assert_eq!((p.w, p.h), (1600, 1200));
    }

    #[test]
    fn already_close_monitor_is_left_alone() {
        // 3:2 노트북은 iPad(1.43)와 충분히 가깝다
        let modes = vec![m(2256, 1504), m(1280, 960), m(1024, 768)];
        assert_eq!(pick_mode(&modes, m(2256, 1504), 2388, 1668, 2.0, false), None);
    }

    #[test]
    fn no_better_mode_means_no_change() {
        let modes = vec![m(1920, 1080), m(1280, 720)];
        assert_eq!(pick_mode(&modes, m(1920, 1080), 2388, 1668, 2.0, false), None);
    }

    #[test]
    fn ignores_16bit_and_low_refresh_modes() {
        let modes = vec![
            Mode { w: 1280, h: 960, hz: 60, bpp: 16 },
            Mode { w: 1280, h: 960, hz: 30, bpp: 32 },
            m(1920, 1080),
        ];
        assert_eq!(pick_mode(&modes, m(1920, 1080), 2388, 1668, 2.0, false), None);
    }

    #[test]
    fn prefers_refresh_rate_closest_to_current() {
        let modes = vec![Mode { w: 1400, h: 1050, hz: 75, bpp: 32 }, m(1400, 1050), m(1920, 1080)];
        assert_eq!(pick_mode(&modes, m(1920, 1080), 2388, 1668, 2.0, false).unwrap().hz, 60);
    }

    #[test]
    fn empty_or_bad_input_is_safe() {
        assert_eq!(pick_mode(&[], m(1920, 1080), 2388, 1668, 2.0, false), None);
        assert_eq!(pick_mode(&typical(), m(1920, 1080), 0, 0, 2.0, false), None);
    }

    #[test]
    fn scale_change_is_honored_after_first_change() {
        let p = pick_mode(&typical(), m(1400, 1050), 2388, 1668, 2.0, true);
        assert_eq!(p, None); // 이미 원하는 해상도
        let p = pick_mode(&typical(), m(1400, 1050), 2388, 1668, 1.0, true).unwrap();
        assert_eq!((p.w, p.h), (1600, 1200));
    }
}
