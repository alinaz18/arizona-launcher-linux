import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ArizonaLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window("Arizona Launcher", id: "main") {
            ContentView().environmentObject(model).frame(minWidth: 1000, minHeight: 650)
        }
        Settings { SettingsView().environmentObject(model) }
    }
}
