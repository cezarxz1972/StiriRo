import AppKit
import StiriCore

/// Official provider logos bundled in Resources/Logos (rasterized at 160 px height from the
/// outlets' own SVG/PNG assets by scripts/rasterize-logos.swift). Decoded once, on first use,
/// and kept for the app's lifetime: nine small images, about 2 MB in all, never fetched.
///
/// Custom RSS sources use the logo discovered when they were added (≤ 256 px PNG in the
/// protected Application Support/StiriRO/CustomLogos folder), measured once so dark artwork
/// gets a light plate in Dark Mode (and white artwork a dark plate in Light Mode).
@MainActor
enum LogoStore {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []
    private static var customCache: [String: (image: NSImage, appearance: LogoAppearance)] = [:]
    private static var customMissing: Set<String> = []

    /// Full horizontal logo, or the official dark variant when `dark` and one exists.
    static func logo(for source: NewsSource, dark: Bool) -> NSImage? {
        if source.isCustom { return custom(source)?.image }
        if dark, let variant = source.darkLogoResource, let image = image(named: variant) { return image }
        return image(named: source.logoResource)
    }

    /// Compact square mark (the outlet's own symbol/favicon artwork, or its square logo).
    static func mark(for source: NewsSource) -> NSImage? {
        if source.isCustom { return custom(source)?.image }
        return image(named: source.logoIsSquare ? source.logoResource : "\(source.logoResource)-mark")
    }

    /// How a custom logo reads on light / dark surfaces (default for built-in outlets).
    static func appearance(for source: NewsSource) -> LogoAppearance {
        source.isCustom ? custom(source)?.appearance ?? LogoAppearance() : LogoAppearance()
    }

    /// Forgets decoded custom logos (after "Actualizează logo" or a deletion).
    static func invalidateCustomLogos() {
        customCache.removeAll()
        customMissing.removeAll()
    }

    private static func custom(_ source: NewsSource) -> (image: NSImage, appearance: LogoAppearance)? {
        guard let filename = source.custom?.logoFilename else { return nil }
        if let cached = customCache[filename] { return cached }
        guard !customMissing.contains(filename) else { return nil }
        guard let data = CustomLogoStorage.standard.read(filename), let image = NSImage(data: data), image.isValid else {
            customMissing.insert(filename)
            return nil
        }
        let entry = (image, LogoProcessor.appearance(ofPNG: data))
        customCache[filename] = entry
        return entry
    }

    private static func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        guard !missing.contains(name),
              let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Logos"),
              let image = NSImage(contentsOf: url), image.isValid
        else {
            missing.insert(name)
            return nil
        }
        cache[name] = image
        return image
    }
}
