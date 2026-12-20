import Foundation

/// WCAG contrast, used to keep logos and monograms legible on cards.
public enum Contrast {
    /// Relative luminance of the dark-mode card (#1E1E20).
    static let darkCard = luminance(hex: 0x1E1E20)

    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double { value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public static func luminance(hex: UInt32) -> Double {
        luminance(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    public static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// The colour, darkened only as far as white artwork or text on it needs (3:1).
    public static func behindWhite(_ hex: UInt32) -> UInt32 {
        var color = hex
        while ratio(luminance(hex: color), 1) < 3 {
            let parts = [16, 8, 0].map { (color >> UInt32($0) & 0xFF) * 9 / 10 }
            color = parts[0] << 16 | parts[1] << 8 | parts[2]
        }
        return color
    }
}
