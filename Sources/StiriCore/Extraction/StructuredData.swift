import Foundation
import SwiftSoup

/// Fields read from the page's JSON-LD (`NewsArticle`, `LiveBlogPosting`, …).
struct StructuredData {
    var headline: String?
    var articleBody: String?
    var author: String?
    var datePublished: String?
    var image: String?

    init(document: Document) {
        guard let scripts = try? document.select("script[type=application/ld+json]") else { return }
        for script in scripts {
            guard let data = script.data().data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let article = Self.findArticle(in: json) else { continue }
            headline = headline ?? article["headline"] as? String
            articleBody = articleBody ?? article["articleBody"] as? String
            datePublished = datePublished ?? article["datePublished"] as? String
            author = author ?? Self.name(from: article["author"])
            image = image ?? Self.imageURL(from: article["image"])
            if articleBody != nil { break }
        }
    }

    static func findArticle(in json: Any) -> [String: Any]? {
        if let array = json as? [Any] {
            return array.lazy.compactMap(findArticle).first
        }
        guard let dict = json as? [String: Any] else { return nil }
        if let graph = dict["@graph"], let found = findArticle(in: graph) { return found }
        let type = (dict["@type"] as? String) ?? ((dict["@type"] as? [String])?.joined(separator: " ") ?? "")
        return type.contains("Article") || type.contains("LiveBlogPosting") ? dict : nil
    }

    static func name(from value: Any?) -> String? {
        if let string = value as? String { return string }
        if let dict = value as? [String: Any] { return dict["name"] as? String }
        if let array = value as? [Any] {
            let names = array.compactMap { name(from: $0) }
            // Romanian multi-author byline: "Ion Pop, Ana Ene".
            return names.isEmpty ? nil : names.joined(separator: ", ")
        }
        return nil
    }

    /// The `@graph` node whose `@id` is `id` (Yoast-style `author: {"@id": …}` references).
    static func node(withID id: String, in json: Any) -> [String: Any]? {
        if let array = json as? [Any] { return array.lazy.compactMap { node(withID: id, in: $0) }.first }
        guard let dict = json as? [String: Any] else { return nil }
        if dict["@id"] as? String == id, dict["name"] != nil { return dict }
        if let graph = dict["@graph"] { return node(withID: id, in: graph) }
        return nil
    }

    private static func imageURL(from value: Any?) -> String? {
        if let string = value as? String { return string }
        if let dict = value as? [String: Any] { return dict["url"] as? String }
        if let array = value as? [Any] { return array.lazy.compactMap { imageURL(from: $0) }.first }
        return nil
    }
}
