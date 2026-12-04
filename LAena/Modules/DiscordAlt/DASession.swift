import Foundation
import Security

/// 로그인 정보: 토큰과, 로그인할 때 웹 클라이언트가 실제로 보낸 클라이언트 정보.
/// 웹 클라이언트가 보낸 값을 그대로 다시 써서, 이 앱의 요청이 공식 웹 클라이언트와 같은 모양이 되게 합니다.
struct DASession: Equatable {
    var token: String
    /// `X-Super-Properties` 헤더 (base64 JSON)
    var superProperties: String?
    var userAgent: String

    /// 웹뷰에서 못 가져왔을 때 쓰는 값 (iPad Safari가 데스크톱 모드로 보내는 것과 같은 모양)
    static let fallbackUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// 게이트웨이 Identify의 `properties`
    var properties: [String: Any] {
        if let superProperties,
           let data = Data(base64Encoded: superProperties),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        return [
            "os": "Mac OS X",
            "browser": "Safari",
            "device": "",
            "system_locale": "ko-KR",
            "browser_user_agent": userAgent,
            "browser_version": "18.0",
            "os_version": "10.15.7",
            "referrer": "",
            "referring_domain": "",
            "release_channel": "stable",
        ]
    }

    // MARK: 키체인

    private static let service = "LAena.DiscordAlt"

    static func load() -> DASession? {
        guard let token = DAKeychain.load(service: service, account: "token") else { return nil }
        return DASession(token: token,
                         superProperties: DAKeychain.load(service: service, account: "superProperties"),
                         userAgent: DAKeychain.load(service: service, account: "userAgent") ?? fallbackUserAgent)
    }

    func save() {
        DAKeychain.save(token, service: Self.service, account: "token")
        DAKeychain.save(userAgent, service: Self.service, account: "userAgent")
        if let superProperties {
            DAKeychain.save(superProperties, service: Self.service, account: "superProperties")
        } else {
            DAKeychain.delete(service: Self.service, account: "superProperties")
        }
    }

    static func clear() {
        for account in ["token", "superProperties", "userAgent"] {
            DAKeychain.delete(service: service, account: account)
        }
    }
}

enum DAKeychain {
    static func load(service: String, account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String, service: String, account: String) {
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let data = Data(value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData] = data
            add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func delete(service: String, account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
