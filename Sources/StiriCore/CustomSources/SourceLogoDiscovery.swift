import Foundation
import SwiftSoup

/// One possible logo for a custom source, in quality order.
public struct LogoCandidate: Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        /// JSON-LD `NewsMediaOrganization` / `Organization` / `publisher` → `logo`.
        case structuredData = 0
        /// A large (≥ 96 px or unknown size) feed image: RSS `<channel><image>`, Atom `<logo>`.
        case feedImage
        /// `apple-touch-icon` (largest first).
        case touchIcon
        /// `<link rel=icon type=image/png sizes>` ≥ 64 px, `msapplication-TileImage`.
        case pngIcon
        /// The header `<img>` whose class / id / alt says logo (not ads or partners).
        case headerImage
        /// Small feed image (WordPress `cropped-…-32x32.png`) or small PNG icon.
        case smallIcon
        /// `/favicon.ico`: only when nothing better exists.
        case favicon

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public var url: URL
    public var kind: Kind
    /// Declared pixel size (`sizes="180x180"`, `-192x192` file suffix), when known.
    public var size: Int?

    public init(url: URL, kind: Kind, size: Int? = nil) {
        self.url = url
        self.kind = kind
        self.size = size
    }
}

/// Finds the sharpest real logo of a site (never a blurry 16×16 favicon when a real logo
/// exists): JSON-LD publisher logo, then the feed's channel image, then touch / PNG icons
/// (largest first) and the header logo image, then `/favicon.ico`.
public enum SourceLogoDiscovery {
    /// Ordered, de-duplicated candidates from the homepage HTML and the feed's channel.
    public static func candidates(homepageHTML html: String?, siteURL: URL, channel: FeedChannel?) -> [LogoCandidate] {
        var found: [LogoCandidate] = []
        let base = siteURL
        func add(_ string: String?, _ kind: LogoCandidate.Kind, size: Int? = nil) {
            guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty,
                  !string.lowercased().hasPrefix("data:"),
                  let url = URL(string: string.hasPrefix("//") ? "https:" + string : string, relativeTo: base)?.absoluteURL,
                  url.scheme?.hasPrefix("http") == true else { return }
            let declared = size ?? sizeFromFileName(url)
            found.append(LogoCandidate(url: url, kind: kind, size: declared))
        }

        if let html, let document = try? SwiftSoup.parse(html, base.absoluteString) {
            for logo in structuredDataLogos(document: document, siteHost: base.host()) { add(logo, .structuredData) }
            for link in (try? document.select("link[rel][href]").array()) ?? [] {
                let rel = ((try? link.attr("rel")) ?? "").lowercased()
                let href = (try? link.attr("href")) ?? ""
                let sizes = largestSize(((try? link.attr("sizes")) ?? ""))
                let type = ((try? link.attr("type")) ?? "").lowercased()
                if rel.contains("apple-touch-icon") {
                    add(href, .touchIcon, size: sizes)
                } else if rel.split(separator: " ").contains("icon") {
                    if href.lowercased().hasSuffix(".svg") || type.contains("svg") { continue }
                    let size = sizes ?? sizeFromFileName(URL(string: href))
                    let isPNG = type.contains("png") || href.lowercased().contains(".png")
                    if isPNG, (size ?? 0) >= 64 { add(href, .pngIcon, size: size) } else if !href.lowercased().hasSuffix(".ico") {
                        add(href, .smallIcon, size: size)
                    } else {
                        add(href, .favicon, size: size)
                    }
                }
            }
            if let tile = try? document.select("meta[name=msapplication-TileImage]").first()?.attr("content") {
                add(tile, .pngIcon, size: sizeFromFileName(URL(string: tile)) ?? 144)
            }
            for image in headerLogoImages(document: document) { add(image, .headerImage) }
        }

        if let channel {
            for image in [channel.imageURL, channel.iconURL].compactMap({ $0 }) {
                let size = sizeFromFileName(URL(string: image))
                // WordPress site icons are generated at 32 / 180 / 192 / 270 / 512 px from the same
                // upload: ask for the largest first (a missing size simply fails validation).
                for upgraded in wordPressSiteIconVariants(image) { add(upgraded.url, .feedImage, size: upgraded.size) }
                add(image, (size ?? 512) >= 96 ? .feedImage : .smallIcon, size: size)
            }
        }
        add("/favicon.ico", .favicon, size: 16)

        // Stable order: kind, then larger declared size first.
        var seen = Set<String>()
        return found.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.kind != rhs.element.kind { return lhs.element.kind < rhs.element.kind }
                let a = lhs.element.size ?? 0, b = rhs.element.size ?? 0
                if a != b { return a > b }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
            .filter { seen.insert($0.url.absoluteString).inserted }
    }

    // MARK: JSON-LD

    static let organizationTypes: Set<String> = ["newsmediaorganization", "organization", "corporation", "onlinebusiness", "localbusiness"]

