import Foundation
import Observation

/// 스크립트에 넘길 비밀 값 (봇 토큰·API 키 등).
/// 이름은 UserDefaults, 값은 이 iPad의 키체인에 두고, 스크립트를 실행하는 동안에만 환경 변수로 넣습니다.
@MainActor
@Observable
final class PythonSecrets {
    static let shared = PythonSecrets()

    private(set) var names: [String]

    private static let namesKey = "python.secretNames"

    private init() {
        names = UserDefaults.standard.stringArray(forKey: Self.namesKey) ?? []
    }

    /// 환경 변수 이름으로 쓸 수 있는지 (영문·숫자·밑줄, 숫자로 시작하지 않음)
    static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first == "_" || (first.isASCII && first.isLetter) else { return false }
        return name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    @discardableResult
    func set(_ value: String, for name: String) -> Bool {
        guard Self.isValidName(name), !value.isEmpty,
              KeychainStore.save(value, account: Self.account(name)) else { return false }
        if !names.contains(name) {
            names.append(name)
            names.sort()
            UserDefaults.standard.set(names, forKey: Self.namesKey)
        }
        return true
    }

    func remove(_ name: String) {
        KeychainStore.delete(account: Self.account(name))
        names.removeAll { $0 == name }
        UserDefaults.standard.set(names, forKey: Self.namesKey)
    }

    /// 화면에 보일 앞뒤 몇 글자
    func preview(_ name: String) -> String {
        guard let value = KeychainStore.load(account: Self.account(name)) else { return "없음" }
        guard value.count > 8 else { return String(repeating: "•", count: value.count) }
        return "\(value.prefix(3))…\(value.suffix(3)) · \(value.count)자"
    }

    /// 실행할 때 넘길 환경 변수
    var environment: [String: String] {
        var env: [String: String] = [:]
        for name in names {
            if let value = KeychainStore.load(account: Self.account(name)) { env[name] = value }
        }
        return env
    }

    private static func account(_ name: String) -> String { "python.secret.\(name)" }
}
