import Foundation
import Security

/// 로그인 정보: 토큰과, 로그인할 때 웹 클라이언트가 실제로 보낸 클라이언트 정보.
/// 웹 클라이언트가 보낸 값을 그대로 다시 써서, 이 앱의 요청이 공식 웹 클라이언트와 같은 모양이 되게 합니다.
struct DASession: Equatable, Codable {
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

// MARK: - 여러 계정

/// 저장해 둔 계정 하나 (화면에 보일 정보만. 토큰은 키체인에 따로)
struct DAAccount: Codable, Identifiable, Equatable {
    var user: DAUser
    var id: String { user.id }
}

/// 여러 계정을 저장하고 고릅니다. 한 번에 하나만 접속하고, 바꾸면 그 계정으로 다시 접속합니다.
enum DAAccounts {
    private static let service = "LAena.DiscordAlt.accounts"
    private static let listKey = "discordAlt.accounts"
    private static let currentKey = "discordAlt.currentAccount"

    static func list() -> [DAAccount] {
        guard let data = UserDefaults.standard.data(forKey: listKey) else { return [] }
        return (try? JSONDecoder().decode([DAAccount].self, from: data)) ?? []
    }

    static func saveList(_ accounts: [DAAccount]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: listKey)
    }

    static var currentID: String? {
        get { UserDefaults.standard.string(forKey: currentKey) }
        set { UserDefaults.standard.set(newValue, forKey: currentKey) }
    }

    static func session(for id: String) -> DASession? {
        guard let text = DAKeychain.load(service: service, account: id) else { return nil }
        return try? JSONDecoder().decode(DASession.self, from: Data(text.utf8))
    }

    static func store(_ session: DASession, for id: String) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        DAKeychain.save(String(decoding: data, as: UTF8.self), service: service, account: id)
    }

    static func removeSession(for id: String) {
        DAKeychain.delete(service: service, account: id)
    }

    /// 계정마다 따로 두는 설정의 키 (열어 둔 탭·내 상태 등)
    static func key(_ base: String, for id: String?) -> String {
        id.map { "\(base).\($0)" } ?? base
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
