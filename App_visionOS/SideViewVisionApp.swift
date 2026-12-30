import SwiftUI

@main
struct SideViewVisionApp: App {
    init() {
        AudioSessionCoordinator.shared.configureIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            SideViewVisionView()
        }
        .defaultSize(width: 1360, height: 820)
        .windowResizability(.contentMinSize)
    }
}
