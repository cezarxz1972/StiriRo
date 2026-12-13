import Foundation

/// Maps each outlet's own taxonomy (RSS `<category>` or URL path) to `NewsCategory`, then
/// refines general news into Sănătate / Educație from high-precision headline keywords.
///
/// Precedence (most explicit first):
/// 1. Health / education RSS category or URL section (`Sănătate`, `/sanatate`, `/educatie`, …).
/// 2. Any other RSS category, then any other URL section (`/politica`, `/sport`, …).
/// 3. Source defaults (Digi24 `/stiri/…` = Actualitate, Kanal D = Diverse).
/// 4. Only for the generic buckets (Actualitate / Diverse): headline keywords. One strong
///    signal ("Ministerul Sănătății", "bacalaureat", "vaccin") or two weak ones ("spital" +
///    "medici", "școală" + "elevi") are needed, so an accident whose victim was taken to
///    hospital stays Actualitate. Politics, economy, world, sport and tech are never
///    reclassified by keywords.
public enum CategoryClassifier {
    public static func classify(source: NewsSource, rawCategory: String?, url: URL, title: String = "", summary: String = "") -> NewsCategory {
        let raw = RomanianText.normalize(rawCategory ?? "")
        let path = url.path().lowercased()

        if let explicit = explicitHealthOrEducation(raw: raw, path: path) { return explicit }
        let base: NewsCategory
        if let fromRaw = fromRawCategory(raw) {
            base = fromRaw
        } else if let fromPath = fromPath(path) {
            base = fromPath
        } else if source == .digi24, path.hasPrefix("/stiri/") {
            // Digi24 articles directly under /stiri/<slug> are general news.
            base = .actualitate
        } else if source == .kanald {
            // Kanal D is an entertainment broadcaster: unclassified items are "divers".
            base = .divers
        } else {
            base = raw.isEmpty && source != .digi24 ? .actualitate : .divers
        }
        guard base == .actualitate || base == .divers else { return base }
        return TopicKeywords.topic(title: title, summary: summary) ?? base
    }

    /// Health / education sections and RSS categories (checked before every other rule).
    static func explicitHealthOrEducation(raw: String, path: String) -> NewsCategory? {
        if !raw.isEmpty {
            if ["sanatat", "medical", "medicina", "health"].contains(where: raw.contains) { return .sanatate }
            if ["educat", "invatamant", "scoala", "universit", "education"].contains(where: raw.contains) { return .educatie }
        }
        let segments = path.split(separator: "/").map(String.init)
        // Only section segments (not the article slug, which is the last one).
        for segment in segments.dropLast() {
            if segment.hasPrefix("sanatate") || segment == "medical" || segment == "medicina" || segment == "health" { return .sanatate }
            if segment.hasPrefix("educatie") || segment == "invatamant" || segment == "scoala" || segment == "universitate"
                || segment == "edu" || segment == "education" { return .educatie }
        }
        return nil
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
        let general = ["actual", "social", "eveniment", "vremea", "justit"]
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

/// High-precision Romanian keyword rules for Sănătate and Educație headlines (diacritic-free,
/// matched at word starts so "medici" never matches "medicamentul…" by accident and
/// "scoala" matches "școlile").
public enum TopicKeywords {
    /// Phrases or word prefixes that alone decide the topic.
    static let healthStrong = [
        "ministerul sanatatii", "ministrul sanatatii", "ministerului sanatatii", "ministrului sanatatii",
        "cnas", "casa nationala de asigurari", "sanatat", "vaccin", "gripa", "gripei", "epidemi", "pandemi", "medicament", "rujeol", "covid",
        "cancer", "oncolog", "transplant", "insp ", "dsp ", "spitalul universitar", "spitale", "medicii de familie",
    ]
    /// Each weak word adds one point; two points decide.
    static let healthWeak = [
        "spital", "medic", "pacient", "ambulant", "smurd", "operati", "diagnostic", "boala", "boli ", "bolnav",
        "chirurg", "virus", "tratament", "asistent", "urgente", "sanitar", "farmaci", "infect",
    ]
    static let educationStrong = [
        "ministerul educatiei", "ministrul educatiei", "ministerului educatiei", "ministrului educatiei",
        "bacalaureat", "evaluarea nationala", "evaluare nationala", "evaluarii nationale", "titularizare",
        "invatamant", "educatie", "educatiei", "educational", "anul scolar", "an scolar", "burse scolare",
        "bursele scolare", "bursa scolara", "gradinit", "manuale scolare", "olimpiad", "inspectoratul scolar",
        "isj ", "ismb", "profesorii", "cadrele didactice", "cadre didactice", "studentii", "universitatile",
    ]
    static let educationWeak = [
        "scoal", "scoli", "elev", "profesor", "universitat", "student", "admitere", "admiterea", "liceu",
        "examen", "catedr", "didactic", "rector", "facultat", "clasa a",
    ]

    /// Sănătate, Educație, or nil when the headline is about neither (or ambiguous).
    public static func topic(title: String, summary: String = "") -> NewsCategory? {
        let titleText = " " + RomanianText.normalize(title).split(separator: " ").joined(separator: " ") + " "
        let summaryText = " " + RomanianText.normalize(summary).split(separator: " ").joined(separator: " ") + " "
        // The headline counts double: a summary alone rarely decides.
        var health = score(titleText, strong: healthStrong, weak: healthWeak) * 2
            + score(summaryText, strong: healthStrong, weak: healthWeak)
        var education = score(titleText, strong: educationStrong, weak: educationWeak) * 2
            + score(summaryText, strong: educationStrong, weak: educationWeak)
        // "BAC" in capitals is the baccalaureate exam (lowercase "bac" is also a ferry).
        if title.split(whereSeparator: { !$0.isLetter }).contains("BAC") { education += 4 }
        // Military / police "operațiune" is not surgery.
        if titleText.contains(" operatiun") { health = max(0, health - 2) }
        let threshold = 4
        if health >= threshold, health > education { return .sanatate }
        if education >= threshold, education > health { return .educatie }
        return nil
    }

    /// Strong hit = 2 points, weak = 1 (each listed word counted once).
    static func score(_ text: String, strong: [String], weak: [String]) -> Int {
        var points = 0
        for word in strong where text.contains(" " + word) { points += 2 }
        for word in weak where text.contains(" " + word) { points += 1 }
        return points
    }
}
