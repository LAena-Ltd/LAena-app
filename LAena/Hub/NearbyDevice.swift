import Foundation

/// 허브의 "주변 기기" 한 줄.
/// 각 모듈이 Bonjour로 찾은 결과를 기기 이름(= 컴퓨터 이름)으로 묶어서 한 기기에 무엇을 할 수 있는지 보여줍니다.
struct NearbyDevice: Identifiable, Hashable {
    let name: String
    var padDesk: ConnectTarget?
    var tiger: DiscoveredHost?

    var id: String { name }

    /// Tiger 서비스가 있으면 Mac. PadDesk만 있으면 Windows PC일 수도 있음
    var symbol: String {
        tiger != nil ? "macmini" : "desktopcomputer"
    }

    var capabilities: [LAenaModule] {
        var result: [LAenaModule] = []
        if padDesk != nil { result.append(.padDesk) }
        if tiger != nil { result.append(.tiger) }
        return result
    }

    static func merge(padDesk: [ConnectTarget], tiger: [DiscoveredHost]) -> [NearbyDevice] {
        var byName: [String: NearbyDevice] = [:]
        for target in padDesk {
            byName[target.name, default: NearbyDevice(name: target.name)].padDesk = target
        }
        // 주소로 직접 넣은 Tiger 기기는 이름이 IP라서 허브에는 Bonjour로 찾은 것만 보여줌
        for host in tiger where host.manualURL == nil {
            byName[host.name, default: NearbyDevice(name: host.name)].tiger = host
        }
        return byName.values.sorted {
            if $0.capabilities.count != $1.capabilities.count {
                return $0.capabilities.count > $1.capabilities.count
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
