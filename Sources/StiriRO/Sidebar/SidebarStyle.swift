import AppKit
import StiriCore
import SwiftUI

/// Apple News' sidebar in numbers, measured on its window on macOS 27: each distance is taken from
/// the left edge of the selection.
struct SidebarMetrics {
    let rowHeight: CGFloat
    let textSize: CGFloat
    /// Apple News sets the selected title in semibold that stays at 13 points beside large icons.
    var selectedTextSize: CGFloat { min(textSize, 13) }
    /// Height of a section's title with the space around it.
    let headerHeight: CGFloat
    /// Left edge of logos, tiles and section titles.
    let tileStart: CGFloat
    /// Start of the title beside a logo or tile.
    let tileTitle: CGFloat
    let symbolCentre: CGFloat
    /// Start of the title beside a symbol.
    let symbolTitle: CGFloat
    let symbolSize: CGFloat
    /// Side of an outlet's logo or a section's tile.
    let tileSize: CGFloat

    /// Apple News follows "Sidebar icon size" in System Settings › Appearance, so NewsRo does too.
    init(_ size: SidebarRowSize) {
        switch size {
        case .small:
            (rowHeight, textSize, headerHeight, symbolSize, tileSize) = (24, 11, 34, 14, 16)
            (tileStart, tileTitle, symbolCentre, symbolTitle) = (6, 28, 15, 32)
        case .large:
            (rowHeight, textSize, headerHeight, symbolSize, tileSize) = (40, 15, 50, 18, 20)
            (tileStart, tileTitle, symbolCentre, symbolTitle) = (9, 36.5, 23, 43.5)
        default:
            (rowHeight, textSize, headerHeight, symbolSize, tileSize) = (32, 13, 42, 18, 20)
            (tileStart, tileTitle, symbolCentre, symbolTitle) = (6, 32, 18.5, 38)
        }
    }

    /// Space between the selection and the sidebar's edges.
    static let inset: CGFloat = 10
    static let selectionRadius: CGFloat = 8
    /// Folding a section: Apple News slides its rows under the title in a quarter of a second.
    static let fold = Animation.easeInOut(duration: 0.25)
}

/// Apple News' sidebar colours, as its window shows them in Dark and Light Mode.
enum SidebarColors {
    /// Every symbol, and the selected row.
    static let pink = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(displayP3Red: 1, green: 79 / 255, blue: 119 / 255, alpha: 1)
            : NSColor(srgbRed: 1, green: 45 / 255, blue: 85 / 255, alpha: 1)
    })
    /// Titles: pure white and black, a little stronger than the system's label colour.
    static let title = Color(light: 0x000000, dark: 0xFFFFFF)
    /// The selected row while a story covers its page, or another app is in front.
    static let quietSelection = title.opacity(0.07)
    static let sectionTitle = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.33) : NSColor(white: 0, alpha: 0.41)
    })
    /// Symbols and titles while another app is in front.
    static let inactive = title.opacity(0.55)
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
        let bytes = mark.alpha.flatMap { [UInt8](arrayLiteral: 0, 0, 0, $0) }
        guard let provider = CGDataProvider(data: Data(bytes) as NSData),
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
