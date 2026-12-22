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

    // One radius per role, so nested shapes stay concentric everywhere.
    /// Cards and grouped blocks.
    static let cornerRadius: Double = 14
    /// Media, notices and bars inside a page or card.
    static let innerRadius: Double = 10
    /// Rows, buttons and tabs.
    static let controlRadius: Double = 8
    /// Panels floating over the window.
    static let panelRadius: Double = 16

    /// Gaps between related controls, between items, and between sections of a page.
    enum Spacing {
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 22
    }

    static func brand(_ source: NewsSource) -> Color {
        Color(hex: source.brandHex)
    }

    /// The outlet's colour as a tile for white artwork or initials: a pale accent is darkened.
    static func brandTile(_ source: NewsSource) -> Color {
        Color(hex: Contrast.behindWhite(source.brandHex))
    }
}

extension View {
    /// The one card surface: flat fill and hairline border, no shadow (a shadow would cost an
    /// offscreen pass per card while scrolling).
    func cardSurface(radius: Double = Theme.cornerRadius) -> some View {
        background(Theme.card, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.cardBorder, lineWidth: 1) }
    }

    /// Pill with the same surface; filled with the accent while it is switched on.
    func pillSurface(isOn: Bool = false) -> some View {
        background(isOn ? Theme.accent : Theme.card, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.cardBorder, lineWidth: isOn ? 0 : 1) }
    }
}
