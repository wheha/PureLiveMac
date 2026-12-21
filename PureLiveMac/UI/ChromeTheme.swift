import SwiftUI

enum ChromeTheme {
    static let chrome = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let sidebar = Color(red: 0.09, green: 0.09, blue: 0.10)
    static let content = Color(red: 0.12, green: 0.12, blue: 0.13)
    static let tabActive = Color(red: 0.20, green: 0.20, blue: 0.22)
    static let tabHover = Color.white.opacity(0.06)
    static let field = Color.white.opacity(0.08)
    static let accent = Color(red: 0.38, green: 0.64, blue: 0.98)
    static let live = Color(red: 0.93, green: 0.30, blue: 0.30)
    static let text = Color.white.opacity(0.92)
    static let muted = Color.white.opacity(0.52)
    static let faint = Color.white.opacity(0.34)
    static let line = Color.white.opacity(0.08)
    static let selectedRow = Color.white.opacity(0.10)
}

enum SidebarItem: Hashable {
    case recommend(LivePlatform)
    case favorites
    case history
    case area(LiveArea)
}
