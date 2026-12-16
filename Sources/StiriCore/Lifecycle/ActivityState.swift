import Foundation

/// The three states NewsRo's activity moves between. Low Power Mode is deliberately not an input:
/// it never changes how the app behaves while the user is on it.
public enum ActivityState: Sendable, Equatable {
    /// Frontmost with a visible window: full speed, no throttling of any kind.
    case active
    /// Window still visible but another app is in front (`didResignActive`): every timer and
    /// background sweep stops, repeating animations freeze, a playing video keeps playing.
    case backgroundUnfocused
    /// Minimized, hidden, occluded, closed, or the Mac / display asleep: nothing runs at all.
    case deepIdle
}

/// What each `ActivityState` allows. Pure, so the rules are tested without AppKit.
public enum ActivityPolicy {
    /// One-shot delay before decoded images are flushed after the app loses focus, so a quick
    /// ⌘Tab back finds them in RAM. Deep idle flushes at once; `.active` never flushes.
    public static let unfocusedImageFlushDelay: Duration = .seconds(25)

    public static func state(isIdle: Bool, isFrontmost: Bool) -> ActivityState {
        if isIdle { return .deepIdle }
        return isFrontmost ? .active : .backgroundUnfocused
    }

    /// Timers (auto-refresh, Latest, live clocks), author enrichment sweeps and prefetches.
    /// `lowPowerMode` is accepted so callers cannot be tempted to branch on it: it has no effect.
    public static func allowsBackgroundWork(_ state: ActivityState, lowPowerMode: Bool = false) -> Bool {
        state == .active
    }

    /// Repeating animations and spinners (Reduce Motion is applied by the views).
    public static func allowsContinuousAnimation(_ state: ActivityState) -> Bool { state == .active }

    /// A playing video survives losing focus; it is paused only in deep idle.
    public static func allowsMediaPlayback(_ state: ActivityState) -> Bool { state != .deepIdle }

    /// nil = keep decoded images; `.zero` = flush now; otherwise flush once after the delay.
    public static func imageFlushDelay(_ state: ActivityState) -> Duration? {
        switch state {
        case .active: nil
        case .backgroundUnfocused: unfocusedImageFlushDelay
        case .deepIdle: .zero
        }
    }

    /// Only an optional, user-enabled background alert check may wake a non-active app, and only
    /// that check honours Low Power Mode.
    public static func allowsAlertCheck(_ state: ActivityState, lowPowerMode: Bool) -> Bool {
        state == .active || !lowPowerMode
    }

    /// A catch-up refresh is due when the app becomes `.active` again from another state.
    public static func isCatchUpTransition(from old: ActivityState, to new: ActivityState) -> Bool {
        new == .active && old != .active
    }
}
