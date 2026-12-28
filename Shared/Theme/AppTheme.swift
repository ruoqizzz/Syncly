import SwiftUI

enum SideViewTheme {
    static let brandGold = Color(hex: "#F5A623")
    static let brandAmber = Color(hex: "#F97316")
    static let syncPink = Color(hex: "#EC4899")
    static let syncEmerald = Color(hex: "#10B981")

    /// High-contrast dark ink (>8.5:1 WCAG AAA) for text/icons rendered on `#F5A623` gold pills.
    static let onGoldInk = Color(hex: "#111729")

    static let obsidianTop = Color(hex: "#0A0D16")
    static let obsidianBottom = Color(hex: "#111729")
    static let cardDark = Color.white.opacity(0.08)
    static let cardBorderDark = Color.white.opacity(0.14)
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (245, 166, 35)
        }
        self.init(.sRGB, red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0, opacity: 1)
    }
}
