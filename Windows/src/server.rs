//! 연결을 받는 서버 (Host/HostServer.swift에 대응).
//! 동시에 한 대만 연결한다. 새 연결이 인증되면 이전 연결을 끝낸다.

use crate::backend::Backend;
use crate::conn::Conn;
use crate::protocol::{DisplayMode, DEFAULT_PORT};
use crate::session::{self, Finished};
use socket2::{Domain, Protocol, Socket, Type};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::thread;
use std::time::{Duration, Instant};

const MAX_PENDING: usize = 4;
const DISPLAY_RESTORE_DELAY: Duration = Duration::from_secs(8);

#[derive(Clone, Debug, PartialEq)]
pub enum ListenerState {
    Starting,
    Listening(u16),
    Failed(String),
}

#[derive(Clone, Debug, PartialEq)]
pub struct SessionStatus {
    pub device: String,
    pub mode: DisplayMode,
    pub stream_w: u32,
    pub stream_h: u32,
    pub fps: u32,
    pub mbps: f64,
    pub encoder: String,
}

struct Active {
    id: u64,
    conn: Conn,
    finished: Arc<Finished>,
    device: String,
    status: Option<SessionStatus>,
}

/// 비밀번호를 계속 틀리면 시도 간격을 늘린다. 6자리 숫자 비밀번호를 맞혀보기 어렵게 하기 위함
#[derive(Default)]
struct AuthThrottle {
    failures: u32,
    next_allowed: Option<Instant>,
}

pub struct Server {
    backend: Arc<dyn Backend>,
    password: RwLock<String>,
    sync_clipboard: AtomicBool,
    listener: Mutex<ListenerState>,
    active: Mutex<Option<Active>>,
    activation: Mutex<()>,
    next_id: AtomicU64,
    pending: AtomicUsize,
    throttle: Mutex<AuthThrottle>,
    restore_generation: AtomicU64,
}

impl Server {
    pub fn new(backend: Arc<dyn Backend>, password: String, sync_clipboard: bool) -> Arc<Server> {
        Arc::new(Server {
            backend,
            password: RwLock::new(password),
            sync_clipboard: AtomicBool::new(sync_clipboard),
            listener: Mutex::new(ListenerState::Starting),
            active: Mutex::new(None),
            activation: Mutex::new(()),
            next_id: AtomicU64::new(1),
            pending: AtomicUsize::new(0),
            throttle: Mutex::new(AuthThrottle::default()),
            restore_generation: AtomicU64::new(0),
        })
    }

    pub fn backend(&self) -> Arc<dyn Backend> {
        self.backend.clone()
    }

    pub fn password(&self) -> String {
        self.password.read().unwrap().clone()
    }

    /// 새 비밀번호로 다시 접속하도록 현재 연결을 끊는다
    pub fn set_password(&self, password: String) {
        *self.password.write().unwrap() = password;
        self.disconnect_client();
    }

    pub fn sync_clipboard(&self) -> bool {
        self.sync_clipboard.load(Ordering::Relaxed)
    }

    pub fn set_sync_clipboard(&self, on: bool) {
        self.sync_clipboard.store(on, Ordering::Relaxed);
    }

    pub fn listener_state(&self) -> ListenerState {
        self.listener.lock().unwrap().clone()
    }

    pub fn connected_device(&self) -> Option<(String, Option<SessionStatus>)> {
        self.active.lock().unwrap().as_ref().map(|a| (a.device.clone(), a.status.clone()))
    }

    pub fn disconnect_client(&self) {
        if let Some(a) = self.active.lock().unwrap().as_ref() {
            a.conn.close();
        }
    }

    /// 프로그램을 끝내기 전에 세션을 정리하고 해상도를 되돌린다
    pub fn shutdown(&self) {
        let finished = {
            let guard = self.active.lock().unwrap();
            guard.as_ref().map(|a| {
                a.conn.close();
                a.finished.clone()
            })
        };
        if let Some(f) = finished {
            f.wait(Duration::from_secs(3));
        }
        self.backend.restore_display();
        self.backend.stop_advertising();
    }

    // ── 인증 시도 제한 ──

    pub fn throttle_auth_attempt(&self) {
        let wait = {
            let t = self.throttle.lock().unwrap();
            t.next_allowed.and_then(|n| n.checked_duration_since(Instant::now()))
        };
        if let Some(d) = wait {
            thread::sleep(d);
        }
    }

    pub fn auth_succeeded(&self) {
        *self.throttle.lock().unwrap() = AuthThrottle::default();
    }

    pub fn auth_failed(&self) {
        let mut t = self.throttle.lock().unwrap();
        t.failures = t.failures.saturating_add(1);
        if t.failures >= 5 {
            let secs = (1u64 << (t.failures - 5).min(4)).min(10);
            t.next_allowed = Some(Instant::now() + Duration::from_secs(secs));
        }
    }

    // ── 세션 수명 ──

    pub fn activate(&self, id: u64, conn: Conn, finished: Arc<Finished>, device: &str) {
        let _one_at_a_time = self.activation.lock().unwrap();
        self.restore_generation.fetch_add(1, Ordering::SeqCst); // 예약된 해상도 복원 취소
        let old = self.active.lock().unwrap().take();
        if let Some(old) = old {
            crate::logln!("이전 세션 {}을 끝냅니다", old.id);
            old.conn.close();
            old.finished.wait(Duration::from_secs(5));
        }
        *self.active.lock().unwrap() =
            Some(Active { id, conn, finished, device: device.to_string(), status: None });
        self.backend.session_activity(true);
    }

    pub fn update_session_status(&self, id: u64, status: SessionStatus) {
        if let Some(a) = self.active.lock().unwrap().as_mut() {
            if a.id == id {
                a.status = Some(status);
            }
        }
    }

