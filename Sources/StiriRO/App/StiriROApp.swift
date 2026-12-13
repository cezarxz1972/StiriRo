import AppKit
import SwiftUI

@main
struct StiriROApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let modelState = State<AppModel>(initialValue: AppModel())
    private var model: AppModel { modelState.wrappedValue }

    init() {
        // Use the crimson/red system accent inside this app (sidebar selection, focus rings),
        // matching Apple News. An asset-catalog accent would need Xcode's actool, so the
        // per-app AppKit accent preference is registered instead; users can still override it.
        UserDefaults.standard.register(defaults: ["AppleAccentColor": 0])
        // Memory budget (< 100 MB): every HTTP client in the app uses ephemeral sessions with no
        // URLCache, so the shared cache (used only by system frameworks) is kept tiny.
        URLCache.shared = URLCache(memoryCapacity: 1 * 1024 * 1024, diskCapacity: 8 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup("NewsRo", id: "main") {
            ContentView()
                .environment(model)
        }
        .defaultSize(width: 1280, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(model: model)
            SidebarCommands()
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Makes the SwiftPM executable behave like a regular app when launched outside a bundle.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
    }

    /// Quits with the last window, unless background alert checks are on (Settings → Alerte):
    /// then NewsRo keeps running windowless so notifications still arrive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "keepRunningForAlerts")
    }
}
