// 콘솔 창 없이 실행 (Windows)
#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod annexb;
mod audiofmt;
mod auth;
mod backend;
mod config;
mod conn;
mod cursorimg;
mod flow;
mod keymap;
mod log;
mod modepick;
mod nv12;
mod protocol;
mod server;
mod session;
mod wheel;

#[cfg(windows)]
mod win;

#[cfg(not(windows))]
mod mock;

#[cfg(windows)]
fn main() {
    win::run_app();
}

/// 리눅스: 프로토콜 시험용 호스트
#[cfg(not(windows))]
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let video = args.get(1).cloned().unwrap_or_else(|| "test.h264".into());
    let password = args.get(2).cloned().unwrap_or_else(|| "3333".into());
    let backend = std::sync::Arc::new(mock::MockBackend { video_path: video });
    let server = server::Server::new(backend, password, true);
    server.start();
    println!("EVENT addresses {:?}", server::address_groups());
    loop {
        std::thread::sleep(std::time::Duration::from_secs(1));
        if let Some((device, status)) = server.connected_device() {
            println!("EVENT status {device} {status:?}");
        }
    }
}
