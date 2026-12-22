import SwiftUI

enum AIChatStyle {
    private static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static let rail = adaptive(0x24243B, 0x13141F)
    static let sidebar = adaptive(0xF8F9FD, 0x1C1D2B)
    static let canvas = adaptive(0xE9ECF8, 0x222436)
    static let surface = adaptive(0xFFFFFF, 0x33364A)
    static let input = adaptive(0xEDF0F7, 0x292B3E)
    static let selected = adaptive(0xE6E5FF, 0x393956)
    static let accent = adaptive(0x5947DA, 0xB6ADFF)
    static let yellow = Color(red: 1, green: 0.864, blue: 0.335)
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
