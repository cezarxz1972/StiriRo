import StiriCore
import SwiftUI

/// The outlet's real logo, as used on cards, coverage lists and the reader header.
///
/// Logos keep their exact artwork. For legibility, logos with dark or low-contrast artwork
/// sit on a small white plate in Dark Mode, and Agerpres switches to its own dark variant.
/// If a logo cannot be decoded, the outlet's name is shown as text (never a letter badge).
struct SourceWordmark: View {
    let source: NewsSource
    /// Cap height of the wordmark in points; square logos are drawn slightly taller.
    var size: Double = 13

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        Group {
            if let image = LogoStore.logo(for: source, dark: dark) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: logoHeight)
                    .padding(.horizontal, needsPlate ? logoHeight * 0.3 : 0)
                    .padding(.vertical, needsPlate ? logoHeight * 0.18 : 0)
                    .background {
                        if needsPlate {
                            RoundedRectangle(cornerRadius: logoHeight * 0.22, style: .continuous)
                                .fill(.white)
                        }
                    }
                    .clipShape(.rect(cornerRadius: source.logoIsSquare ? logoHeight * 0.12 : 0))
            } else {
                Text(source.displayName)
                    .font(.system(size: size, weight: .heavy))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.displayName)
    }

    private var needsPlate: Bool {
        guard colorScheme == .dark else { return false }
        return source.needsLightPlateInDarkMode || (contrast == .increased && source.darkLogoResource == nil && !source.logoIsSquare)
    }

    /// Per-logo optical sizing so every outlet reads at a similar visual weight.
    private var logoHeight: Double {
        switch source {
        case .digi24, .protv, .kanald: size * 2.2
        // Agerpres stacks a tagline under its name, so it needs more height to stay legible.
        case .agerpres: size * 2.0
        case .observator: size * 1.2
        case .hotnews: size * 1.35
        }
    }
}

/// Compact square brand mark (sidebar, coverage badges), drawn like an app icon tile so every
/// outlet reads clearly on light and dark surfaces without altering its artwork.
struct SourceMark: View {
    let source: NewsSource
    var size: Double = 18

    var body: some View {
        Group {
            if let image = LogoStore.mark(for: source) {
                switch tile {
                case .bleed:
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                case .plate(let color):
                    color.overlay {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .padding(size * 0.14)
                    }
                }
            } else {
                Theme.brand(source).overlay {
                    Image(systemName: "newspaper.fill")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(.black.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private enum Tile {
        case bleed
        case plate(Color)
    }

    private var tile: Tile {
        switch source {
        case .digi24, .protv: .bleed
        // Observator's symbol is white artwork made for its red brand tile.
        case .observator: .plate(Theme.brand(.observator))
        case .agerpres, .hotnews, .kanald: .plate(.white)
        }
    }
}
