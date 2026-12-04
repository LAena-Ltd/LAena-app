//! 문제가 생겼을 때 원인을 볼 수 있는 간단한 파일 로그.

use std::io::Write;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

static FILE: Mutex<Option<std::fs::File>> = Mutex::new(None);

/// 로그 파일을 연다. 지난 실행의 로그는 .old로 하나만 남긴다
pub fn init(path: PathBuf) {
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::rename(&path, path.with_extension("old.log"));
    if let Ok(f) = std::fs::File::create(&path) {
        *FILE.lock().unwrap() = Some(f);
    }
}

pub fn write(line: &str) {
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let t = secs % 86400;
    let text = format!("[{:02}:{:02}:{:02} UTC] {line}\n", t / 3600, t / 60 % 60, t % 60);
    if let Ok(mut guard) = FILE.lock() {
        if let Some(f) = guard.as_mut() {
            let _ = f.write_all(text.as_bytes());
            let _ = f.flush();
            return;
        }
    }
    #[cfg(not(windows))]
    eprint!("{text}");
}

#[macro_export]
macro_rules! logln {
    ($($arg:tt)*) => {
        $crate::log::write(&format!($($arg)*))
    };
}
