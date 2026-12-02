import SwiftUI

@main
struct LolgatoApp: App {
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        Settings {
            SettingsView(
                appState: coordinator.appState,
                deviceManager: coordinator.deviceManager,
                cameraMonitor: coordinator.cameraMonitor,
            )
        }
    }
}
