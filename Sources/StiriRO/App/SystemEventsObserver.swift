import AppKit
import Network
import StiriCore
import SwiftUI

/// Feeds `AppModel.isAppIdle`, the app's single source of truth for "nothing of NewsRo can be
/// seen", from native AppKit / NSWorkspace notifications:
///
/// - window minimized / deminiaturized, occlusion changes, window closing;
/// - app hidden / unhidden (⌘H);
/// - Mac going to sleep / waking, displays sleeping / waking (NSWorkspace's own center);
/// - focus changes (`didResignActive` / `didBecomeActive`): `.backgroundUnfocused` stops every
///   timer, sweep and repeating animation; Low Power Mode is not observed at all.
///
/// The model applies minimize / hide / close / sleep at once, debounces only the move into
/// "occluded" (1.5 s), and returns to active immediately. Decoded images are also purged under
/// memory pressure. Nothing here polls: every update is a notification.
struct SystemEventsObserver: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task { await observeVisibility() }
            .task { await observeSystemSleep() }
            .task { await observeFocus() }
            .task { await observeNetwork() }
            .onAppear {
                MemoryPressureMonitor.shared.start()
                // The window may not be on screen yet: evaluated like an occlusion change, so it
                // only goes idle if it is still invisible after the grace period.
                model.visibilityChanged(.occlusionChanged)
            }
            .accessibilityHidden(true)
    }

    /// Window and app visibility (default notification center).
    private func observeVisibility() async {
        let center = NotificationCenter.default
        let model = model
        let events: [(Notification.Name, IdleTrigger)] = [
            (NSWindow.didMiniaturizeNotification, .minimized),
            (NSWindow.didDeminiaturizeNotification, .deminiaturized),
            (NSWindow.didChangeOcclusionStateNotification, .occlusionChanged),
            (NSApplication.didChangeOcclusionStateNotification, .occlusionChanged),
            (NSWindow.willCloseNotification, .windowClosed),
            (NSApplication.didHideNotification, .hidden),
            (NSApplication.didUnhideNotification, .unhidden),
        ]
        await withTaskGroup(of: Void.self) { group in
            for (name, trigger) in events {
                group.addTask {
                    // Delivered asynchronously, so a closing window is already gone when sampled.
                    for await _ in center.notifications(named: name) {
                        await model.visibilityChanged(trigger)
                    }
                }
            }
        }
    }

    /// Mac and display sleep (posted only on NSWorkspace's notification center).
    private func observeSystemSleep() async {
        let center = NSWorkspace.shared.notificationCenter
        let model = model
        let events: [(Notification.Name, IdleTrigger)] = [
            (NSWorkspace.willSleepNotification, .systemWillSleep),
            (NSWorkspace.didWakeNotification, .systemDidWake),
            (NSWorkspace.screensDidSleepNotification, .displaysDidSleep),
            (NSWorkspace.screensDidWakeNotification, .displaysDidWake),
        ]
        await withTaskGroup(of: Void.self) { group in
            for (name, trigger) in events {
                group.addTask {
                    for await _ in center.notifications(named: name) {
                        await model.visibilityChanged(trigger)
                    }
                }
            }
        }
    }

    /// Another Wi-Fi, a phone hotspot or a cable (recognised by its interface and router), and the
    /// connection coming back.
    private func observeNetwork() async {
        let monitor = NWPathMonitor()
        // nil: offline.
        let (paths, continuation) = AsyncStream<String?>.makeStream(bufferingPolicy: .bufferingNewest(8))
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else {
                continuation.yield(nil)
                return
            }
            let interface = path.availableInterfaces.first?.name ?? ""
            continuation.yield("\(interface) \(path.gateways.map { "\($0)" }.sorted())")
        }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "ro.stiri.app.network"))
        var current: String?, wasOffline = false
        for await path in paths {
            guard let network = path else {
                wasOffline = true
                continue
            }
            let isOther = current != nil && network != current, isBack = wasOffline
            current = network
            wasOffline = false
            if isOther { await model.networkChanged() } else if isBack { await model.connectionReturned() }
        }
    }

    /// Focus only: Latest auto-refresh and the live clocks. Resigning active also offers the
    /// (throttled, at most once per 30 min) cache cleanup check.
    private func observeFocus() async {
        let center = NotificationCenter.default
        let model = model
        await withTaskGroup(of: Void.self) { group in
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                group.addTask {
                    for await _ in center.notifications(named: name) {
                        await model.appActivityChanged()
                    }
                }
            }
            group.addTask {
                for await _ in center.notifications(named: NSApplication.didResignActiveNotification) {
                    await model.storage.appWentToBackground()
                }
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
