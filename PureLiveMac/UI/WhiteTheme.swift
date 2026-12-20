import SwiftUI

enum WhiteTheme {
    static let canvas = Color.white
    static let sidebar = Color(red: 0.973, green: 0.973, blue: 0.973)
    static let chip = Color(red: 0.949, green: 0.949, blue: 0.949)
    static let chipSelected = Color(red: 0.067, green: 0.067, blue: 0.067)
    static let text = Color(red: 0.067, green: 0.067, blue: 0.067)
    static let secondary = Color(red: 0.376, green: 0.376, blue: 0.376)
    static let muted = Color(red: 0.565, green: 0.565, blue: 0.565)
    static let line = Color(red: 0.898, green: 0.898, blue: 0.898)
    static let hover = Color.black.opacity(0.06)
    static let selected = Color.black.opacity(0.08)
    static let live = Color(red: 0.800, green: 0.000, blue: 0.000)
    static let searchFill = Color(red: 0.973, green: 0.973, blue: 0.973)
    static let loginFill = Color(red: 0.933, green: 0.953, blue: 0.996)
    static let loginText = Color(red: 0.024, green: 0.376, blue: 0.776)
}

extension LivePlatform {
    var badgeColor: Color {
        switch self {
        case .bilibili: return Color(red: 0.984, green: 0.447, blue: 0.624)
        case .huya: return Color(red: 1.000, green: 0.549, blue: 0.000)
        case .douyu: return Color(red: 1.000, green: 0.400, blue: 0.200)
        case .douyin: return Color(red: 0.086, green: 0.086, blue: 0.086)
        }
    }

    var badgeLetter: String {
        switch self {
        case .bilibili: return "B"
        case .huya: return "虎"
        case .douyu: return "斗"
        case .douyin: return "抖"
        }
    }
}
