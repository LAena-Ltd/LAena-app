//! 커서 비트맵을 iPad로 보낼 PNG로 만든다. Windows GDI가 주는 세 가지 형식을 RGBA로 합친다.

/// 32비트 BGRA 픽셀 → RGBA PNG
pub fn encode_png(width: u32, height: u32, rgba: &[u8]) -> Option<Vec<u8>> {
    if width == 0 || height == 0 || rgba.len() != (width * height * 4) as usize {
        return None;
    }
    let mut out = Vec::with_capacity(rgba.len() / 2);
    {
        let mut enc = png::Encoder::new(&mut out, width, height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut w = enc.write_header().ok()?;
        w.write_image_data(rgba).ok()?;
    }
    Some(out)
}

/// 알파가 있는 컬러 커서 (요즘 대부분). 알파가 전부 0이면 마스크로 투명도를 정한다
/// bgra: 위→아래 순서, mask: 픽셀당 1바이트 (0이면 불투명, 1이면 투명/반전)
pub fn from_color(w: usize, h: usize, bgra: &[u8], mask: Option<&[u8]>) -> Vec<u8> {
    let has_alpha = bgra.chunks_exact(4).any(|p| p[3] != 0);
    let mut out = vec![0u8; w * h * 4];
    for i in 0..w * h {
        let p = &bgra[i * 4..i * 4 + 4];
        let (r, g, b) = (p[2], p[1], p[0]);
        let a = if has_alpha {
            p[3]
        } else {
            match mask {
                Some(m) if m[i] != 0 => 0,
                _ => 255,
            }
        };
        out[i * 4..i * 4 + 4].copy_from_slice(&[r, g, b, a]);
    }
    out
}

/// 흑백 커서: and/xor 조합으로 뜻이 정해진다 (픽셀당 1바이트).
/// and=0,xor=0 검정 / and=0,xor=1 흰색 / and=1,xor=0 투명 / and=1,xor=1 화면 반전.
/// 반전은 iPad에서 표현할 수 없으므로(I자 커서가 대표적) 검은 선에 흰 테두리를 둘러 어디서나 보이게 한다.
pub fn from_mono(w: usize, h: usize, and: &[u8], xor: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; w * h * 4];
    let mut invert = vec![false; w * h];
    for i in 0..w * h {
        let px: [u8; 4] = match (and[i] != 0, xor[i] != 0) {
            (false, false) => [0, 0, 0, 255],
            (false, true) => [255, 255, 255, 255],
            (true, false) => [0, 0, 0, 0],
            (true, true) => {
                invert[i] = true;
                [0, 0, 0, 255]
            }
        };
        out[i * 4..i * 4 + 4].copy_from_slice(&px);
    }
    for y in 0..h {
        for x in 0..w {
            if !invert[y * w + x] {
                continue;
            }
            for (dx, dy) in [(-1i32, 0i32), (1, 0), (0, -1), (0, 1)] {
                let (nx, ny) = (x as i32 + dx, y as i32 + dy);
                if nx < 0 || ny < 0 || nx >= w as i32 || ny >= h as i32 {
                    continue;
                }
                let idx = (ny as usize * w + nx as usize) * 4;
                if out[idx + 3] == 0 {
                    out[idx..idx + 4].copy_from_slice(&[255, 255, 255, 255]);
                }
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn png_signature_and_size_check() {
        let p = encode_png(1, 1, &[1, 2, 3, 4]).unwrap();
        assert_eq!(&p[..8], &[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]);
        assert!(encode_png(2, 2, &[0; 4]).is_none());
        assert!(encode_png(0, 2, &[]).is_none());
    }

    #[test]
    fn color_with_alpha_keeps_alpha_and_swaps_channels() {
        let out = from_color(1, 1, &[10, 20, 30, 40], None);
        assert_eq!(out, vec![30, 20, 10, 40]);
    }

    #[test]
    fn color_without_alpha_uses_mask() {
        let out = from_color(2, 1, &[1, 2, 3, 0, 4, 5, 6, 0], Some(&[0, 1]));
        assert_eq!(out, vec![3, 2, 1, 255, 6, 5, 4, 0]);
    }

    #[test]
    fn mono_cases() {
        let out = from_mono(4, 1, &[0, 0, 1, 1], &[0, 1, 0, 1]);
        assert_eq!(&out[0..4], &[0, 0, 0, 255]); // 검정
        assert_eq!(&out[4..8], &[255, 255, 255, 255]); // 흰색
        assert_eq!(&out[12..16], &[0, 0, 0, 255]); // 반전 → 검정
        assert_eq!(&out[8..12], &[255, 255, 255, 255]); // 반전 옆 투명 칸 → 흰 테두리
    }
}