    pub fn session_ended(self: &Arc<Self>, id: u64) {
        let mut guard = self.active.lock().unwrap();
        if guard.as_ref().map(|a| a.id) != Some(id) {
            return;
        }
        *guard = None;
        drop(guard);
        self.backend.session_activity(false);
        // iPad 앱이 잠깐 백그라운드로 갔다 오는 경우 창 배치가 흐트러지지 않도록 잠시 유지
        let gen = self.restore_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let server = self.clone();
        thread::spawn(move || {
            thread::sleep(DISPLAY_RESTORE_DELAY);
            if server.restore_generation.load(Ordering::SeqCst) == gen {
                server.backend.restore_display();
            }
        });
    }

    // ── 리스너 ──

    pub fn start(self: &Arc<Self>) {
        let server = self.clone();
        thread::Builder::new()
            .name("paddesk-listener".into())
            .spawn(move || server.listen_loop())
            .expect("리스너 스레드를 만들 수 없습니다");
    }

    fn listen_loop(self: Arc<Self>) {
        loop {
            match bind_listener() {
                Ok((listener, port)) => {
                    crate::logln!("포트 {port}에서 대기 중");
                    *self.listener.lock().unwrap() = ListenerState::Listening(port);
                    // 광고 등록은 몇 초 걸릴 수 있으므로 접속 받기를 막지 않게 따로 한다
                    let backend = self.backend.clone();
                    thread::spawn(move || backend.advertise(port));
                    self.accept_loop(listener);
                }
                Err(e) => {
                    crate::logln!("리스너 실패: {e}");
                    *self.listener.lock().unwrap() = ListenerState::Failed(e.to_string());
                }
            }
            thread::sleep(Duration::from_secs(3));
        }
    }

    fn accept_loop(self: &Arc<Self>, listener: TcpListener) {
        loop {
            let stream = match listener.accept() {
                Ok((s, addr)) => {
                    crate::logln!("{addr}에서 접속");
                    s
                }
                Err(e) => {
                    crate::logln!("accept 실패: {e}");
                    *self.listener.lock().unwrap() = ListenerState::Failed(e.to_string());
                    return;
                }
            };
            // 인증 전 연결 수를 제한 (잘못된 접속 시도가 현재 연결을 방해하지 않게)
            if self.pending.load(Ordering::SeqCst) >= MAX_PENDING {
                continue;
            }
            self.pending.fetch_add(1, Ordering::SeqCst);
            let server = self.clone();
            let id = self.next_id.fetch_add(1, Ordering::SeqCst);
            let _ = thread::Builder::new().name(format!("paddesk-session-{id}")).spawn(move || {
                let token = PendingToken { server: server.clone(), held: true };
                session::run(stream, server, id, token);
            });
        }
    }
}

/// 인증 전 연결 한 건. hello를 받거나 연결이 끝나면 대기 수에서 빠진다
pub struct PendingToken {
    server: Arc<Server>,
    held: bool,
}

impl PendingToken {
    pub fn release(&mut self) {
        if self.held {
            self.held = false;
            self.server.pending.fetch_sub(1, Ordering::SeqCst);
        }
    }
}

impl Drop for PendingToken {
    fn drop(&mut self) {
        self.release();
    }
}

fn make_socket(addr: SocketAddr) -> std::io::Result<TcpListener> {
    let domain = if addr.is_ipv6() { Domain::IPV6 } else { Domain::IPV4 };
    let socket = Socket::new(domain, Type::STREAM, Some(Protocol::TCP))?;
    if addr.is_ipv6() {
        socket.set_only_v6(false)?; // IPv4도 함께 받음
    }
    // Windows에서 이 옵션은 포트를 가로챌 수 있게 하므로 켜지 않는다
    #[cfg(unix)]
    socket.set_reuse_address(true)?;
    socket.bind(&addr.into())?;
    socket.listen(16)?;
    Ok(socket.into())
}

/// 50505가 사용 중이면 임의 포트 (Bonjour로 자동 발견됨)
fn bind_listener() -> std::io::Result<(TcpListener, u16)> {
    let v6 = |port| SocketAddr::from((Ipv6Addr::UNSPECIFIED, port));
    let v4 = |port| SocketAddr::from((Ipv4Addr::UNSPECIFIED, port));
    // 방금 끝난 이전 실행이 포트를 잠깐 잡고 있을 수 있다. 주소를 직접 입력한 iPad가 계속 접속되도록 잠시 기다린다
    let mut default_port = make_socket(v6(DEFAULT_PORT)).or_else(|_| make_socket(v4(DEFAULT_PORT)));
    for _ in 0..12 {
        if default_port.is_ok() {
            break;
        }
        thread::sleep(Duration::from_millis(250));
        default_port = make_socket(v6(DEFAULT_PORT)).or_else(|_| make_socket(v4(DEFAULT_PORT)));
    }
    let listener = default_port.or_else(|_| make_socket(v6(0))).or_else(|_| make_socket(v4(0)))?;
    let port = listener.local_addr()?.port();
    Ok((listener, port))
}

/// 주소를 "집 네트워크"와 "Tailscale(원격)"으로 나눈다. Tailscale은 100.64.0.0/10 대역
pub fn address_groups() -> (Vec<String>, Vec<String>) {
    let mut local = Vec::new();
    let mut tailscale = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for i in ifaces {
            if i.is_loopback() {
                continue;
            }
            if let std::net::IpAddr::V4(ip) = i.ip() {
                let o = ip.octets();
                if o[0] == 169 && o[1] == 254 {
                    continue;
                }
                if o[0] == 100 && (64..=127).contains(&o[1]) {
                    tailscale.push(ip.to_string());
                } else {
                    local.push(ip.to_string());
                }
            }
        }
    }
    (local, tailscale)
}
