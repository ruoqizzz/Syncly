import SwiftUI
import AVFoundation

@main
struct SideViewVisionApp: App {
    init() {
        // Configure .mixWithOthers so web video never interrupts FaceTime or voice calls.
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
            SideViewVisionView()
        }
        .defaultSize(width: 1360, height: 820)
        .windowResizability(.contentMinSize)
    }
}
