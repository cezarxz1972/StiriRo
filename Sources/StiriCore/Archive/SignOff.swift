import Foundation

/// The journalist named inside a story when its byline is only the desk.
///
/// Wording seen on live Știrile ProTV pages (December 2026): "Rareș Năstase, corespondent Știrile
/// PROTV: …", "un reportaj de Cosmin Savu", "un reportaj semnat de Paula Herlo". Also read:
/// "Corespondent Știrile ProTV: Nume Prenume", "Reporter: Nume Prenume", "Material realizat de …"
/// and a line that only says "de Nume Prenume".
///
/// Interviews print "Corespondent ProTV: „…”" and "Reporter: Și ea când se întorcea?" before each
/// question; those name nobody and are not read as names.
public enum SignOff {
    /// Two or three capitalised words ("Paula Herlo", "Ana-Maria Pop").
    private static let name = "\\p{Lu}\\p{Ll}+(?:-\\p{Lu}\\p{Ll}+)?(?:[ ]\\p{Lu}\\p{Ll}+(?:-\\p{Lu}\\p{Ll}+)?){1,2}"
    /// A name ends the phrase: punctuation or the end of the line, never another word.
    private static let end = "(?=\\s*(?:[.,;|()„”\"–—-]|$))"
    private static let outlet = "(?:\\s+(?:al\\s+)?(?:Știrile|Știrilor|Stirile))?(?:\\s+[Pp][Rr][Oo]\\s?TV)?"

    /// Words that make a capitalised pair an organisation, not a person.
    private static let organisations: Set<String> = [
        "press", "news", "agency", "times", "post", "media", "television", "journal", "stirile", "pro", "agerpres", "romania", "echipa",
        "institutul", "ministerul", "politia", "universitatea",
        "domnule", "doamna", "domnul", "buna",
    ]

    static func patterns() -> [String] {
        [
            "(\(name)),\\s+(?:corespondent|corespondentă|corespondenta|reporter)\(outlet)\\b",
            "(?:Corespondent|Corespondentă|Corespondenta|Reporter|Reporteri)\(outlet)\\s*:\\s*(\(name))\(end)",
            "(?:[Rr]eportaj|[Mm]aterial)(?:ul)?(?:\\s+(?:realizat|semnat|făcut|video))*\\s+de\\s+(\(name))\\b",
            "^\\s*[Dd]e\\s+(\(name))\\s*$",
            "(\(name)),\\s+(?:prezentator|prezentatoare|prezentatorul|prezentatoarea|moderator|moderatoarea)\(outlet)\\b",
            "(?:Prezentator|Prezentatoare|Prezentatori|Moderator)\(outlet)\\s*:\\s*(\(name))\(end)",
            "(?:[Pp]rezentator(?:ul)?|[Pp]rezentatoare|[Pp]rezentatoarea|[Cc]olegul nostru|[Cc]olega noastră),?\\s+(\(name))\\b",
            "[Pp]rezentat(?:ă)?\\s+de\\s+(\(name))\\b",
        ]
    }

    /// The first journalist named in `text` (plain text, one paragraph per line).
    public static func journalist(in text: String) -> String? {
        for pattern in patterns() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                guard let found = Range(match.range(at: 1), in: text) else { continue }
                let words = RomanianText.normalize(String(text[found])).split(separator: " ").map(String.init)
                guard words.count >= 2, !words.contains(where: organisations.contains),
                      let name = AuthorNormalizer.normalize(String(text[found])), !AuthorNormalizer.isDesk(name) else { continue }
                return name
            }
        }
        return nil
    }

    /// Reads only what belongs to the story: its headline, description and body. Other stories
    /// listed on the page may name other journalists.
    static func journalist(html: String) -> String? {
        guard MarkupScan.contains("orespondent", in: html) || MarkupScan.contains("reporter", in: html)
                || MarkupScan.contains("reportaj", in: html) || MarkupScan.contains("rezentat", in: html)
                || MarkupScan.contains("oderator", in: html) || MarkupScan.contains("oleg", in: html) || MarkupScan.contains("material", in: html)
                || MarkupScan.contains(">de ", in: html) else { return nil }
        let tags = MetaTags(String(html.prefix(250_000)))
        var parts = [tags.value("og:title"), tags.value("og:description")].compactMap { $0 }
        if let body = articleBody(html) {
            parts.append(body)
        } else {
            for match in MarkupScan.matches(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines().ignoresCase(), startingWith: "<p", in: html, limit: 120) {
                parts.append(HTMLText.plainText(String(match.output.1)))
            }
        }
        return journalist(in: parts.joined(separator: "\n"))
    }

    /// JSON-LD `articleBody` as plain text, one paragraph per line.
    private static func articleBody(_ html: String) -> String? {
        for match in MarkupScan.matches(of: /<script[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase(),
                                        startingWith: "<script", in: html) {
            guard match.output.1.contains("articleBody"), let data = String(match.output.1).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let body = StructuredData.findArticle(in: json)?["articleBody"] as? String, body.count > 40 else { continue }
            return body.replacing(/<\/(?:p|div|h\d|li)>|<br\s*\/?>/.ignoresCase(), with: "\n").split(separator: "\n")
                .map { HTMLText.plainText(String($0)) }.joined(separator: "\n")
        }
        return nil
    }
}
