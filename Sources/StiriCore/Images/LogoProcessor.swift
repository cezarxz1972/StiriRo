#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How a logo's artwork reads on light and dark surfaces.
public struct LogoAppearance: Sendable, Equatable {
    /// Transparent background with dark artwork: invisible on dark cards without a light plate.
    public var isDarkArtwork: Bool
    /// Transparent background with light / white artwork: needs a dark plate in Light Mode.
    public var isLightArtwork: Bool
    /// Wider than tall (a wordmark) rather than a square icon.
    public var isWide: Bool

    public init(isDarkArtwork: Bool = false, isLightArtwork: Bool = false, isWide: Bool = false) {
        self.isDarkArtwork = isDarkArtwork
        self.isLightArtwork = isLightArtwork
        self.isWide = isWide
    }
}

/// A validated, downsampled custom-source logo ready for `CustomLogos/`.
public struct ProcessedLogo: Sendable {
    public var pngData: Data
    public var width: Int
    public var height: Int
    /// Dominant saturated colour "#RRGGBB" (the source's accent), when the logo has one.
    public var accentHex: String?
    public var appearance: LogoAppearance
}

/// Decodes a downloaded logo with ImageIO (largest frame of an .ico), downsamples it to at most
/// 256 px keeping aspect ratio and transparency, re-encodes it as PNG and measures it.
public enum LogoProcessor {
    public static let maxPixelSize = 256

    public static func process(_ data: Data) -> ProcessedLogo? {
        guard LogoImageValidator.format(of: data) != nil else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0 else { return nil }
        // .ico files hold several sizes: take the largest.
        var bestIndex = 0
        var bestWidth = 0
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let width = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
            if width > bestWidth {
                bestWidth = width
                bestIndex = index
            }
        }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, thumbnailOptions),
              image.width >= 16, image.height >= 16 else { return nil }
        guard let png = pngData(image) else { return nil }
        let measured = measure(image)
        return ProcessedLogo(pngData: png, width: image.width, height: image.height, accentHex: measured.accent,
                             appearance: measured.appearance)
    }

    public static func pngData(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Appearance of an already-cached logo file (cheap: a 32×32 sample).
    public static func appearance(ofPNG data: Data) -> LogoAppearance {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return LogoAppearance() }
        return measure(image).appearance
    }

    static func measure(_ image: CGImage) -> (appearance: LogoAppearance, accent: String?) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        let isWide = Double(image.width) / Double(max(1, image.height)) > 1.6
        guard drawn else { return (LogoAppearance(isWide: isWide), nil) }
        var transparent = 0, opaque = 0
        var lostOnDark = 0, lostOnLight = 0
        var red = 0.0, green = 0.0, blue = 0.0, saturatedCount = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            if alpha < 0.1 { transparent += 1; continue }
            guard alpha > 0.5 else { continue }
            opaque += 1
            // Un-premultiply.
            let r = Double(pixels[index]) / 255 / alpha, g = Double(pixels[index + 1]) / 255 / alpha, b = Double(pixels[index + 2]) / 255 / alpha
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let relative = Contrast.luminance(red: r, green: g, blue: b)
            if Contrast.ratio(relative, Contrast.darkCard) < 2 { lostOnDark += 1 }
            if Contrast.ratio(relative, 1) < 1.5 { lostOnLight += 1 }
            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC == 0 ? 0 : (maxC - minC) / maxC
            if saturation > 0.35, lum > 0.12, lum < 0.85 {
                red += r; green += g; blue += b; saturatedCount += 1
            }
        }
        let total = Double(side * side)
        let hasTransparentBackground = Double(transparent) / total > 0.2
        // Counted per pixel, not averaged: black lettering next to a bright symbol still needs a plate.
        func isMuch(_ count: Int) -> Bool { opaque > 0 && Double(count) / Double(opaque) > 0.3 }
        let appearance = LogoAppearance(
            isDarkArtwork: hasTransparentBackground && isMuch(lostOnDark),
            isLightArtwork: hasTransparentBackground && isMuch(lostOnLight),
            isWide: isWide)
        var accent: String?
        if saturatedCount >= Double(max(4, opaque / 20)) {
            let hex = (UInt32(min(255, red / saturatedCount * 255)) << 16) | (UInt32(min(255, green / saturatedCount * 255)) << 8)
                | UInt32(min(255, blue / saturatedCount * 255))
            accent = CustomSource.hexString(hex)
        }
        return (appearance, accent)
    }
}
#endif
