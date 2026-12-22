import SwiftUI

enum AIChatStyle {
    private static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static let sidebar = adaptive(0xF2F3F5, 0x202126)
    static let canvas = adaptive(0xFFFFFF, 0x292A30)
    static let surface = adaptive(0xE7E9ED, 0x393B43)
    static let input = adaptive(0xE8EAEE, 0x373941)
    static let selected = adaptive(0xDFE1E8, 0x393B44)
    static let accent = adaptive(0x4854CD, 0xA9B2FF)
    static let brand = Color(red: 0.34, green: 0.39, blue: 0.93)
    static let author = adaptive(0x136E60, 0x75DDC6)
    static let bottom = adaptive(0xE9EBEF, 0x191A1E)
    static let line = Color.primary.opacity(0.08)
}

struct AIIconButton: View {
    let title: String
    let symbol: String
    var active = false
    let action: () -> Void

    init(_ title: String, _ symbol: String, active: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? AIChatStyle.accent : Color.primary.opacity(0.78))
                .frame(width: 40, height: 42).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
}

struct AIMyAvatar: View {
    var size: CGFloat = 38
    var body: some View {
        Circle().fill(AIChatStyle.brand)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "person.fill").font(.system(size: size * 0.52)).foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
