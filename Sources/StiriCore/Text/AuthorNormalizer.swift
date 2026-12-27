import Foundation

/// Cleans byline strings into a person's (or desk's) name.
///
/// "De Ion Popescu" → "Ion Popescu", "Autor: Ana Ionescu" → "Ana Ionescu",
/// "  Redactor:   Maria  Pop " → "Maria Pop", "Reporter: Ion Pop | 12.12.2026" → "Ion Pop".
/// Rejects URLs, e-mails, dates and their labels, numeric ids (cXense "717") and long sentences.
public enum AuthorNormalizer {
    /// Longest first, so "editor online:" wins over "editor".
    private static let prefixes = [
        "scris de", "articol de", "articol scris de", "text si foto", "autor articol", "autori:", "autorul:", "autor:", "autor",
        "redactor online:", "redactor online", "redactor:", "redactor", "editor online:", "editor online", "editor:", "editor",
        "reporter:", "reporter", "reporteri:", "corespondent:", "corespondent", "corespondenta:", "corespondenta",
        "realizator:", "realizat de", "semnat de", "de către", "de catre", "de:", "by", "de", "text:", "text de", "foto:", "sursa:",
    ]

    /// What stands where a name would, on pages without one (Digi24 until 2020: "Data publicării: 26.05.2014 23:48").
    private static let dateLabels = ["data publicarii", "data actualizarii", "data articolului", "ultima actualizare", "publicat", "actualizat"]

