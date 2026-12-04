//! Bonjour 광고. iPad 앱이 `_paddesk._tcp`를 찾아 목록에 보여준다.
//! - Windows 내장 mDNS(DnsServiceRegister): 별도 방화벽 규칙 없이 동작 (Windows 10 1809 이상)
//! - mdns-sd(순수 Rust 구현): 내장 기능이 없거나 동작하지 않는 PC를 위한 보험. 같은 이름·주소로 함께 알린다
//! 둘 다 안 되더라도 iPad에서 IP 주소를 직접 입력하면 접속할 수 있다.

use crate::protocol::SERVICE_TYPE;
use mdns_sd::{ServiceDaemon, ServiceInfo};
use std::sync::mpsc::{channel, Sender};
use std::sync::Mutex;
use std::time::Duration;
use windows::core::{s, w, PCWSTR};
use windows::Win32::Foundation::HANDLE;
use windows::Win32::NetworkManagement::Dns::*;
use windows::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};

const DNS_REQUEST_PENDING: u32 = 9506;
const DNS_QUERY_REQUEST_VERSION1: u32 = 1;

type ConstructInstanceFn = unsafe extern "system" fn(
    PCWSTR,
    PCWSTR,
    *const u32,
    *const IP6_ADDRESS,
    u16,
    u16,
    u16,
    u32,
    *const PCWSTR,
    *const PCWSTR,
) -> *mut DNS_SERVICE_INSTANCE;
type RegisterFn = unsafe extern "system" fn(*const DNS_SERVICE_REGISTER_REQUEST, *mut DNS_SERVICE_CANCEL) -> u32;
type DeregisterFn = unsafe extern "system" fn(*const DNS_SERVICE_REGISTER_REQUEST, *mut DNS_SERVICE_CANCEL) -> u32;

/// 내장 mDNS 등록 정보. 이름 문자열과 instance는 등록이 끝날 때까지 살아 있어야 한다
struct NativeRegistration {
    request: DNS_SERVICE_REGISTER_REQUEST,
    deregister: DeregisterFn,
    _name: Vec<u16>,
    _host: Vec<u16>,
}

// request 안의 포인터는 이 구조체가 소유한 메모리와 시스템이 준 instance만 가리킨다
unsafe impl Send for NativeRegistration {}

struct Daemons {
    native: Option<NativeRegistration>,
    fallback: Option<(ServiceDaemon, String)>,
}

pub struct Advertiser {
    running: Mutex<Option<Daemons>>,
}

unsafe extern "system" fn register_done(status: u32, context: *const core::ffi::c_void, _instance: *const DNS_SERVICE_INSTANCE) {
    unsafe {
        // context는 register_native가 넘긴 Box<Sender>
        let tx = Box::from_raw(context as *mut Sender<u32>);
        let _ = tx.send(status);
    }
}

/// 내장 mDNS로 등록하고 결과를 기다린다
fn register_native(instance_name: &str, host: &str, port: u16) -> Result<NativeRegistration, String> {
    unsafe {
        let module = LoadLibraryW(w!("dnsapi.dll")).map_err(|e| e.to_string())?;
        let construct = GetProcAddress(module, s!("DnsServiceConstructInstance")).ok_or("이 Windows에는 내장 mDNS가 없습니다")?;
        let register = GetProcAddress(module, s!("DnsServiceRegister")).ok_or("이 Windows에는 내장 mDNS가 없습니다")?;
        let deregister = GetProcAddress(module, s!("DnsServiceDeRegister")).ok_or("이 Windows에는 내장 mDNS가 없습니다")?;
        let construct: ConstructInstanceFn = std::mem::transmute(construct);
        let register: RegisterFn = std::mem::transmute(register);
        let deregister: DeregisterFn = std::mem::transmute(deregister);

        let full: Vec<u16> = format!("{instance_name}.{SERVICE_TYPE}.local").encode_utf16().chain([0]).collect();
        let host_name: Vec<u16> = format!("{host}.local").encode_utf16().chain([0]).collect();
        let instance = construct(
            PCWSTR(full.as_ptr()),
            PCWSTR(host_name.as_ptr()),
            std::ptr::null(),
            std::ptr::null(),
            port,
            0,
            0,
            0,
            std::ptr::null(),
            std::ptr::null(),
        );
        if instance.is_null() {
            return Err("서비스 정보를 만들 수 없습니다".into());
        }
        let (tx, rx) = channel::<u32>();
        let context = Box::into_raw(Box::new(tx));
        let request = DNS_SERVICE_REGISTER_REQUEST {
            Version: DNS_QUERY_REQUEST_VERSION1,
            InterfaceIndex: 0,
            pServiceInstance: instance,
            pRegisterCompletionCallback: Some(register_done),
            pQueryContext: context as *mut _,
            hCredentials: HANDLE::default(),
            unicastEnabled: false.into(),
        };
        let mut cancel = DNS_SERVICE_CANCEL::default();
        let status = register(&request, &mut cancel);
        if status != DNS_REQUEST_PENDING {
            // 콜백이 불리지 않는다
            drop(Box::from_raw(context));
            return Err(format!("DnsServiceRegister 실패 ({status})"));
        }
        let registration = NativeRegistration { request, deregister, _name: full, _host: host_name };
        match rx.recv_timeout(Duration::from_secs(4)) {
            Ok(0) => Ok(registration),
            Ok(code) => Err(format!("등록 실패 ({code})")),
            Err(_) => {
                // 늦게라도 등록될 수 있으니 정보는 살려 둔다 (콜백이 쓰는 메모리가 사라지지 않게)
                std::mem::forget(registration);
                Err("응답 없음".into())
            }
        }
    }
}

