import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum SideViewTheme {
    static let brandGold = Color(hex: "#F5A623")
    static let brandAmber = Color(hex: "#F97316")
    /// Darkened rose-magenta CTA fill (`#BE185D`): 5.98:1 WCAG AA contrast with white text.
    static let syncPink = Color(hex: "#BE185D")
    static let syncEmerald = Color(hex: "#10B981")

    /// High-contrast dark ink (>8.5:1 WCAG AAA) for text/icons rendered on `#F5A623` gold pills.
    static let onGoldInk = Color(hex: "#111729")

    /// Adaptive WCAG AA (>= 5.0:1) amber text/icon color for Light & Dark surfaces.
    static let accentAmberText: Color = {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 245.0 / 255.0, green: 166.0 / 255.0, blue: 35.0 / 255.0, alpha: 1.0)
                : UIColor(red: 180.0 / 255.0, green: 83.0 / 255.0, blue: 9.0 / 255.0, alpha: 1.0)
        })
        #else
        return Color(hex: "#B45309")
        #endif
    }()

    /// Adaptive WCAG AA (>= 5.4:1) emerald text/icon color for Light & Dark surfaces.
    static let accentEmeraldText: Color = {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0, alpha: 1.0)
                : UIColor(red: 4.0 / 255.0, green: 120.0 / 255.0, blue: 87.0 / 255.0, alpha: 1.0)
        })
        #else
        return Color(hex: "#047857")
        #endif
    }()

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
