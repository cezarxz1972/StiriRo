import Foundation

/// Maps each outlet's own taxonomy (RSS `<category>` or URL path) to `NewsCategory`.
public enum CategoryClassifier {
    public static func classify(source: NewsSource, rawCategory: String?, url: URL) -> NewsCategory {
        let raw = RomanianText.normalize(rawCategory ?? "")
        let path = url.path().lowercased()

        if let fromRaw = fromRawCategory(raw) {
            return fromRaw
        }
        if let fromPath = fromPath(path) {
            return fromPath
        }
        // Digi24 articles directly under /stiri/<slug> are general news.
        if source == .digi24, path.hasPrefix("/stiri/") {
            return .actualitate
        }
        // Kanal D is an entertainment broadcaster: unclassified items are "divers".
        if source == .kanald { return .divers }
        return raw.isEmpty && source != .digi24 ? .actualitate : .divers
    }

    private static func fromRawCategory(_ raw: String) -> NewsCategory? {
        guard !raw.isEmpty else { return nil }
        if raw.contains("extern") || raw.contains("mapamond") || raw.contains("international") { return .extern }
        if raw.contains("politic") { return .politica }
        if raw.contains("econom") || raw.contains("financ") || raw.contains("bani") { return .economie }
        if raw.contains("sport") { return .sport }
        if raw.contains("stiint") || raw.contains("ilikeit") || raw.contains("tech") || raw.contains("it ") {
            return .techStiinta
        }
        let general = ["actual", "social", "eveniment", "vremea", "justit", "sanatat", "educat"]
        if general.contains(where: raw.contains) { return .actualitate }
        return .divers
    }

    private static func fromPath(_ path: String) -> NewsCategory? {
        let rules: [(String, NewsCategory)] = [
            ("/politica", .politica), ("/politic/", .politica),
            ("/externe", .extern), ("/extern/", .extern), ("/international", .extern), ("/mapamond", .extern),
            ("/economie", .economie), ("/economic", .economie), ("/financiar", .economie),
            ("/sport", .sport),
            ("/sci-tech", .techStiinta), ("/stiinta", .techStiinta), ("/ilikeit", .techStiinta), ("/tehnologie", .techStiinta),
            ("/actualitate", .actualitate), ("/eveniment", .actualitate), ("/social", .actualitate),
        ]
        return rules.first { path.contains($0.0) }?.1
    }
}
