import SwiftUI

@main
struct SideViewApp: App {
    init() {
        AudioSessionCoordinator.shared.configureIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            SideViewBrowserView()
        }
    }
}
