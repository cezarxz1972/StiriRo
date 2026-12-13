import Foundation
import SwiftSoup

/// Finds the main video of an article page, verified against live pages (December 2026):
///
/// - Digi24, Știrile ProTV and Kanal D publish a JSON-LD `VideoObject` whose `contentUrl` is an MP4.
/// - Știrile ProTV and Kanal D also give an `embedUrl` (`/video/play/.../EMBED/`, `/video-embed/<id>`).
/// - Observator gives only an `embedUrl` (`guid.php?guid=...`) plus an `.ivmWrapper[data-guid]` slot;
///   the reader resolves its signed HLS stream on play (see `ObservatorVideo`).
/// - Agerpres and HotNews embed Facebook / YouTube iframes in the body.
///
/// Must run before junk removal strips iframes and `<video>` tags.
public enum VideoDetector {
    public static func detect(in document: Document, baseURL: URL) -> ArticleVideo? {
        if let video = fromStructuredData(document, baseURL: baseURL) { return video }
        if let video = fromVideoTags(document, baseURL: baseURL) { return video }
        if let video = fromIframes(document, baseURL: baseURL) { return video }
        return fromObservatorWrapper(document)
    }

    // MARK: JSON-LD

    static func fromStructuredData(_ document: Document, baseURL: URL) -> ArticleVideo? {
        guard let scripts = try? document.select("script[type=application/ld+json]") else { return nil }
        for script in scripts {
            let json = script.data()
            guard let data = json.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            else { continue }
            for object in videoObjects(in: root) {
                let content = (object["contentUrl"] as? String).flatMap { url($0, baseURL) }
                let embed = (object["embedUrl"] as? String).flatMap { url($0, baseURL) }
                let poster = thumbnail(object["thumbnailUrl"]).flatMap { url($0, baseURL) }
                let title = object["name"] as? String
                if let content, isStream(content) {
                    return ArticleVideo(kind: .stream, url: content, embedURL: embed, posterURL: poster, title: title)
                }
                if let embed {
                    return ArticleVideo(kind: .embed, url: embed, posterURL: poster, title: title)
                }
            }
        }
        return nil
    }

    /// Walks arbitrarily nested JSON-LD (`@graph`, arrays, `video` properties) for VideoObjects.
    static func videoObjects(in value: Any) -> [[String: Any]] {
        if let array = value as? [Any] { return array.flatMap(videoObjects) }
        guard let object = value as? [String: Any] else { return [] }
        var found: [[String: Any]] = []
        let type = object["@type"]
        if (type as? String) == "VideoObject" || (type as? [String])?.contains("VideoObject") == true {
            found.append(object)
        }
        for key in ["@graph", "video", "associatedMedia", "mainEntity"] {
            if let nested = object[key] { found += videoObjects(in: nested) }
        }
        return found
    }

    private static func thumbnail(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let array = value as? [Any] { return array.first.flatMap(thumbnail) }
        if let object = value as? [String: Any] { return object["url"] as? String }
        return nil
    }

    // MARK: <video> / <source>

    static func fromVideoTags(_ document: Document, baseURL: URL) -> ArticleVideo? {
        guard let elements = try? document.select("video[src], video source[src]") else { return nil }
        for element in elements {
            guard let src = try? element.attr("src"), let link = url(src, baseURL), isStream(link) else { continue }
            let videoTag = element.tagName() == "video" ? element : element.parent()
            let poster = (try? videoTag?.attr("poster")).flatMap { url($0, baseURL) }
            return ArticleVideo(kind: .stream, url: link, posterURL: poster)
        }
        return nil
    }

    // MARK: Iframes

    /// Hosts and paths that are video players (not ads, maps or social posts).
    static func isVideoEmbed(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? ""
        let path = url.path().lowercased()
        if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") { return path.hasPrefix("/embed/") }
        if host.hasSuffix("player.vimeo.com") || host.hasSuffix("dailymotion.com") { return true }
        if host.hasSuffix("facebook.com") { return path.contains("/plugins/video") }
        if host.hasSuffix("stirileprotv.ro") { return path.contains("/video/play/") }
        if host.hasSuffix("observatornews.ro") { return path.contains("guid.php") }
        if host.hasSuffix("kanald.ro") { return path.contains("video-embed") }
        if host.hasSuffix("digi24.ro") || host.hasSuffix("iw.ro") { return path.contains("video") }
        return false
    }

    static func fromIframes(_ document: Document, baseURL: URL) -> ArticleVideo? {
        guard let iframes = try? document.select("iframe") else { return nil }
        for iframe in iframes {
            let src = (try? iframe.attr("src")).flatMap { $0.isEmpty ? nil : $0 } ?? (try? iframe.attr("data-src")) ?? ""
            guard let link = url(src, baseURL), isVideoEmbed(link) else { continue }
            return ArticleVideo(kind: .embed, url: link)
        }
        return nil
    }

    // MARK: Observator player placeholder

    /// `<div class="ivmWrapper" data-guid="…">`: Observator's player slot when JSON-LD is missing.
    static func fromObservatorWrapper(_ document: Document) -> ArticleVideo? {
        guard let wrapper = try? document.select(".ivmWrapper[data-guid]").first(),
              let guid = try? wrapper.attr("data-guid"), let embed = ObservatorVideo.embedPageURL(guid: guid) else { return nil }
        return ArticleVideo(kind: .embed, url: embed)
    }

    // MARK: Helpers

    static func isStream(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "mp4" || ext == "m3u8" || ext == "m4v"
    }

    /// Safe absolute HTTPS URL or nil (see `VideoURLNormalizer`).
    private static func url(_ string: String, _ base: URL) -> URL? {
        VideoURLNormalizer.normalize(string, relativeTo: base)
    }
}
