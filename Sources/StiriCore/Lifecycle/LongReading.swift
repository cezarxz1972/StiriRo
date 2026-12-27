import Foundation

/// Tells macOS that a reading the person asked for (a deep search, a day of an archive) is going on,
/// so App Nap does not slow it down while NewsRo is hidden or behind another app. The Mac may still
/// go to sleep. Costs nothing while `isOn` is false.
@MainActor
public final class LongReading {
    private let reason: String
    private var token: (any NSObjectProtocol)?

    public init(_ reason: String) { self.reason = reason }

    public var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            #if os(macOS)
            if let token { ProcessInfo.processInfo.endActivity(token) }
            token = isOn ? ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: reason) : nil
            #endif
        }
    }
}
