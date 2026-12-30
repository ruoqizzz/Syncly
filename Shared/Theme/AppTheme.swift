import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
import os

enum SideViewTheme {
    static let brandGold = Color(hex: "#F5A623")
    static let brandAmber = Color(hex: "#F97316")
    /// Darkened rose-magenta CTA fill (`#BE185D`): 5.98:1 WCAG AA contrast with white text.
    static let syncPink = Color(hex: "#BE185D")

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

#if canImport(AVFoundation) && (os(iOS) || os(visionOS))
/// Singleton audio session coordinator registered once per process on a dedicated serial queue.
/// Configures `.playback` + `mode: .default` + `[.mixWithOthers]` so web video playback never
/// interrupts FaceTime, VoIP, or Bluetooth HFP voice calls.
final class AudioSessionCoordinator: @unchecked Sendable {
    static let shared = AudioSessionCoordinator()

    private let queue = DispatchQueue(label: "com.ruoqi.syncly.audioSession", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.ruoqi.syncly.app", category: "AudioSession")
    private var isStarted = false
    private var resetObserver: NSObjectProtocol?

    private init() {}

    func configureIfNeeded() {
        queue.async { [weak self] in
            guard let self = self, !self.isStarted else { return }
            self.isStarted = true
            self.applyCategory()
            self.resetObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.queue.async {
                    self?.applyCategory()
                }
            }
        }
    }

    private func applyCategory() {
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
        } catch {
            logger.error("Failed to configure AVAudioSession: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
