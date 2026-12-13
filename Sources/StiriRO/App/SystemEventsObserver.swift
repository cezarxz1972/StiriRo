import AppKit
import StiriCore
import SwiftUI

/// Purges decoded images when the app is hidden, minimized or under memory pressure,
/// and catches up on refreshes when the window becomes visible again.
struct SystemEventsObserver: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task { await observeHideAndMinimize() }
            .task { await observeOcclusion() }
            .onAppear { MemoryPressureMonitor.shared.start() }
            .accessibilityHidden(true)
    }

    private func observeHideAndMinimize() async {
        let center = NotificationCenter.default
        let model = model
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in center.notifications(named: NSApplication.didHideNotification) {
                    await ImagePipeline.shared.purgeMemory()
                }
            }
            group.addTask {
                for await _ in center.notifications(named: NSWindow.didMiniaturizeNotification) {
                    await ImagePipeline.shared.purgeMemory()
                }
            }
            // Periodic cache cleanup piggybacks on the app going to the background (no timers).
            for name in [NSApplication.didHideNotification, NSApplication.didResignActiveNotification] {
                group.addTask {
                    for await _ in center.notifications(named: name) {
                        await model.storage.appWentToBackground()
                    }
                }
            }
            // Latest auto-refresh and author enrichment run only while the app is visible and active.
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                         NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         Notification.Name.NSProcessInfoPowerStateDidChange] {
                group.addTask {
                    for await _ in center.notifications(named: name) {
                        await model.appActivityChanged()
                    }
                }
            }
        }
    }

    private func observeOcclusion() async {
        for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeOcclusionStateNotification) {
            if NSApp.occlusionState.contains(.visible) {
                model.windowBecameVisible()
            } else {
                // Fully covered: stop clocks, enrichment and Latest auto-refresh.
                model.appActivityChanged()
            }
        }
    }
}

/// Wraps the kernel memory-pressure event source (there is no async/await equivalent).
@MainActor
final class MemoryPressureMonitor {
    static let shared = MemoryPressureMonitor()
    private var source: (any DispatchSourceMemoryPressure)?

    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            Task { await ImagePipeline.shared.purgeMemory() }
        }
        source.resume()
        self.source = source
    }
}
