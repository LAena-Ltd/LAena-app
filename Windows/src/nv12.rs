//! BGRA → NV12(BT.709 제한 범위) 변환과 축소. GPU 변환을 쓸 수 없을 때의 대체 경로.
//! 화면 전체를 프레임마다 변환하므로 정수 연산으로 빠르게 처리한다.

/// 축소할 때 원본 어느 픽셀을 볼지 미리 계산한 표
fn sample_map(src: usize, dst: usize) -> Vec<usize> {
    (0..dst).map(|i| ((i * 2 + 1) * src / (dst * 2)).min(src - 1)).collect()
}

/// dst는 width*height*3/2 크기여야 한다 (Y 평면 다음에 UV 평면)
pub fn bgra_to_nv12(
    src: &[u8],
    src_stride: usize,
    src_w: usize,
    src_h: usize,
    dst: &mut [u8],
    dst_w: usize,
    dst_h: usize,
) {
    assert!(dst.len() >= dst_w * dst_h * 3 / 2);
    assert!(src.len() >= src_stride * src_h && src_stride >= src_w * 4);
    let xs = sample_map(src_w, dst_w);
    let ys = sample_map(src_h, dst_h);
    let (y_plane, uv_plane) = dst[..dst_w * dst_h * 3 / 2].split_at_mut(dst_w * dst_h);

    for (row, line) in y_plane.chunks_exact_mut(dst_w).enumerate() {
        let s = &src[ys[row] * src_stride..];
        for (col, out) in line.iter_mut().enumerate() {
            let p = xs[col] * 4;
            let (b, g, r) = (s[p] as i32, s[p + 1] as i32, s[p + 2] as i32);
            // BT.709 제한 범위 Y (계수 ×256)
            *out = (((47 * r + 157 * g + 16 * b + 128) >> 8) + 16) as u8;
        }
    }
    for (row, line) in uv_plane.chunks_exact_mut(dst_w).enumerate() {
        // 크로마 한 칸은 Y 2×2를 덮으므로 위아래 줄을 평균
        let y0 = ys[row * 2];
        let y1 = ys[(row * 2 + 1).min(dst_h - 1)];
        let s0 = &src[y0 * src_stride..];
        let s1 = &src[y1 * src_stride..];
        for (col, out) in line.chunks_exact_mut(2).enumerate() {
            let p0 = xs[col * 2] * 4;
            let p1 = xs[(col * 2 + 1).min(dst_w - 1)] * 4;
            let b = s0[p0] as i32 + s0[p1] as i32 + s1[p0] as i32 + s1[p1] as i32;
            let g = s0[p0 + 1] as i32 + s0[p1 + 1] as i32 + s1[p0 + 1] as i32 + s1[p1 + 1] as i32;
            let r = s0[p0 + 2] as i32 + s0[p1 + 2] as i32 + s1[p0 + 2] as i32 + s1[p1 + 2] as i32;
            // 합이 4픽셀분이므로 >>10 (256×4)
            out[0] = (((-26 * r - 87 * g + 112 * b + 512) >> 10) + 128).clamp(0, 255) as u8;
            out[1] = (((112 * r - 102 * g - 10 * b + 512) >> 10) + 128).clamp(0, 255) as u8;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid(r: u8, g: u8, b: u8, w: usize, h: usize) -> Vec<u8> {
        let mut v = Vec::with_capacity(w * h * 4);
        for _ in 0..w * h {
            v.extend_from_slice(&[b, g, r, 255]);
        }
        v
    }

    fn convert(r: u8, g: u8, b: u8) -> (u8, u8, u8) {
        let src = solid(r, g, b, 8, 8);
        let mut dst = vec![0u8; 4 * 4 * 3 / 2];
        bgra_to_nv12(&src, 8 * 4, 8, 8, &mut dst, 4, 4);
        (dst[0], dst[16], dst[17])
    }

    #[test]
    fn reference_colors_are_bt709_limited_range() {
        let close = |a: u8, b: u8| (a as i32 - b as i32).abs() <= 1;
        let (y, u, v) = convert(255, 255, 255);
        assert!(close(y, 235) && close(u, 128) && close(v, 128), "white {y} {u} {v}");
        let (y, u, v) = convert(0, 0, 0);
        assert!(close(y, 16) && close(u, 128) && close(v, 128), "black {y} {u} {v}");
        let (y, u, v) = convert(255, 0, 0);
        assert!(close(y, 63) && close(u, 102) && close(v, 240), "red {y} {u} {v}");
        let (y, u, v) = convert(0, 0, 255);
        assert!(close(y, 32) && close(u, 240) && close(v, 118), "blue {y} {u} {v}");
    }

    #[test]
    fn respects_stride_and_never_reads_out_of_bounds() {
        let (w, h) = (3, 3);
        let stride = 20;
        let src = vec![128u8; stride * h];
        let mut dst = vec![0u8; 2 * 2 * 3 / 2];
        bgra_to_nv12(&src, stride, w, h, &mut dst, 2, 2);
        let mut large = vec![0u8; 6 * 6 * 3 / 2];
        bgra_to_nv12(&src, stride, w, h, &mut large, 6, 6); // 확대도 안전
    }

    #[test]
    fn sample_map_stays_in_range() {
        for (s, d) in [(1920, 1366), (1, 2), (3, 1), (2732, 2732)] {
            let m = sample_map(s, d);
            assert_eq!(m.len(), d);
            assert!(m.iter().all(|&i| i < s));
        }
    }
}
