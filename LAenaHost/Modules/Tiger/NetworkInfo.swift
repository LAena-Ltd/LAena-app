import Foundation
import Network

enum NetworkInfo {
    /// 이 Mac의 IPv4 주소들 (Wi‑Fi / 이더넷)
    static func ipv4Addresses() -> [String] {
        interfaceAddresses().compactMap { address in
            guard address.family == AF_INET, !address.name.hasPrefix("lo") else { return nil }
            return address.text
        }
    }

    /// 같은 네트워크에서 온 연결인지 판단합니다.
    /// 사설 IPv4, 루프백, 링크 로컬, ULA, 그리고 이 Mac과 같은 /64에 있는 IPv6만 허용합니다.
    static func isLocalNetwork(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return isPrivate(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address):
            if address.isLoopback || address.isLinkLocal { return true }
            if let v4 = address.asIPv4 { return isPrivate(ipv4: [UInt8](v4.rawValue)) }
            let bytes = [UInt8](address.rawValue)
            if bytes.first.map({ $0 & 0xFE == 0xFC }) == true { return true } // fc00::/7
            let prefix = Array(bytes.prefix(8))
            return interfaceAddresses().contains { $0.family == AF_INET6 && Array($0.bytes.prefix(8)) == prefix }
        default:
            return false
        }
    }

    /// Tailscale 주소(100.64.0.0/10)에서 온 연결인지
    static func isTailscale(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        let bytes: [UInt8]
        switch host {
        case .ipv4(let address): bytes = [UInt8](address.rawValue)
        case .ipv6(let address): bytes = address.asIPv4.map { [UInt8]($0.rawValue) } ?? []
        default: return false
        }
        return bytes.count == 4 && bytes[0] == 100 && (64...127).contains(bytes[1])
    }

    private static func isPrivate(ipv4 b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        return b[0] == 10
            || b[0] == 127
            || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168)
            || (b[0] == 169 && b[1] == 254)
    }

    private struct InterfaceAddress {
        let name: String
        let family: Int32
        let bytes: [UInt8]
        let text: String
    }

    private static func interfaceAddresses() -> [InterfaceAddress] {
        var result: [InterfaceAddress] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = pointer.pointee
            guard let addr = ifa.ifa_addr else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0 else { continue }
            let family = Int32(addr.pointee.sa_family)
            let name = String(cString: ifa.ifa_name)

            if family == AF_INET {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin.sin_addr) { Array($0) }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &sin.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
                result.append(InterfaceAddress(name: name, family: family, bytes: bytes, text: String(cString: buffer)))
            } else if family == AF_INET6 {
                var sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                inet_ntop(AF_INET6, &sin6.sin6_addr, &buffer, socklen_t(INET6_ADDRSTRLEN))
                result.append(InterfaceAddress(name: name, family: family, bytes: bytes, text: String(cString: buffer)))
            }
        }
        return result
    }
}
