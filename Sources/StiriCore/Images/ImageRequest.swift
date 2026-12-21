import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Builds thumbnail requests. Several outlets' CDNs refuse an image asked for without the page it
/// belongs to (hotlink protection), so every request names the outlet's site as `Referer`.
public enum ImageRequest {
    /// CDN host suffix → the outlet whose pages embed it.
    static let referers: [(suffix: String, referer: String)] = [
        ("knd.ro", "https://www.kanald.ro/"),
        ("kanald.ro", "https://www.kanald.ro/"),
        ("observatornews.ro", "https://observatornews.ro/"),
        ("antenaplay.ro", "https://observatornews.ro/"),
        ("iw.ro", "https://www.digi24.ro/"),
        ("digi24.ro", "https://www.digi24.ro/"),
        ("stirileprotv.ro", "https://stirileprotv.ro/"),
        ("agerpres.ro", "https://agerpres.ro/"),
        ("hotnews.ro", "https://hotnews.ro/"),
    ]

    /// The outlet's site for a known CDN, else the image's own origin.
    public static func referer(for url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        if let known = referers.first(where: { host == $0.suffix || host.hasSuffix("." + $0.suffix) }) { return known.referer }
        return "\(url.scheme ?? "https")://\(host)/"
    }

    public static func make(_ url: URL) -> URLRequest {
        // App Transport Security refuses plain http; every outlet's CDN serves https.
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        if components?.scheme?.lowercased() == "http" { components?.scheme = "https" }
        var request = URLRequest(url: components?.url ?? url)
        request.setValue("image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        if let referer = referer(for: url) { request.setValue(referer, forHTTPHeaderField: "Referer") }
        return request
    }
}
