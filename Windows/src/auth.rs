//! 비밀번호 기반 챌린지-응답 인증과 세션 키 유도 (Shared/NetworkParameters.swift의 PadDeskAuth와 동일).
//! 비밀번호 자체는 네트워크로 보내지 않는다.

use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::Sha256;

type HmacSha256 = Hmac<Sha256>;

pub fn random_nonce() -> [u8; 32] {
    let mut b = [0u8; 32];
    getrandom::getrandom(&mut b).expect("OS 난수를 읽을 수 없습니다");
    b
}

fn auth_key(password: &str) -> [u8; 32] {
    let secret: &[u8] = if password.is_empty() { b"paddesk" } else { password.as_bytes() };
    let hk = Hkdf::<Sha256>::new(Some(b"PadDesk-auth-salt-v2"), secret);
    let mut out = [0u8; 32];
    hk.expand(b"auth", &mut out).expect("32바이트는 항상 유효");
    out
}

/// 클라이언트가 보내는 증명값
pub fn proof(password: &str, server_nonce: &[u8], client_nonce: &[u8]) -> [u8; 32] {
    let mut mac = <HmacSha256 as Mac>::new_from_slice(&auth_key(password)).expect("HMAC 키 길이 제한 없음");
    mac.update(server_nonce);
    mac.update(client_nonce);
    mac.update(b"client");
    mac.finalize().into_bytes().into()
}

pub fn verify(password: &str, server_nonce: &[u8], client_nonce: &[u8], candidate: &[u8]) -> bool {
    let expected = proof(password, server_nonce, client_nonce);
    if expected.len() != candidate.len() {
        return false;
    }
    let mut diff = 0u8;
    for (a, b) in expected.iter().zip(candidate) {
        diff |= a ^ b;
    }
    diff == 0
}

/// (클라이언트→호스트 키, 호스트→클라이언트 키)
pub fn session_keys(password: &str, server_nonce: &[u8], client_nonce: &[u8]) -> ([u8; 32], [u8; 32]) {
    let base = auth_key(password);
    let mut salt = Vec::with_capacity(server_nonce.len() + client_nonce.len());
    salt.extend_from_slice(server_nonce);
    salt.extend_from_slice(client_nonce);
    let hk = Hkdf::<Sha256>::new(Some(&salt), &base);
    let mut c2s = [0u8; 32];
    let mut s2c = [0u8; 32];
    hk.expand(b"c2s", &mut c2s).expect("32바이트는 항상 유효");
    hk.expand(b"s2c", &mut s2c).expect("32바이트는 항상 유효");
    (c2s, s2c)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn verify_accepts_only_the_right_password() {
        let (s, c) = (random_nonce(), random_nonce());
        let p = proof("3333", &s, &c);
        assert!(verify("3333", &s, &c, &p));
        assert!(!verify("3334", &s, &c, &p));
        assert!(!verify("3333", &c, &s, &p));
        assert!(!verify("3333", &s, &c, &p[..31]));
    }

    #[test]
    fn keys_differ_by_direction_and_by_nonce() {
        let (s, c) = (random_nonce(), random_nonce());
        let (a, b) = session_keys("pw", &s, &c);
        assert_ne!(a, b);
        let (a2, _) = session_keys("pw", &random_nonce(), &c);
        assert_ne!(a, a2);
    }
}
