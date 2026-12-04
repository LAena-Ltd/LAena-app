//! 설정 파일 읽기/쓰기. 비밀번호는 Windows DPAPI로 암호화한 값을 16진수로 저장한다.

use serde_json::{json, Value};

#[derive(Clone, Debug, PartialEq)]
pub struct Config {
    pub password_protected: Option<String>,
    pub sync_clipboard: bool,
    pub keep_awake: bool,
    pub auto_resolution: bool,
    /// true: ⌘ = Ctrl처럼, false: ⌘ = Windows 키
    pub command_like_ctrl: bool,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            password_protected: None,
            sync_clipboard: true,
            keep_awake: true,
            auto_resolution: true,
            command_like_ctrl: true,
        }
    }
}

impl Config {
    pub fn parse(text: &str) -> Config {
        let mut c = Config::default();
        let Ok(v) = serde_json::from_str::<Value>(text) else { return c };
        c.password_protected = v.get("passwordDpapi").and_then(Value::as_str).map(str::to_string);
        if let Some(b) = v.get("syncClipboard").and_then(Value::as_bool) {
            c.sync_clipboard = b;
        }
        if let Some(b) = v.get("keepAwake").and_then(Value::as_bool) {
            c.keep_awake = b;
        }
        if let Some(b) = v.get("autoResolution").and_then(Value::as_bool) {
            c.auto_resolution = b;
        }
        if let Some(b) = v.get("commandLikeCtrl").and_then(Value::as_bool) {
            c.command_like_ctrl = b;
        }
        c
    }

    pub fn to_text(&self) -> String {
        serde_json::to_string_pretty(&json!({
            "passwordDpapi": self.password_protected,
            "syncClipboard": self.sync_clipboard,
            "keepAwake": self.keep_awake,
            "autoResolution": self.auto_resolution,
            "commandLikeCtrl": self.command_like_ctrl,
        }))
        .unwrap_or_default()
    }
}

pub fn to_hex(data: &[u8]) -> String {
    data.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn from_hex(text: &str) -> Option<Vec<u8>> {
    if text.len() % 2 != 0 {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(text.get(i..i + 2)?, 16).ok())
        .collect()
}

/// 6자리 숫자 비밀번호
pub fn random_password() -> String {
    let mut b = [0u8; 4];
    getrandom::getrandom(&mut b).expect("OS 난수를 읽을 수 없습니다");
    format!("{}", 100_000 + u32::from_le_bytes(b) % 900_000)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip() {
        let c = Config {
            password_protected: Some("abcd".into()),
            sync_clipboard: false,
            keep_awake: false,
            auto_resolution: false,
            command_like_ctrl: false,
        };
        assert_eq!(Config::parse(&c.to_text()), c);
    }

    #[test]
    fn broken_file_gives_defaults() {
        assert_eq!(Config::parse("{{{"), Config::default());
        assert_eq!(Config::parse(""), Config::default());
    }

    #[test]
    fn hex_round_trip_and_rejects_garbage() {
        assert_eq!(from_hex(&to_hex(&[0, 1, 255])).unwrap(), vec![0, 1, 255]);
        assert!(from_hex("abc").is_none());
        assert!(from_hex("zz").is_none());
        assert!(from_hex("가나").is_none());
    }

    #[test]
    fn password_is_six_digits() {
        for _ in 0..100 {
            let p = random_password();
            assert_eq!(p.len(), 6);
            assert!(p.chars().all(|c| c.is_ascii_digit()));
        }
    }
}
