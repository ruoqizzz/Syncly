import SwiftUI
import AVFoundation

@main
struct SideViewApp: App {
    init() {
        Self.configureAudioSession()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { _ in
            Self.configureAudioSession()
        }
    }

    /// Configures `.playback` with `.mixWithOthers` off-main-thread so WKWebView playback
    /// never interrupts or ducks active WeChat Voice, FaceTime, or phone calls.
    private static func configureAudioSession() {
        DispatchQueue.global(qos: .userInitiated).async {
            try? AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .moviePlayback,
                options: [.mixWithOthers]
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            SideViewBrowserView()
        }
    }
}
