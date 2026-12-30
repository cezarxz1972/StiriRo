import Foundation

/// The journalist named inside a story when its byline is only the desk.
///
/// Wording seen on live Știrile ProTV pages (December 2026): "Rareș Năstase, corespondent Știrile
/// PROTV: …", "un reportaj de Cosmin Savu", "un reportaj semnat de Paula Herlo". Also read:
/// "Corespondent Știrile ProTV: Nume Prenume", "Reporter: Nume Prenume", "Material realizat de …"
/// and a line that only says "de Nume Prenume".
///
/// Interviews print "Corespondent ProTV: „…”" and "Reporter: Și ea când se întorcea?" before each
/// question; those name nobody and are not read as names. Nor is anyone a story is about: "proiectul
/// prezentat de Impact Developer", "Ion Popescu, reporter la alt post, a fost agresat". Whoever
/// presents a programme signs its clips, not the stories that mention it.
public enum SignOff {
    /// Two or three capitalised words ("Paula Herlo", "Ana-Maria Pop").
    private static let name = "\\p{Lu}\\p{Ll}+(?:-\\p{Lu}\\p{Ll}+)?(?:[ ]\\p{Lu}\\p{Ll}+(?:-\\p{Lu}\\p{Ll}+)?){1,2}"
    /// A name ends the phrase: punctuation or the end of the line, never another word.
    private static let end = "(?=\\s*(?:[.;|()„”\"–—-]|$|,\\s*[\\p{L} ]{3,30}:))"
    private static let outlet = "(?:\\s+(?:al\\s+)?(?:Știrile|Știrilor|Stirile))?(?:\\s+[Pp][Rr][Oo]\\s?TV)?"

    /// Words that make a capitalised pair an organisation, not a person.
    private static let organisations: Set<String> = [
        "press", "news", "agency", "times", "post", "media", "television", "journal", "stirile", "pro", "agerpres", "romania", "echipa",
        "institutul", "ministerul", "politia", "universitatea", "guvernul", "primaria", "asociatia", "fundatia", "agentia", "compania", "numarul",
        "developer", "group", "holding", "company", "consulting", "foundation",
        "domnule", "doamna", "domnul", "buna",
    ]

    /// Said of the outlet's own people: its name follows, or the phrase ends there.
    private static let own = "(?:\\s+(?:al\\s+)?(?:Știrile|Știrilor|Stirile)\\b|\\s+[Pp][Rr][Oo]\\s?TV\\b|\\s*:|\\s*$)"

    private static let credits = [
            "(\(name)),\\s+(?:corespondent|corespondentă|corespondenta|reporter)\(own)",
            "\\b(?:Corespondent|Corespondentă|Corespondenta|Reporter|Reporteri)\(outlet)\\s*:\\s*(\(name))\(end)",
            "\\b(?:[Rr]eportaj|[Mm]aterial)(?:ul)?(?:\\s+(?:realizat|semnat|făcut|video))*\\s+de\\s+(\(name))\\b",
            "^\\s*[Dd]e\\s+(\(name))\\s*$",
            "\\b(?:Prezentator|Prezentatoare|Prezentatori|Moderator)\(outlet)\\s*:\\s*(\(name))\(end)",
    ]

    /// Read only in the headline and description of a clip.
    private static let presenters = [
            "(\(name)),\\s+(?:prezentator|prezentatoare|prezentatorul|prezentatoarea|moderator|moderatoarea)\(outlet)\\b",
            "\\b(?:[Pp]rezentator(?:ul)?|[Pp]rezentatoare|[Pp]rezentatoarea),?\\s+(\(name))\\b",
            "\\b(?:[Jj]urnal\\p{L}*|[ȘșSs]tiri\\p{L}*|[Ee]misiun\\p{L}*|[Ee]diți\\p{L}*|[Ee]diti\\p{L}*|[Bb]uletin\\p{L}*|[Rr]ubric\\p{L}*)\\b[^.\\n]{0,40}?\\b[Pp]rezentat(?:ă|e|a)?\\s+de\\s+(\(name))\\b",
    ]

    /// The first journalist named in `text` (plain text, one paragraph per line).
    /// - Parameter isClip: the text is a clip's headline or description, where its presenter counts too.
    public static func journalist(in text: String, isClip: Bool = false) -> String? {
        for pattern in isClip ? credits + presenters : credits {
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
    static func journalist(html: String, url: URL) -> String? {
        guard MarkupScan.contains("orespondent", in: html) || MarkupScan.contains("reporter", in: html)
                || MarkupScan.contains("reportaj", in: html) || MarkupScan.contains("rezentat", in: html)
                || MarkupScan.contains("oderator", in: html) || MarkupScan.contains("oleg", in: html) || MarkupScan.contains("material", in: html)
                || MarkupScan.contains(">de ", in: html) else { return nil }
        let tags = MetaTags(String(html.prefix(250_000)))
        var parts = [tags.value("og:title"), tags.value("og:description")].compactMap { $0 }
        if ProTVArchiveService.isVideoPage(url), let presenter = journalist(in: parts.joined(separator: "\n"), isClip: true) { return presenter }
        if let body = articleBody(html) {
            parts.append(body)
        } else {
            for match in MarkupScan.matches(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines().ignoresCase(), startingWith: "<p", in: html, limit: 120) {
                parts.append(HTMLText.plainText(String(match.output.1)))
            }
        }
        return journalist(in: parts.joined(separator: "\n"))
    }

    /// Whether the story credits this very person, also as one of several ("Reporteri: Ana Pop, Ion Ene").
    /// Being quoted or written about is no credit.
    static func credits(_ name: String, html: String, url: URL) -> Bool {
        guard let family = AuthorQueryResolver.words(name).last, RomanianText.normalize(html).contains(family) else { return false }
        if AuthorQueryResolver.matches(journalist(html: html, url: url), query: name) { return true }
        guard let body = articleBody(html), let list = try? NSRegularExpression(pattern: "\\b(?:Corespondenți|Corespondenti|Reporteri|Reporter|Corespondent)\(outlet)\\s*:\\s*([^\\n.;:]{5,160})") else { return false }
        return list.matches(in: body, range: NSRange(body.startIndex..., in: body)).contains { match in
            guard let people = Range(match.range(at: 1), in: body) else { return false }
            return body[people].replacing(/\s+(?:și|si|şi)\s+|\s*[\/|&]\s*/, with: ", ").split(separator: ",").contains { person in
                person.split(separator: " ").count <= 4 && AuthorQueryResolver.matches(String(person), query: name)
            }
        }
    }

    /// JSON-LD `articleBody` as plain text, one paragraph per line.
    static func articleBody(_ html: String) -> String? {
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
