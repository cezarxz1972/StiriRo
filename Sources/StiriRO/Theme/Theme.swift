import AppKit
import StiriCore
import SwiftUI

/// Apple News–inspired palette with native light/dark variants.
enum Theme {
    /// Signature crimson accent (#FA243C).
    static let accent = Color(hex: 0xFA243C)

    /// Deep charcoal canvas in dark mode (#141414), off-white in light mode.
    static let canvas = Color(light: 0xF5F5F7, dark: 0x141414)

    /// Elevated card surface (#1E1E20 in dark mode).
    static let card = Color(light: 0xFFFFFF, dark: 0x1E1E20)

    /// Hairline card border: white 8% in dark mode, black 6% in light mode.
    static let cardBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.black.withAlphaComponent(0.06)
    })

    static let cornerRadius: Double = 14

    static func brand(_ source: NewsSource) -> Color {
        Color(hex: source.brandHex)
    }

    /// The outlet's colour as a tile for white artwork or initials: a pale accent is darkened.
    static func brandTile(_ source: NewsSource) -> Color {
        Color(hex: Contrast.behindWhite(source.brandHex))
    }
}
