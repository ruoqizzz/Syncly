import SwiftUI
import AVFoundation

@main
struct SideViewApp: App {
    init() {
        // Configure audio session with .mixWithOthers so WKWebView playback
        // NEVER interrupts or ducks an active WeChat Voice, FaceTime, or phone call.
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
