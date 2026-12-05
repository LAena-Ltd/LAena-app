import LocalAuthentication
import Observation
import SwiftUI

/// 갤러리 잠금: 들어갈 때 Face ID(또는 Touch ID), 안 되면 기기 암호로 엽니다.
/// LAena가 백그라운드로 가면 다시 잠기고, 고르면 다른 탭으로 옮길 때도 잠깁니다.
@MainActor
@Observable
final class GalleryLock {
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Keys.enabled) }
    }

    /// 다른 탭으로 옮기면 바로 잠그기
    var lockOnLeave: Bool {
        didSet { UserDefaults.standard.set(lockOnLeave, forKey: Keys.lockOnLeave) }
    }

    private(set) var isUnlocked = false
    private(set) var isAuthenticating = false
    private(set) var lastError: String?

    /// 이번 잠금에서 자동으로 Face ID를 한 번 띄웠는지 (취소하면 계속 뜨지 않게)
    private var autoPrompted = false

    private enum Keys {
        static let enabled = "gallery.lockEnabled"
        static let lockOnLeave = "gallery.lockOnLeave"
    }

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        lockOnLeave = UserDefaults.standard.object(forKey: Keys.lockOnLeave) as? Bool ?? true
    }

    var isLocked: Bool { isEnabled && !isUnlocked }

    // MARK: 기기 정보

    enum Method {
        case faceID, touchID, opticID, passcode

        var title: String {
            switch self {
            case .faceID: "Face ID"
            case .touchID: "Touch ID"
            case .opticID: "Optic ID"
            case .passcode: "기기 암호"
            }
        }

        var symbol: String {
            switch self {
            case .faceID: "faceid"
            case .touchID: "touchid"
            case .opticID: "opticid"
            case .passcode: "lock.fill"
            }
        }
    }

    /// 이 기기에서 먼저 쓰는 방법 (생체 인증이 없거나 꺼져 있으면 암호)
    var method: Method {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return .passcode }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return .passcode
        }
    }

    /// 기기에 암호가 설정돼 있어 잠금을 쓸 수 있는지
    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    // MARK: 잠그기·열기

    func lock() {
        guard isEnabled else { return }
        isUnlocked = false
        autoPrompted = false
        lastError = nil
    }

    /// 잠금 화면이 나타났을 때 한 번만 자동으로 묻기
    func promptIfNeeded() {
        guard isLocked, !autoPrompted, !isAuthenticating else { return }
        autoPrompted = true
        Task { await unlock() }
    }

    @discardableResult
    func unlock() async -> Bool {
        guard isLocked else { return true }
        if await authenticate(reason: "갤러리를 엽니다") {
            isUnlocked = true
            return true
        }
        return false
    }

    /// 잠금 켜기: 실제로 인증이 되는지 먼저 확인
    func turnOn() async {
        guard !isEnabled else { return }
        if await authenticate(reason: "갤러리 잠금을 켭니다") {
            isUnlocked = true
            isEnabled = true
        }
    }

    func turnOff() {
        isEnabled = false
        isUnlocked = false
        lastError = nil
    }

    private func authenticate(reason: String) async -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        lastError = nil

        let context = LAContext()
        var problem: NSError?
        // 생체 인증이 안 되면 자동으로 기기 암호로 넘어감
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            lastError = message(for: problem)
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            lastError = message(for: error as NSError)
            return false
        }
    }

    private func message(for error: NSError?) -> String? {
        guard let error, error.domain == LAError.errorDomain else {
            return error?.localizedDescription
        }
        switch LAError.Code(rawValue: error.code) {
        case .userCancel, .systemCancel, .appCancel:
            return nil
        case .passcodeNotSet:
            return "이 기기에 암호가 설정돼 있지 않습니다. 설정 앱 › Face ID 및 암호에서 암호를 먼저 켜 주세요."
        case .biometryLockout:
            return "Face ID가 잠시 잠겼습니다. 기기 암호로 열어 주세요."
        default:
            return error.localizedDescription
        }
    }
}

// MARK: - 잠금 화면

/// 갤러리 화면(과 그 위에 뜬 시트) 위에 덮는 잠금 화면.
/// 잠겨 있거나, 잠금을 켠 상태에서 앱 전환기에 들어가면 그림을 가립니다.
struct GalleryLockCover: ViewModifier {
    @Environment(GalleryLock.self) private var lock
    @Environment(\.scenePhase) private var scenePhase

    private var covered: Bool {
        lock.isLocked || (lock.isEnabled && scenePhase != .active)
    }

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(covered)
            .overlay {
                if covered {
                    GalleryLockedView()
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: covered)
    }
}

extension View {
    /// 갤러리 잠금으로 가리기
    func galleryLockCover() -> some View {
        modifier(GalleryLockCover())
    }
}

private struct GalleryLockedView: View {
    @Environment(GalleryLock.self) private var lock
    @Environment(LAenaRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let method = lock.method
        ZStack {
            // 스크롤 영역이 안전 영역 밖(아래 홈 막대 쪽)까지 그려지므로 끝까지 덮음
            Rectangle()
                .fill(.background)
                .ignoresSafeArea()
            Rectangle()
                .fill(LAenaModule.gallery.color.opacity(0.08))
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(LAenaModule.gallery.color)
                VStack(spacing: 6) {
                    Text("갤러리가 잠겨 있어요")
                        .font(.title3.weight(.semibold))
                    Text("\(method.title)로 열 수 있습니다. 안 되면 기기 암호를 쓰세요.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if lock.isLocked {
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("\(method.title)로 열기", systemImage: method.symbol)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LAenaModule.gallery.color)
                    .disabled(lock.isAuthenticating)
                }
                if let error = lock.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
            }
            .padding(32)
        }
        .onAppear(perform: promptIfActive)
        .onChange(of: scenePhase) { promptIfActive() }
        .onChange(of: router.tab) { promptIfActive() }
    }

    /// 탭 막대 뒤에 숨어 있는 갤러리 탭도 살아 있으므로, 갤러리 탭이 보일 때만 묻기
    private func promptIfActive() {
        if scenePhase == .active, router.tab == .gallery { lock.promptIfNeeded() }
    }
}