    /// Publisher / organization logos from every `application/ld+json` block (also `@graph`).
    static func structuredDataLogos(document: Document, siteHost: String?) -> [String] {
        var logos: [(String, Bool)] = []
        for script in (try? document.select("script[type=application/ld+json]").array()) ?? [] {
            let json = script.data()
            guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) else { continue }
            collect(object, into: &logos, siteHost: siteHost, isPublisher: false)
        }
        // Organizations of the site itself first.
        return logos.sorted { $0.1 && !$1.1 }.map(\.0)
    }

    private static func collect(_ object: Any, into logos: inout [(String, Bool)], siteHost: String?, isPublisher: Bool) {
        if let array = object as? [Any] {
            for element in array { collect(element, into: &logos, siteHost: siteHost, isPublisher: isPublisher) }
            return
        }
        guard let dict = object as? [String: Any] else { return }
        let types: [String] = ((dict["@type"] as? String).map { [$0] } ?? (dict["@type"] as? [String]) ?? []).map { $0.lowercased() }
        if isPublisher || types.contains(where: organizationTypes.contains), let logo = logoURL(dict["logo"]) {
            let url = (dict["url"] as? String).flatMap(URL.init(string:))?.host()
            let own = siteHost.map { host in url.map { bare($0) == bare(host) } ?? true } ?? true
            logos.append((logo, own))
        }
        if let graph = dict["@graph"] { collect(graph, into: &logos, siteHost: siteHost, isPublisher: false) }
        if let publisher = dict["publisher"] { collect(publisher, into: &logos, siteHost: siteHost, isPublisher: true) }
    }

    private static func bare(_ host: String) -> String {
        host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
    }

    /// `"logo": "…"`, `{"url": "…"}`, `{"contentUrl": "…"}`, or an array of those.
    static func logoURL(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let dict = value as? [String: Any] {
            return (dict["url"] as? String) ?? (dict["contentUrl"] as? String)
        }
        if let array = value as? [Any] { return array.lazy.compactMap { logoURL($0) }.first }
        return nil
    }

    // MARK: Header logo image

    /// `<img>` inside the page header whose class / id / alt / src says "logo", excluding
    /// partner, sponsor, ad and app-store artwork.
    static func headerImageCandidates(document: Document) -> [Element] {
        let scopes = ["header img", "[class*=header] img", "[id*=header] img", "[class*=logo] img", "img[class*=logo]", "img[id*=logo]"]
        var result: [Element] = []
        for selector in scopes {
            for image in (try? document.select(selector).array()) ?? [] where !result.contains(image) { result.append(image) }
        }
        return result
    }

    static func headerLogoImages(document: Document) -> [String] {
        var urls: [String] = []
        for image in headerImageCandidates(document: document) {
            let src = ((try? image.attr("data-src")).flatMap { $0.isEmpty ? nil : $0 }) ?? ((try? image.attr("src")) ?? "")
            let descriptor = [((try? image.attr("class")) ?? ""), ((try? image.attr("id")) ?? ""), ((try? image.attr("alt")) ?? ""),
                              src, ((try? image.parent()?.attr("class")) ?? "")].joined(separator: " ").lowercased()
            guard descriptor.contains("logo") else { continue }
            let junk = ["partner", "sponsor", "advert", "banner", "app-store", "appstore", "google-play", "googleplay", "badge", "/ads/", "anpc", "sal.", "sol."]
            guard !junk.contains(where: descriptor.contains), !src.lowercased().hasSuffix(".svg") else { continue }
            urls.append(src)
            if urls.count == 2 { break }
        }
        return urls
    }

    // MARK: Sizes

    /// "180x180" / "16x16 32x32" → the largest edge; "any" → nil.
    static func largestSize(_ sizes: String) -> Int? {
        let values = sizes.lowercased().split(separator: " ").compactMap { token -> Int? in
            let parts = token.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
            return max(w, h)
        }
        return values.max()
    }

    /// `cropped-icon-150x150.png` → 150.
    static func sizeFromFileName(_ url: URL?) -> Int? {
        guard let name = url?.deletingPathExtension().lastPathComponent,
              let match = name.firstMatch(of: /-(\d{2,4})x(\d{2,4})$/) else { return nil }
        return max(Int(match.output.1) ?? 0, Int(match.output.2) ?? 0)
    }

    /// For a WordPress site icon (`…/cropped-<name>-32x32.png`): the 512 px original and the
    /// 270 / 192 / 180 px renditions WordPress always generates.
    static func wordPressSiteIconVariants(_ string: String) -> [(url: String, size: Int)] {
        guard string.contains("/wp-content/uploads/"), string.contains("cropped-"),
              let match = string.firstMatch(of: /-(\d{2,4})x(\d{2,4})(\.[A-Za-z]+)$/),
              let current = Int(match.output.1), current < 180 else { return [] }
        let stem = String(string[..<match.range.lowerBound])
        let ext = String(match.output.3)
        return [(stem + ext, 512), (stem + "-270x270" + ext, 270), (stem + "-192x192" + ext, 192), (stem + "-180x180" + ext, 180)]
    }
}

/// Checks downloaded logo bytes before they are decoded or stored.
public enum LogoImageValidator {
    public enum Format: String, Sendable {
        case png, jpeg, gif, webp, ico
    }

    public static let maxBytes = 2 * 1024 * 1024

    /// The image format, or nil for HTML error pages, empty / oversized files, SVG and other
    /// non-raster payloads.
    public static func format(of data: Data) -> Format? {
        guard data.count >= 16, data.count <= maxBytes else { return nil }
        let bytes = [UInt8](data.prefix(16))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if bytes.starts(with: Array("GIF8".utf8)) { return .gif }
        if bytes.starts(with: Array("RIFF".utf8)), bytes.count >= 12, Array(bytes[8..<12]) == Array("WEBP".utf8) { return .webp }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0x00]) { return .ico }
        return nil
    }
}