    private static let domains: Set<String> = ["ro", "com", "net", "org", "eu", "info", "tv", "md", "news"]

    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var name = HTMLText.plainText(raw)
        guard !name.isEmpty else { return nil }
        var changed = true
        while changed {
            changed = false
            let lower = RomanianText.foldKeepingPunctuation(name)
            for prefix in prefixes where lower.hasPrefix(prefix) {
                let rest = name.dropFirst(prefix.count)
                // A word prefix must be followed by a separator ("De Ion", not "Decebal").
                guard prefix.hasSuffix(":") || rest.first.map({ $0 == " " || $0 == ":" }) == true else { continue }
                name = String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " :-–—|,").union(.whitespaces))
                changed = true
                break
            }
        }
        // Drop trailing "| 12.12.2026" style noise and the "Publicat..." tail some sites append.
        if let cut = name.firstIndex(where: { $0 == "|" || $0 == "•" || $0 == "\n" }) { name = String(name[..<cut]) }
        for tail in [" publicat", " actualizat", " data publicarii", " data publicării", " data actualizării", " data actualizarii"] {
            if let range = name.range(of: tail, options: .caseInsensitive) { name = String(name[..<range.lowerBound]) }
        }
        // A trailing date ("Ion Pop 12.12.2026", "Ion Pop, 5 decembrie 2023 14:20").
        if let range = name.range(of: #"[,\s]+\d{1,2}[./ ]\S+[./ ]\d{4}.*$"#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        name = HTMLText.collapseWhitespace(name.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–—[]()").union(.whitespaces)))
        // "R.V." keeps its last point.
        if name.count <= 8, name.contains("."), name.wholeMatch(of: /(?:\p{Lu}\. ?)+\p{Lu}/) != nil { name += "." }
        guard name.count >= 2, name.count <= 80 else { return nil }
        let lower = name.lowercased(), folded = RomanianText.foldKeepingPunctuation(lower)
        if dateLabels.contains(where: { folded == $0 || folded.hasPrefix($0 + " ") || folded.hasPrefix($0 + ":") }) { return nil }
        // A bare prefix word ("De", "Autor") is not a name.
        if prefixes.contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":")) == folded }) { return nil }
        if lower.contains("http") || lower.contains("www.") || lower.contains("@") { return nil }
        if name.split(separator: " ").count > 8 { return nil }
        if name.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) { return nil }
        // cXense / Parse.ly ids ("717", "c0d5469e40"): one token mixing digits, no spaces.
        if !name.contains(" "), name.contains(where: \.isNumber) { return nil }
        // An account's name ("adelin.dumitru", Digi24 2012), not a site's ("hotnews.ro").
        if let account = name.wholeMatch(of: /(\p{Ll}{2,})\.(\p{Ll}{2,})/), !domains.contains(String(account.output.2)) {
            return "\(account.output.1.capitalized) \(account.output.2.capitalized)"
        }
        return name
    }

    /// True for editorial-desk bylines ("Redacția Digi24", "Agerpres", "HotNews.ro").
    public static func isDesk(_ name: String) -> Bool {
        let folded = RomanianText.normalize(name)
        let deskWords = ["redactia", "redactie", "redactiei", "agerpres", "digi24", "digi 24", "hotnews", "observator", "kanal d",
                         "kanald", "stirile protv", "protv", "pro tv", "antena", "desk", "editorial", "staff", "admin", "news ro"]
        if deskWords.contains(where: { folded.contains($0) }) { return true }
        // A custom source's own name as byline ("G4Media.ro", "Economedia") is its desk.
        if CustomSourceRegistry.shared.all.contains(where: { isOwnName(folded, of: $0) }) { return true }
        return sectionNames.contains(folded.trimmingCharacters(in: .whitespaces))
    }

    /// HotNews (and some WordPress themes) sign wire stories with the section they ran in.
    static let sectionNames = hotNewsSections.union([
        "stiri", "stirile", "redactie", "politic", "politica", "esential", "international", "externe", "extern", "intern",
        "actualitate", "economie", "economic", "sport", "social", "cultura", "sanatate", "educatie", "justitie", "opinii",
        "life", "monden", "tech", "stiinta", "administratie locala", "video", "live", "ultima ora",
    ])

    /// HotNews's sections with more than 250 stories (its REST list, December 2026).
    static let hotNewsSections: Set<String> = [
        "skip to content", "finante banci", "finante", "razboi in ucraina", "presa regionala 2007", "arhiva noiembrie 2007", "coronavirus",
        "subiectele zilei", "companii", "auto", "it", "media si publicitate", "energie", "burse", "fun", "business", "film", "radio tv", "telecom",
        "prin oras", "faze tari", "showbiz", "archive", "vedete", "magazin", "top news", "mediu", "utile", "doctorh actualitate", "horoscop",
        "eurofonduri", "muzica", "spatiul", "consumator", "smart woman", "infrastructura", "asigurari si pensii private", "superliga",
        "regional europe", "diaspora", "imobiliar", "gadget", "noticias", "stiintele vietii", "economia", "opinii analize", "tehnologie",
        "industrie feroviara", "uncategorized", "press review", "cariere", "acasa", "opinia specialistilor deloitte", "sociedad", "perspektiva",
        "politics", "defense", "blogul pwc romania", "terra", "fotbal", "alegeri prezidentiale 2025", "alegeri parlamentare 2016",
        "alegeri 2024", "pariuri publicitate", "copii parinti", "minte corp", "natural", "facem romania bine", "science", "dosare juridice",
        "meet your mep", "arheologie", "deportes", "tenis", "bucharest", "russia report", "startup cafe", "intreaba un medic", "style report",
        "haute culture", "recomandare de lectura",
    ]

    static func isOwnName(_ folded: String, of source: CustomSource) -> Bool {
        let name = RomanianText.normalize(source.name)
        let host = RomanianText.normalize((source.siteURL.host() ?? "").replacing("www.", with: ""))
        let stem = host.split(separator: " ").first.map(String.init) ?? host
        return (!name.isEmpty && folded.contains(name)) || (stem.count >= 4 && folded.replacing(" ", with: "").contains(stem))
    }

    /// "M.I.", "A.C", "I. I.": initials only (Digi24 / Observator link texts).
    public static func isInitials(_ name: String) -> Bool {
        let letters = name.filter(\.isLetter)
        guard !letters.isEmpty, letters.count <= 4 else { return false }
        return name.contains(".") || letters.allSatisfy(\.isUppercase)
    }

    /// "maria-isopescu" / "iulia-iancu-id133.html" → "Maria Isopescu" / "Iulia Iancu"
    /// (author archive slugs; diacritics are not in the slug).
    public static func name(fromAuthorSlug slug: String) -> String? {
        var stem = slug.split(separator: "/").last.map(String.init) ?? slug
        if let dot = stem.firstIndex(of: ".") { stem = String(stem[..<dot]) }
        if let range = stem.range(of: #"-id\d+$|-\d+$"#, options: .regularExpression) { stem.removeSubrange(range) }
        let words = stem.split(separator: "-").filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
        guard (2...5).contains(words.count) else { return nil }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }

    /// Individual names of a multi-author byline: "Ion Popescu, Maria Ionescu" / "Ion Pop și Ana Ene".
    public static func split(_ byline: String) -> [String] {
        let separated = byline
            .replacingOccurrences(of: #"\s+(și|si|and|&)\s+"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "/" })
        let names = separated.compactMap { normalize(String($0)) }
        return names.isEmpty ? [byline] : names
    }

    /// Prefers a named journalist over initials, and both over a desk byline.
    public static func best(_ candidates: [String?]) -> String? {
        let names = candidates.compactMap(normalize)
        return names.first { !isDesk($0) && !isInitials($0) }
            ?? names.first { !isDesk($0) }
            ?? names.first
    }
}
