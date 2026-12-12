import SwiftUI

/// Size-specific tracking and leading (Apple's UI typography guidance): large display text is
/// tightened, small text is left near zero; hierarchy comes from weight + size + leading together.
enum Typography {
    /// Tracking in points for a system font size: about -0.022em at display sizes, 0 at body size.
    static func tracking(for size: Double) -> Double {
        switch size {
        case 28...: -0.022 * size
        case 20..<28: -0.016 * size
        case 15..<20: -0.008 * size
        default: 0
        }
    }

    /// Extra line spacing for a headline of the given size (tight on large type).
    static func lineSpacing(for size: Double) -> Double {
        size >= 20 ? 0 : 1
    }
}

extension View {
    /// Applies system font, weight and the size-appropriate tracking/leading in one step.
    func displayFont(size: Double, weight: Font.Weight) -> some View {
        font(.system(size: size, weight: weight))
            .tracking(Typography.tracking(for: size))
            .lineSpacing(Typography.lineSpacing(for: size))
    }
}
