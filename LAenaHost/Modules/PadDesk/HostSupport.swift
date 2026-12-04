import AppKit
import ApplicationServices
import SystemConfiguration
import ServiceManagement
import IOKit.pwr_mgt

/// 권한(화면 기록 / 손쉬운 사용) 확인과 요청
enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    private static func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}

enum HostInfo {
    /// '시스템 설정 > 일반 > 공유'의 컴퓨터 이름 (Host.current()는 DNS 조회로 느릴 수 있어 사용 안 함)
    static var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    /// iPad에서 직접 입력할 수 있도록 이 Mac의 IPv4 주소 목록
    static func ipv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            if let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254") { result.append(ip) }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }
}

extension HostInfo {
    /// 주소를 "집 네트워크"와 "Tailscale(원격)"으로 나눔. Tailscale은 100.64.0.0/10 대역
    static func addressGroups() -> (local: [String], tailscale: [String]) {
        var local: [String] = []
        var tailscale: [String] = []
        for ip in ipv4Addresses() {
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
                tailscale.append(ip)
            } else {
                local.append(ip)
            }
        }
        return (local, tailscale)
    }
}

/// 잠자기 방지. system: Mac이 잠들지 않게 (원격 접속 대기), display: 화면이 꺼지지 않게 (연결 중 캡처 유지)
final class SleepGuard {
    private var systemAssertion: IOPMAssertionID = 0
    private var displayAssertion: IOPMAssertionID = 0

    func update(preventSystemSleep: Bool, preventDisplaySleep: Bool) {
        set(&systemAssertion, enabled: preventSystemSleep, type: "PreventUserIdleSystemSleep",
            reason: "PadDesk: 원격 접속 대기")
        set(&displayAssertion, enabled: preventDisplaySleep, type: "PreventUserIdleDisplaySleep",
            reason: "PadDesk: iPad에 화면 전송 중")
    }

    private func set(_ id: inout IOPMAssertionID, enabled: Bool, type: String, reason: String) {
        if enabled, id == 0 {
            var newID: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           reason as CFString, &newID) == kIOReturnSuccess {
                id = newID
            }
        } else if !enabled, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }

    deinit {
        update(preventSystemSleep: false, preventDisplaySleep: false)
    }
}

enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("PadDesk login item error: \(error)")
        }
    }
}
