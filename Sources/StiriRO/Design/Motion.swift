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
    /// Never while the app is idle (minimized, hidden, occluded: no CoreAnimation / display-link
    /// frames for a window nobody sees), with Reduce Motion, or in Low Power Mode. One-shot
    /// springs above are unaffected.
    static func allowsContinuous(reduceMotion: Bool, isAppIdle: Bool, lowPower: Bool) -> Bool {
        !reduceMotion && !isAppIdle && !lowPower
    }
}
