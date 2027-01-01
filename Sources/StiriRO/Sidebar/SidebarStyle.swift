import AppKit
import StiriCore
import SwiftUI

/// Apple News' sidebar in numbers, measured on its window on macOS 27 (sizes) and on Display P3
/// screenshots of it (colours).
struct SidebarMetrics {
    let rowHeight: CGFloat
    let textSize: CGFloat
    let symbolSize: CGFloat
    /// Side of an outlet's logo or a section's tile.
    let tileSize: CGFloat
    /// Height of a section's title with the space around it.
    let headerHeight: CGFloat

    /// Apple News follows "Sidebar icon size" in System Settings › Appearance, so NewsRo does too.
    init(_ size: SidebarRowSize) {
        switch size {
        case .small: (rowHeight, textSize, symbolSize, tileSize, headerHeight) = (24, 11, 13, 16, 38)
        case .large: (rowHeight, textSize, symbolSize, tileSize, headerHeight) = (40, 15, 18, 20, 50)
        default: (rowHeight, textSize, symbolSize, tileSize, headerHeight) = (32, 13, 15.5, 20, 42)
        }
    }

    /// Space between the selection and the sidebar's edges.
    static let inset: CGFloat = 10
    /// Centre of a symbol, and start of its title, from the selection's left edge.
    static let symbolCentre: CGFloat = 23
    static let symbolTitle: CGFloat = 44
    /// The same for rows with a tile; section titles start where tiles do.
    static let tileStart: CGFloat = 9
    static let tileTitle: CGFloat = 37
    static let selectionRadius: CGFloat = 8
}

extension Theme {
    /// Apple News' pink: every sidebar symbol, and the selected row.
    static let sidebarPink = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(displayP3Red: 1, green: 79 / 255, blue: 119 / 255, alpha: 1)
            : NSColor(srgbRed: 1, green: 45 / 255, blue: 85 / 255, alpha: 1)
    })
}

/// The mark of the app icon installed on this Mac (see `AppIconMark`), read once.
@MainActor
enum AppMark {
    /// A template image, or nil when the icon has no such mark: then the newspaper symbol stands in.
    static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let representation = NSImage(contentsOf: url)?.representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
              let icon = representation.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        // 512 pixels are plenty for a mark of at most 30 points.
        let side = min(icon.width, 512)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: sRGB,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(icon, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn, let mark = AppIconMark(rgba: pixels, width: side, height: side) else { return nil }
        // Black with the mask as its alpha: premultiplied, so the colour bytes stay zero.
        let bytes = mark.alpha.flatMap { [0, 0, 0, $0] }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cut = CGImage(width: mark.width, height: mark.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: mark.width * 4, space: sRGB,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let image = NSImage(cgImage: cut, size: NSSize(width: mark.width, height: mark.height))
        image.isTemplate = true
        return image
    }()
}
