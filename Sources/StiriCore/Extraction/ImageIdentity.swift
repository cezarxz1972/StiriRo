import Foundation

/// Recognises the same photo behind different URLs, so the lead picture is never shown twice.
///
/// Outlets serve one file through resizers (`?w=`, `?resize=`), CDN size suffixes
/// (`-1024x576`, `-scaled`, `-e1770406281220`) and image proxies that carry the original address
/// inside the URL (Observator `?u=`, Economedia / G4Media thumbor paths, Digi24's base64 gateway).
public enum ImageIdentity {
    public static func same(_ a: URL, _ b: URL) -> Bool {
        if a == b { return true }
        let first = key(a), second = key(b)
        if first == second { return true }
        // The same upload under another folder or host; generic names ("image", "1") prove nothing.
        let name = first.split(separator: "/").last ?? ""
        let other = second.split(separator: "/").last ?? ""
        return name == other && name.count >= 8 && name.contains(where: { $0.isNumber || $0 == "-" || $0 == "_" })
    }

    /// Lowercased path of the original file, without extension, size suffixes or query.
    public static func key(_ url: URL) -> String {
        var path = original(url).path(percentEncoded: false).lowercased()
        while path.contains("//") { path = path.replacing("//", with: "/") }
        if let dot = path.lastIndex(of: "."), path.distance(from: dot, to: path.endIndex) <= 6, !path[dot...].contains("/") {
            path = String(path[..<dot])
        }
        // "-scaled-1024x576", "-e1770406281220-300x200": strip every trailing marker.
        while let range = path.firstRange(of: /(?:[-_]\d{2,4}x\d{2,4}|-scaled|-e\d{10,}|-rotated)$/) {
            path.removeSubrange(range)
        }
        return path
    }

    /// The original address carried inside a proxy URL, or the URL itself.
    static func original(_ url: URL, depth: Int = 0) -> URL {
        guard depth < 3 else { return url }
        let inner = digi24Source(url) ?? queryTarget(url) ?? pathTarget(url)
        guard let inner else { return url }
        return original(inner, depth: depth + 1)
    }

    /// `s.iw.ro/gateway/g/<base64, cut by slashes>/x.thumb.jpg` → its `fileSource`.
    private static func digi24Source(_ url: URL) -> URL? {
        let path = url.path()
        guard let marker = path.range(of: "/gateway/g/") else { return nil }
        var encoded = String(path[marker.upperBound...])
        if let dot = encoded.firstIndex(of: ".") { encoded = String(encoded[..<dot]) }
        encoded = encoded.replacing("/", with: "").replacing("-", with: "+").replacing("_", with: "/").replacing("%3D", with: "=")
        encoded = encoded.replacing("=", with: "")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              let items = URLComponents(string: "https://x/?" + String(decoding: data, as: UTF8.self))?.queryItems,
              let source = items.first(where: { $0.name == "fileSource" })?.value else { return nil }
        return URL(string: source)
    }

    private static func queryTarget(_ url: URL) -> URL? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        return items.lazy.compactMap { item in
            item.value.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        }.first
    }

    private static func pathTarget(_ url: URL) -> URL? {
        let path = url.path()
        guard let range = path.range(of: "https?(?:%3A|:)(?:%2F|/){1,2}", options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(path[range.lowerBound...]).removingPercentEncoding.flatMap { URL(string: $0) }
    }
}
