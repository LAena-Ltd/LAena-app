import Foundation
import Observation

/// 스크립트에 넘길 비밀 값 (봇 토큰·API 키 등).
/// 이름은 UserDefaults, 값은 이 iPad의 키체인에 두고, 스크립트를 실행하는 동안에만 환경 변수로 넣습니다.
///
/// 모든 프로젝트가 같이 쓰는 값과 한 프로젝트만 쓰는 값이 있고, 이름이 겹치면 프로젝트 값이 이깁니다.
/// (봇 프로젝트 두 개가 각자 다른 DISCORD_TOKEN을 쓸 수 있게)
@MainActor
@Observable
final class PythonSecrets {
    static let shared = PythonSecrets()

    /// 모든 프로젝트가 쓰는 값의 이름
    private(set) var names: [String]
    /// 프로젝트 id → 그 프로젝트만 쓰는 값의 이름
    private(set) var projectNames: [String: [String]]

    private static let namesKey = "python.secretNames"
    private static let projectNamesKey = "python.projectSecretNames"

    private init() {
        names = UserDefaults.standard.stringArray(forKey: Self.namesKey) ?? []
        projectNames = UserDefaults.standard.dictionary(forKey: Self.projectNamesKey) as? [String: [String]] ?? [:]
    }

    /// 환경 변수 이름으로 쓸 수 있는지 (영문·숫자·밑줄, 숫자로 시작하지 않음)
    static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first == "_" || (first.isASCII && first.isLetter) else { return false }
        return name.allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    /// project가 nil이면 모든 프로젝트 값
    func names(project: String?) -> [String] {
        guard let project else { return names }
        return projectNames[project] ?? []
    }

    /// 이 프로젝트에서 쓸 수 있는 값 수 (겹치는 이름은 하나로)
    func count(project: String?) -> Int {
        Set(names).union(names(project: project)).count
    }

    @discardableResult
    func set(_ value: String, for name: String, project: String?) -> Bool {
        guard Self.isValidName(name), !value.isEmpty,
              KeychainStore.save(value, account: Self.account(name, project: project)) else { return false }
        var list = names(project: project)
        if !list.contains(name) {
            list.append(name)
            list.sort()
            store(list, project: project)
        }
        return true
    }

    func remove(_ name: String, project: String?) {
        KeychainStore.delete(account: Self.account(name, project: project))
        store(names(project: project).filter { $0 != name }, project: project)
    }

    /// 프로젝트를 지울 때 그 프로젝트의 값도 지움
    func removeAll(project: String) {
        for name in names(project: project) {
            KeychainStore.delete(account: Self.account(name, project: project))
        }
        store([], project: project)
    }

    /// 프로젝트를 복제할 때 그 프로젝트의 값도 복사
    func copyAll(from source: String, to target: String) {
        for name in names(project: source) {
            if let value = KeychainStore.load(account: Self.account(name, project: source)) {
                set(value, for: name, project: target)
            }
        }
    }

    /// 화면에 보일 앞뒤 몇 글자
    func preview(_ name: String, project: String?) -> String {
        guard let value = KeychainStore.load(account: Self.account(name, project: project)) else { return "없음" }
        guard value.count > 8 else { return String(repeating: "•", count: value.count) }
        return "\(value.prefix(3))…\(value.suffix(3)) · \(value.count)자"
    }

    /// 실행할 때 넘길 환경 변수 (모든 프로젝트 값 위에 이 프로젝트 값을 덮음)
    func environment(project: String?) -> [String: String] {
        var env: [String: String] = [:]
        for name in names {
            if let value = KeychainStore.load(account: Self.account(name, project: nil)) { env[name] = value }
        }
        if let project {
            for name in names(project: project) {
                if let value = KeychainStore.load(account: Self.account(name, project: project)) { env[name] = value }
            }
        }
        return env
    }

    private func store(_ list: [String], project: String?) {
        if let project {
            projectNames[project] = list.isEmpty ? nil : list
            UserDefaults.standard.set(projectNames, forKey: Self.projectNamesKey)
        } else {
            names = list
            UserDefaults.standard.set(names, forKey: Self.namesKey)
        }
    }

    private static func account(_ name: String, project: String?) -> String {
        if let project { return "python.secret.\(project).\(name)" }
        return "python.secret.\(name)"
    }
}
