import AppKit
import StiriCore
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
        // URLCache, so the shared cache (used only by system frameworks) is capped at 4 MB in
        // memory / 10 MB on disk, and emptied by the periodic cleanup.
        URLCache.shared = URLCache(memoryCapacity: StorageBudget.httpMemoryBytes, diskCapacity: StorageBudget.httpDiskBytes)
    }

    var body: some Scene {
        WindowGroup("NewsRo", id: "main") {
            ContentView()
                .environment(model)
                .environment(\.isAppIdle, model.isAppIdle)
                .environment(\.pictureRetry, model.pictureRetry)
                .environment(\.animationsPaused, model.activity != .active)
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
                .environment(\.isAppIdle, model.isAppIdle)
                .environment(\.pictureRetry, model.pictureRetry)
                .environment(\.animationsPaused, model.activity != .active)
        }
    }
}

/// Makes the SwiftPM executable behave like a regular app when launched outside a bundle.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Work to finish before quitting (a due cache cleanup, bounded to a few seconds).
    @MainActor static var beforeTerminate: (@MainActor () async -> Void)?
    private var isTerminating = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // NewsRo has its own reader tabs (⌘T, ⌃Tab); system window tabs would compete with them.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        ScrollActivity.shared.start()
    }

    /// Runs a due cleanup on quit, then terminates (never blocks longer than its time limit).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let work = Self.beforeTerminate else { return .terminateNow }
        isTerminating = true
        Task { @MainActor in
            await work()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quits with the last window, unless background alert checks are on (Settings → Alerte):
    /// then NewsRo keeps running windowless so notifications still arrive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "keepRunningForAlerts")
    }
}
