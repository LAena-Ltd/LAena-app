import SwiftUI

// MARK: - 색과 테마

/// LAena 전체에서 쓰는 색. 모듈마다 고유 그라데이션을 갖고, 허브는 무채색 위에 포인트 색 하나만 씁니다.
enum LAenaTheme {
    /// 포인트 색 (보라)
    static let accent = Color(red: 0.56, green: 0.47, blue: 1.0)
    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.44, green: 0.38, blue: 1.0), Color(red: 0.78, green: 0.42, blue: 0.98)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    static let cardCorner: CGFloat = 22
}

/// 화면 모드 (설정 > 화면)
enum LAenaAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "laena.appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "시스템 설정 따름"
        case .light: "라이트"
        case .dark: "다크"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - 유리 재질 (iPadOS 26+는 Liquid Glass, 이전 버전은 머티리얼)

extension View {
    @ViewBuilder
    func glassBackground<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// 허브 카드 공통 바탕
    func laenaCard(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: LAenaTheme.cardCorner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LAenaTheme.cardCorner, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            }
    }
}

// MARK: - 모듈 아이콘

/// 앱 아이콘처럼 생긴 둥근 사각형 + 심볼
struct ModuleIcon: View {
    let module: LAenaModule
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(module.gradient)
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            Image(systemName: module.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// "LAena" 글자 로고
struct LAenaWordmark: View {
    var size: CGFloat = 34

    var body: some View {
        HStack(spacing: 0) {
            Text("LA")
                .foregroundStyle(LAenaTheme.accentGradient)
            Text("ena")
                .foregroundStyle(.primary)
        }
        .font(.system(size: size, weight: .heavy, design: .rounded))
        .tracking(-0.5)
        .accessibilityLabel("LAena")
    }
}

/// 상태 점 + 글자
struct StatusDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
