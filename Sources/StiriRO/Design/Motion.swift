import StiriCore
import SwiftUI

/// Motion tokens following Apple's fluid-interface guidance: critically damped springs
/// (no overshoot) for UI that was not thrown, and an opacity-only fallback for Reduce Motion.
enum Motion {
    /// Default spring for hover, layout and state changes: damping 1.0, response 0.35 s.
    static let standard = Animation.spring(response: 0.35, dampingFraction: 1)

    /// Press feedback: fast enough to read as instant on mouse-down.
    static let press = Animation.spring(response: 0.18, dampingFraction: 1)

    /// Content arriving (images, reader text).
    static let arrive = Animation.spring(response: 0.4, dampingFraction: 1)

    /// Short cross-fade used when Reduce Motion is on.
    static let reduced = Animation.easeInOut(duration: 0.2)

    static func standard(reduceMotion: Bool) -> Animation { reduceMotion ? reduced : standard }
    static func press(reduceMotion: Bool) -> Animation { reduceMotion ? reduced : press }
    static func arrive(reduceMotion: Bool) -> Animation { reduceMotion ? reduced : arrive }

    /// Whether a *repeating* animation (pulses, rotating symbols, phase animators) may run.
    /// Only while the app is active: never when another app is in front or the window is
    /// minimized, hidden or occluded (no CoreAnimation / display-link frames nobody sees), and
    /// never with Reduce Motion. Low Power Mode is not a factor. One-shot springs are unaffected.
    static func allowsContinuous(reduceMotion: Bool, activity: ActivityState) -> Bool {
        !reduceMotion && ActivityPolicy.allowsContinuousAnimation(activity)
    }
}