fn register_fallback(name: &str, host: &str, port: u16) -> Result<(ServiceDaemon, String), String> {
    let daemon = ServiceDaemon::new().map_err(|e| e.to_string())?;
    let service_type = format!("{SERVICE_TYPE}.local.");
    let host_name = format!("{host}.local.");
    let info = ServiceInfo::new(&service_type, name, &host_name, "", port, None)
        .map_err(|e| e.to_string())?
        .enable_addr_auto();
    let full_name = info.get_fullname().to_string();
    daemon.register(info).map_err(|e| e.to_string())?;
    Ok((daemon, full_name))
}

/// mDNS 호스트 이름에 쓸 수 있는 글자만 남긴다
fn dns_label(name: &str) -> String {
    let cleaned: String = name.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '-' }).collect();
    let trimmed = cleaned.trim_matches('-');
    if trimmed.is_empty() { "paddesk-host".to_string() } else { trimmed.chars().take(63).collect() }
}

impl Advertiser {
    pub fn new() -> Advertiser {
        Advertiser { running: Mutex::new(None) }
    }

    pub fn start(&self, name: &str, port: u16) {
        let mut guard = self.running.lock().unwrap();
        if guard.is_some() {
            return; // 리스너가 다시 뜬 경우. 같은 포트일 때가 대부분이라 유지
        }
        let host = dns_label(name);
        let native = match register_native(name, &host, port) {
            Ok(r) => {
                crate::logln!("Bonjour 등록 (Windows 내장): {name} 포트 {port}");
                Some(r)
            }
            Err(e) => {
                crate::logln!("Windows 내장 mDNS를 쓸 수 없음: {e}");
                None
            }
        };
        let fallback = match register_fallback(name, &host, port) {
            Ok(d) => {
                crate::logln!("Bonjour 등록 (mdns-sd): {name} 포트 {port}");
                Some(d)
            }
            Err(e) => {
                crate::logln!("mdns-sd 등록 실패: {e}");
                None
            }
        };
        *guard = Some(Daemons { native, fallback });
    }

    /// 종료할 때 등록을 풀어 iPad 목록에서 바로 사라지게 한다
    pub fn stop(&self) {
        let Some(daemons) = self.running.lock().unwrap().take() else { return };
        if let Some(native) = daemons.native {
            let (tx, rx) = channel::<u32>();
            let context = Box::into_raw(Box::new(tx));
            let mut request = native.request;
            request.pQueryContext = context as *mut _;
            let mut cancel = DNS_SERVICE_CANCEL::default();
            unsafe {
                let status = (native.deregister)(&request, &mut cancel);
                if status == DNS_REQUEST_PENDING {
                    let _ = rx.recv_timeout(Duration::from_millis(800));
                } else {
                    drop(Box::from_raw(context));
                }
            }
            // 콜백이 늦게 올 수 있으므로 문자열은 해제하지 않는다 (곧 프로세스가 끝난다)
            std::mem::forget(native._name);
            std::mem::forget(native._host);
        }
        if let Some((daemon, full_name)) = daemons.fallback {
            let _ = daemon.unregister(&full_name);
            std::thread::sleep(Duration::from_millis(100));
            let _ = daemon.shutdown();
        }
    }
}
