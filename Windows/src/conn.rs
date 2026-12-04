//! TCP 위에 [길이][타입][페이로드] 프레이밍과 ChaCha20-Poly1305 암호화를 얹는다
//! (Shared/MessageConnection.swift와 동일한 동작).
//!
//! 송신은 전용 스레드가 순서대로 암호화해 보낸다. 네트워크가 막혀도 호출한 쪽(입력 처리, 캡처)이
//! 멈추지 않게 하기 위해서다. 수신은 세션 스레드에서 블로킹으로 읽는다.

use crate::protocol::{kind, HEADER_SIZE, MAX_PAYLOAD};
use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::Arc;

const TAG_SIZE: usize = 16;
/// 인증 전에 받아줄 최대 페이로드. 비밀번호를 모르는 쪽이 메모리를 잡아먹지 못하게 한다
const MAX_PREAUTH_PAYLOAD: usize = 1024;

fn nonce(counter: u64) -> [u8; 12] {
    let mut n = [0u8; 12];
    n[4..].copy_from_slice(&counter.to_be_bytes());
    n
}

enum Outgoing {
    Frame { kind: u8, payload: Vec<u8> },
    EnableEncryption([u8; 32]),
}

/// 어느 스레드에서든 메시지를 보낼 수 있는 핸들
#[derive(Clone)]
pub struct Conn {
    tx: Sender<Outgoing>,
    stream: Arc<TcpStream>,
    queued: Arc<AtomicUsize>,
    closed: Arc<AtomicBool>,
}

impl Conn {
    pub fn send(&self, (t, payload): (u8, Vec<u8>)) {
        if self.closed.load(Ordering::Relaxed) {
            return;
        }
        self.queued.fetch_add(payload.len(), Ordering::Relaxed);
        let _ = self.tx.send(Outgoing::Frame { kind: t, payload });
    }

    /// 아직 소켓에 넘기지 못한 바이트 수 (소리처럼 버려도 되는 데이터를 거를 때 사용)
    pub fn queued_bytes(&self) -> usize {
        self.queued.load(Ordering::Relaxed)
    }

    /// 이후 보내는 메시지부터 암호화 (이미 큐에 있는 메시지는 평문으로 먼저 나간다)
    pub fn enable_send_encryption(&self, key: [u8; 32]) {
        let _ = self.tx.send(Outgoing::EnableEncryption(key));
    }

    pub fn close(&self) {
        self.closed.store(true, Ordering::Relaxed);
        let _ = self.stream.shutdown(Shutdown::Both);
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Relaxed)
    }
}

/// 세션 스레드 전용 수신기
pub struct ConnReader {
    stream: Arc<TcpStream>,
    cipher: Option<ChaCha20Poly1305>,
    counter: u64,
}

pub fn start(stream: TcpStream) -> (Conn, ConnReader) {
    let stream = Arc::new(stream);
    let (tx, rx) = channel::<Outgoing>();
    let queued = Arc::new(AtomicUsize::new(0));
    let closed = Arc::new(AtomicBool::new(false));
    let conn = Conn { tx, stream: stream.clone(), queued: queued.clone(), closed: closed.clone() };

    let writer_stream = stream.clone();
    std::thread::Builder::new()
        .name("paddesk-send".into())
        .spawn(move || {
            let mut sock: &TcpStream = &writer_stream;
            let mut cipher: Option<ChaCha20Poly1305> = None;
            let mut counter: u64 = 0;
            for item in rx {
                match item {
                    Outgoing::EnableEncryption(key) => {
                        cipher = Some(ChaCha20Poly1305::new(Key::from_slice(&key)));
                        counter = 0;
                    }
                    Outgoing::Frame { kind: t, payload } => {
                        let plain_len = payload.len();
                        let body = match &cipher {
                            Some(c) if !kind::is_auth(t) => {
                                let n = nonce(counter);
                                counter = counter.wrapping_add(1);
                                match c.encrypt(Nonce::from_slice(&n), payload.as_slice()) {
                                    Ok(sealed) => sealed, // ciphertext + tag
                                    Err(_) => break,
                                }
                            }
                            _ => payload,
                        };
                        // 헤더와 본문을 한 번에 써서 작은 패킷이 따로 나가지 않게 한다
                        let mut frame = Vec::with_capacity(HEADER_SIZE + body.len());
                        frame.extend_from_slice(&(body.len() as u32).to_be_bytes());
                        frame.push(t);
                        frame.extend_from_slice(&body);
                        let result = sock.write_all(&frame);
                        queued.fetch_sub(plain_len, Ordering::Relaxed);
                        if result.is_err() {
                            break;
                        }
                    }
                }
            }
            closed.store(true, Ordering::Relaxed);
            let _ = writer_stream.shutdown(Shutdown::Both);
        })
        .expect("송신 스레드를 만들 수 없습니다");

    (conn, ConnReader { stream, cipher: None, counter: 0 })
}

impl ConnReader {
    /// 다음 메시지. 인증 전의 일반 메시지는 건너뛴다 (호스트 쪽 보안)
    pub fn next(&mut self) -> io::Result<(u8, Vec<u8>)> {
        loop {
            let mut sock: &TcpStream = &self.stream;
            let mut header = [0u8; HEADER_SIZE];
            sock.read_exact(&mut header)?;
            let length = u32::from_be_bytes([header[0], header[1], header[2], header[3]]) as usize;
            let t = header[4];
            let limit = if self.cipher.is_some() { MAX_PAYLOAD } else { MAX_PREAUTH_PAYLOAD };
            if length > limit {
                return Err(io::Error::new(io::ErrorKind::InvalidData, "메시지가 너무 깁니다"));
            }
            let mut payload = vec![0u8; length];
            sock.read_exact(&mut payload)?;

            if kind::is_auth(t) {
                return Ok((t, payload));
            }
            match &self.cipher {
                Some(c) => {
                    if payload.len() < TAG_SIZE {
                        return Err(io::Error::new(io::ErrorKind::InvalidData, "암호문이 너무 짧습니다"));
                    }
                    let n = nonce(self.counter);
                    let plain = c.decrypt(Nonce::from_slice(&n), payload.as_slice()).map_err(|_| {
                        io::Error::new(io::ErrorKind::InvalidData, "복호화 실패 (변조되었거나 키 불일치)")
                    })?;
                    self.counter = self.counter.wrapping_add(1);
                    return Ok((t, plain));
                }
                None => continue, // 인증 전 일반 메시지는 무시
            }
        }
    }

    /// 메시지 처리 중(세션 스레드)에 호출해야 다음 메시지부터 정확히 적용된다
    pub fn enable_encryption(&mut self, key: [u8; 32]) {
        self.cipher = Some(ChaCha20Poly1305::new(Key::from_slice(&key)));
        self.counter = 0;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nonce_is_four_zero_bytes_then_big_endian_counter() {
        assert_eq!(nonce(1), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]);
        assert_eq!(nonce(0x0102), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]);
    }
}
