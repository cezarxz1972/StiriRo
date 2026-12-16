import Foundation

/// What made the app's visibility change. Drives how quickly `AppModel.isAppIdle` follows.
public enum IdleTrigger: Sendable, Equatable {
    case minimized, deminiaturized
    case hidden, unhidden
    /// A window's occlusion changed (Mission Control, another Space, a window covering it).
    case occlusionChanged
    case windowClosed
    case systemWillSleep, systemDidWake
    case displaysDidSleep, displaysDidWake
    /// App launch, or any other re-evaluation.
    case evaluate
}

/// Everything that decides whether NewsRo should be fully idle, sampled from AppKit.
public struct AppVisibility: Sendable, Equatable {
    /// ⌘H.
    public var isHidden: Bool
    /// Regular windows that are on screen: visible, not minimized and not fully occluded.
    public var visibleWindowCount: Int
    /// Between `NSWorkspace.willSleepNotification` and `didWakeNotification`.
    public var isSystemAsleep: Bool
    /// Between `screensDidSleepNotification` and `screensDidWakeNotification`.
    public var areDisplaysAsleep: Bool

    public init(isHidden: Bool = false, visibleWindowCount: Int = 1, isSystemAsleep: Bool = false, areDisplaysAsleep: Bool = false) {
        self.isHidden = isHidden
        self.visibleWindowCount = visibleWindowCount
        self.isSystemAsleep = isSystemAsleep
        self.areDisplaysAsleep = areDisplaysAsleep
    }

    /// Nothing of NewsRo can be seen: minimized, hidden, every window occluded or closed, or the
    /// Mac / its displays asleep.
    public var isIdle: Bool {
        isHidden || isSystemAsleep || areDisplaysAsleep || visibleWindowCount == 0
    }
}

/// How long to wait before applying a visibility change.
///
/// Only the move *into* idle caused by occlusion is debounced (a quick Mission Control or Space
/// switch should not tear work down and restart it). Minimize, hide, close and sleep go idle at
/// once, and every return to active is immediate.
public enum IdleDebounce {
    public static let occlusionGrace: Duration = .milliseconds(1500)

    /// nil = apply now; otherwise wait this long, then re-sample before applying.
    public static func delay(currentlyIdle: Bool, becomesIdle: Bool, trigger: IdleTrigger) -> Duration? {
        guard becomesIdle, !currentlyIdle else { return nil }
        return trigger == .occlusionChanged ? occlusionGrace : nil
    }
}

/// Decides whether a catch-up refresh is due when the window comes back (deminiaturize,
/// unhide, visible again, wake), without any timer firing while idle.
public struct RefreshCatchUpPolicy: Sendable, Equatable {
    /// The auto-refresh interval in seconds (nil = manual only).
    public var interval: TimeInterval?
    /// Minimum gap between two catch-ups, so rapid minimize / restore never spams the network.
    public var cooldown: TimeInterval

    public init(interval: TimeInterval?, cooldown: TimeInterval = 60) {
        self.interval = interval
        self.cooldown = cooldown
    }

    /// A refresh is due on restore when auto-refresh is on, the interval has elapsed since the
    /// last refresh (or there never was one), and no catch-up ran within `cooldown`.
    public func isRefreshDue(lastRefreshAt: Date?, lastCatchUpAt: Date?, now: Date = .now) -> Bool {
        guard let interval, interval > 0 else { return false }
        if let lastCatchUpAt, now.timeIntervalSince(lastCatchUpAt) < cooldown { return false }
        guard let lastRefreshAt else { return true }
        return now.timeIntervalSince(lastRefreshAt) >= interval
    }

    /// When the (re-armed) auto-refresh timer should next fire: the rest of the current interval,
    /// so a restore does not push the next refresh a whole interval away. nil = no timer.
    public func nextFireDelay(lastRefreshAt: Date?, now: Date = .now) -> TimeInterval? {
        guard let interval, interval > 0 else { return nil }
        guard let lastRefreshAt else { return interval }
        let remaining = interval - now.timeIntervalSince(lastRefreshAt)
        return min(interval, max(0, remaining))
    }
}

/// The only timer allowed while NewsRo is idle: optional background alert checks.
public struct BackgroundAlertSchedule: Sendable, Equatable {
    public var interval: TimeInterval
    /// Large leeway so macOS coalesces the wakeup with others.
    public var tolerance: TimeInterval

    public static let toleranceFraction = 0.25

    /// nil (no timer at all) unless alerts are on with a background check and the regular
    /// auto-refresh is not already covering it (the app is active with auto-refresh on: every
    /// refresh evaluates alerts). Low Power Mode skips only the checks that run while the app is
    /// not active; it never affects an active app.
    public static func make(alertsEnabled: Bool, checkInterval: TimeInterval?, lowPowerMode: Bool,
                            activity: ActivityState, autoRefreshOn: Bool) -> BackgroundAlertSchedule? {
        guard alertsEnabled, let checkInterval, checkInterval > 0,
              ActivityPolicy.allowsAlertCheck(activity, lowPowerMode: lowPowerMode) else { return nil }
        if activity == .active && autoRefreshOn { return nil }
        return BackgroundAlertSchedule(interval: checkInterval, tolerance: checkInterval * toleranceFraction)
    }
}
