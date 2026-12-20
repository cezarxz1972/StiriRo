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
        if source.isCustom {
            CustomSourceWordmark(source: source, size: size)
        } else {
            builtInBody
        }
    }

    private var builtInBody: some View {
        let dark = colorScheme == .dark
        return Group {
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
        default: size * 2.0
        }
    }
}

/// A custom RSS source's discovered logo, legible on light and dark cards: dark artwork on a
/// transparent background sits on a light plate in Dark Mode, white artwork on a dark plate in
/// Light Mode. Without a logo, a deterministic monogram badge in the source's accent colour.
struct CustomSourceWordmark: View {
    let source: NewsSource
    var size: Double = 13

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let appearance = LogoStore.appearance(for: source)
        Group {
            if let image = LogoStore.logo(for: source, dark: colorScheme == .dark) {
                let height = appearance.isWide ? size * 1.5 : size * 2.0
                let plate = plateColor(appearance)
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: height * 5, maxHeight: height)
                    .padding(.horizontal, plate == nil ? 0 : height * 0.25)
                    .padding(.vertical, plate == nil ? 0 : height * 0.14)
                    .background {
                        if let plate {
                            RoundedRectangle(cornerRadius: height * 0.22, style: .continuous).fill(plate)
                        }
                    }
                    .clipShape(.rect(cornerRadius: appearance.isWide ? 0 : height * 0.18, style: .continuous))
            } else {
                HStack(spacing: size * 0.4) {
                    MonogramBadge(source: source, size: size * 1.7)
                    Text(source.displayName)
                        .font(.system(size: size, weight: .heavy))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.displayName)
    }

    private func plateColor(_ appearance: LogoAppearance) -> Color? {
        if colorScheme == .dark, appearance.isDarkArtwork { return .white }
        if colorScheme == .light, appearance.isLightArtwork { return Theme.brandTile(source) }
        return nil
    }
}

/// Rounded square with the source's initials on its accent colour.
struct MonogramBadge: View {
    let source: NewsSource
    var size: Double = 18

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Theme.brandTile(source).gradient)
            .overlay {
                Text(source.monogram)
                    .font(.system(size: size * (source.monogram.count > 1 ? 0.42 : 0.55), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .padding(size * 0.08)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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
            } else if source.isCustom {
                MonogramBadge(source: source, size: size)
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
        // Custom logos: white artwork on its accent colour, everything else on a white tile.
        default: LogoStore.appearance(for: source).isLightArtwork ? .plate(Theme.brandTile(source)) : .plate(.white)
        }
    }
}
