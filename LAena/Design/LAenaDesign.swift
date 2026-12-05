import SwiftUI

// MARK: - 디자인 원칙
//
// LAena 자체(홈·설정·로고)는 흑백 + 시스템 강조색. 그라데이션·네온 효과는 쓰지 않습니다.
// 안에 든 앱(PadDesk·Tiger…)은 원래 아이콘과 고유 색을 유지합니다 (아이콘, 그 앱으로 가는 버튼).
// 면은 Liquid Glass(iOS 26+), 그 이전 버전은 시스템 머티리얼로 대신합니다.
// 로고(독수리 마크·LAena 글자)는 템플릿 이미지라 라이트/다크에 맞춰 색이 바뀝니다.

enum LAenaTheme {
    static let cardCorner: CGFloat = 26
    static let tileCorner: CGFloat = 14
    static let pagePadding: CGFloat = 28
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

// MARK: - 유리 재질

extension View {
    /// iPadOS 26+는 Liquid Glass, 이전 버전은 머티리얼
    @ViewBuilder
    func glassBackground<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// 허브 카드: 유리 면 + 넉넉한 여백
    func laenaCard(padding: CGFloat = 20) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassBackground(in: RoundedRectangle(cornerRadius: LAenaTheme.cardCorner, style: .continuous),
                             interactive: true)
    }

    /// 유리 버튼 (iOS 26+), 이전 버전은 테두리 버튼
    @ViewBuilder
    func laenaGlassButton(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

// MARK: - 로고

/// 독수리 마크
struct LAenaMark: View {
    var height: CGFloat = 32

    var body: some View {
        Image("LAenaMark")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(height: height)
            .foregroundStyle(.primary)
            .accessibilityLabel("LAena")
    }
}

/// "LAena" 글자
struct LAenaWordmark: View {
    var height: CGFloat = 20

    var body: some View {
        Image("LAenaWordmark")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(height: height)
            .foregroundStyle(.primary)
            .accessibilityLabel("LAena")
    }
}

/// 마크 + 글자 가로 배치
struct LAenaLockup: View {
    var height: CGFloat = 28

    var body: some View {
        HStack(spacing: height * 0.4) {
            LAenaMark(height: height)
            LAenaWordmark(height: height * 0.62)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("LAena")
    }
}

// MARK: - 모듈 아이콘

/// 각 앱의 원래 아이콘 (앱마다 고유 색을 그대로 유지)
struct ModuleIcon: View {
    let module: LAenaModule
    var size: CGFloat = 52

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Group {
            if let asset = module.iconAsset {
                Image(asset)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ZStack {
                    module.color
                    Image(systemName: module.symbol)
                        .font(.system(size: size * 0.46, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

/// 상태 점 + 글자
struct StatusDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

/// 누르면 살짝 작아지는 버튼
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}
