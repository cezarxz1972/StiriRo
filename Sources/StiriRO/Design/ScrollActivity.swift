import AppKit
import SwiftUI

/// Whether a page is being scrolled, from the scroll events the app receives anyway (trackpad,
/// its momentum and wheels, on every page). Work that can wait, waits for `rest()`: bylines found in
/// the background, memory trims, hover effects of cards passing under the pointer.
@MainActor
final class ScrollActivity {
    static let shared = ScrollActivity()

    private(set) var isScrolling = false
    private var lastEvent = ContinuousClock.now
    private var monitor: Any?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// What the pointer entered while scrolling and has not left since.
    private var pendingHovers: [Namespace.ID: () -> Void] = [:]

    /// Time without scroll events after which the page counts as resting.
    private static let pause: Duration = .milliseconds(200)

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { ScrollActivity.shared.scrolled() }
            return event
        }
    }

    private func scrolled() {
        lastEvent = .now
        guard !isScrolling else { return }
        isScrolling = true
        Task {
            // One sleep per pause, not one per event.
            var left = Self.pause
            while left > .zero {
                try? await Task.sleep(for: left)
                left = Self.pause - lastEvent.duration(to: .now)
            }
            isScrolling = false
            let resumed = waiting
            waiting = []
            for continuation in resumed { continuation.resume() }
            let hovers = pendingHovers
            pendingHovers = [:]
            for apply in hovers.values { apply() }
        }
    }

    /// Returns at once when nothing scrolls, else when the page rests.
    func rest() async {
        guard isScrolling else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func hover(_ isInside: Bool, id: Namespace.ID, apply: @escaping (Bool) -> Void) {
        if isInside, isScrolling {
            pendingHovers[id] = { apply(true) }
        } else if pendingHovers.removeValue(forKey: id) == nil {
            // Entered or left at rest; one entered and left within the same scroll never knows.
            apply(isInside)
        }
    }
}

extension View {
    /// `onHover` that waits for the page to rest. Cards passing under a still pointer would each lift
    /// and settle again, which redraws them on every frame of the scroll.
    func onHoverAtRest(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(HoverAtRest(action: action))
    }
}

private struct HoverAtRest: ViewModifier {
    let action: (Bool) -> Void
    @Namespace private var id

    func body(content: Content) -> some View {
        content.onHover { ScrollActivity.shared.hover($0, id: id, apply: action) }
    }
}
