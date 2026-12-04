//! Windows 구현.

mod audio;
mod capture;
mod clipboard;
mod cursor;
mod display;
mod encoder;
mod input;
mod mdns;
mod mf;
mod pipeline;
mod sys;
mod ui;

use crate::backend::*;
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::Arc;

/// 창에서 바꿀 수 있는 설정 중 세션이 바로 읽어야 하는 값
pub struct Options {
    pub auto_resolution: AtomicBool,
    pub command_like_ctrl: AtomicBool,
    pub keep_awake: AtomicBool,
}

/// 클립보드 소유자로 쓰는 창 (메시지를 처리하는 창이어야 다른 앱이 멈추지 않는다)
pub static MAIN_WINDOW: AtomicIsize = AtomicIsize::new(0);

pub struct WinBackend {
    name: String,
    pub options: Arc<Options>,
    display: Arc<display::DisplayManager>,
    power: sys::PowerGuard,
    advertiser: mdns::Advertiser,
    connected: AtomicBool,
}

impl WinBackend {
    pub fn new(options: Arc<Options>) -> WinBackend {
        WinBackend {
            name: sys::computer_name(),
            power: sys::PowerGuard::new(),
            options,
            display: Arc::new(display::DisplayManager::new()),
            advertiser: mdns::Advertiser::new(),
            connected: AtomicBool::new(false),
        }
    }

    /// 창에서 잠자기 방지를 바꿨을 때
    pub fn refresh_power(&self) {
        self.update_power(self.connected.load(Ordering::Relaxed));
    }

    fn update_power(&self, connected: bool) {
        // 연결 중에는 화면도 꺼지지 않게 (꺼지면 캡처가 멈춘다)
        let keep = self.options.keep_awake.load(Ordering::Relaxed);
        self.power.update(keep || connected, connected);
    }
}

impl Backend for WinBackend {
    fn host_name(&self) -> String {
        self.name.clone()
    }

    fn make_pipeline(&self) -> Result<Box<dyn VideoPipeline>, String> {
        Ok(Box::new(pipeline::WinPipeline::new(self.options.clone(), self.display.clone())?))
    }

    fn make_input(&self, bounds: SharedBounds) -> Box<dyn InputSink> {
        Box::new(input::WinInput::new(bounds, self.options.clone()))
    }

    fn make_cursor_source(&self) -> Box<dyn CursorSource> {
        Box::new(cursor::WinCursor::new())
    }

    fn make_clipboard(&self) -> Box<dyn ClipboardSync> {
        Box::new(clipboard::WinClipboard::new())
    }

    fn run_audio(&self, stop: Arc<AtomicBool>, enabled: Arc<AtomicBool>, sink: AudioSink) {
        audio::run(stop, enabled, sink);
    }

    fn session_activity(&self, connected: bool) {
        self.connected.store(connected, Ordering::Relaxed);
        self.update_power(connected);
        sys::set_precise_timers(connected);
    }

    fn restore_display(&self) {
        self.display.restore();
    }

    fn advertise(&self, port: u16) {
        self.advertiser.start(&self.name, port);
    }

    fn stop_advertising(&self) {
        self.advertiser.stop();
    }
}

pub fn run_app() {
    ui::run();
}
