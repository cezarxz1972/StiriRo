import AppKit
import StiriCore

/// Official provider logos bundled in Resources/Logos (rasterized at 160 px height from the
/// outlets' own SVG/PNG assets by scripts/rasterize-logos.swift). Decoded once, on first use,
/// and kept for the app's lifetime: nine small images, about 2 MB in all, never fetched.
@MainActor
enum LogoStore {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []

    /// Full horizontal logo, or the official dark variant when `dark` and one exists.
    static func logo(for source: NewsSource, dark: Bool) -> NSImage? {
        if dark, let variant = source.darkLogoResource, let image = image(named: variant) { return image }
        return image(named: source.logoResource)
    }

    /// Compact square mark (the outlet's own symbol/favicon artwork, or its square logo).
    static func mark(for source: NewsSource) -> NSImage? {
        image(named: source.logoIsSquare ? source.logoResource : "\(source.logoResource)-mark")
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
