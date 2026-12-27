import Foundation

/// The last line of many Digi24 stories until 2020, the only place where those of its local desks
/// name anyone: "Reporter: Anca Deac / Operator: Constantin Gheorghiță / Editor web: Adrian Laboș"
/// (checked Dec 2026 on some 200 pages of 2012–2019: one in twelve had it).
///
/// Interviews put "Reporter:" before each question ("Reporter: Unde ai lucrat?"), so the line counts
/// only when it holds nothing but such words and people's names.
enum StaffLine {
    private static let writers = ["reporter", "reporteri", "redactor", "redactori", "corespondent", "corespondenta", "corespondenti", "autor", "autori", "realizator"]
    private static let editors = ["editor web", "editor online", "editor"]

    private static let label = try! NSRegularExpression(
        pattern: "(?:^|[\\s/|,;•–-])((?:[Ee]ditor(?: (?:web|online|video|imagine))?|[Rr]eporteri?|[Rr]edactori?|[Cc]orespondent(?:ă|a|ți|ţi|i)?|[Aa]utori?|[Rr]ealizator|[Oo]peratori?|[Cc]ameraman|[Ii]magine|[Mm]ontaj|[Pp]roducător|[Ff]oto|[Vv]ideo))\\s*:")
    /// "Ion Pop", "Ana-Maria Pop", "I.P.".
    private static let person = "(?:\\p{Lu}[\\p{L}’'-]+(?: \\p{Lu}[\\p{L}’'.-]*){1,3}|(?:\\p{Lu}\\. ?){2,3})"
    private static let people = try! NSRegularExpression(pattern: "^\(person)(?: ?(?:,|/|&|și|şi|si) ?\(person))*$")

    /// Who did what, when the line says nothing else; nil otherwise.
    static func staff(_ line: String) -> [(role: String, names: String)]? {
        guard line.count <= 240, line.contains(":") else { return nil }
        let whole = NSRange(line.startIndex..., in: line)
        let labels = label.matches(in: line, range: whole)
        guard let first = labels.first, first.range.location == 0 else { return nil }
        var staff: [(role: String, names: String)] = []
        for (index, match) in labels.enumerated() {
            guard let role = Range(match.range(at: 1), in: line), let start = Range(match.range, in: line)?.upperBound else { return nil }
            let end = index + 1 < labels.count ? Range(labels[index + 1].range, in: line)?.lowerBound ?? line.endIndex : line.endIndex
            guard start <= end else { return nil }
            let names = line[start..<end].trimmingCharacters(in: CharacterSet(charactersIn: " /|,;•–-").union(.whitespacesAndNewlines))
            let value = names.hasSuffix(".") && names.dropLast().contains(" ") ? String(names.dropLast()) : names
            guard people.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else { return nil }
            staff.append((RomanianText.normalize(String(line[role])), value))
        }
        return staff
    }

    /// The same for the lines of one paragraph. A short line that says nobody's part ("Car Digi Sport
    /// Oradea", the crew's van, under the reporter) is not a name of the line above it.
    static func staff(lines: [String]) -> [(role: String, names: String)]? {
        var kept: [String] = []
        for line in lines.map(HTMLText.collapseWhitespace) where !line.isEmpty {
            if let above = kept.last, !line.contains(":"), line.count <= 40, !above.hasSuffix(","), !above.hasSuffix("/") { continue }
            kept.append(line)
        }
        return staff(kept.joined(separator: " / "))
    }

    /// The reporters such lines name; without one, whoever put the story on the site.
    static func byline(html: String) -> String? {
        guard MarkupScan.contains("Reporter", in: html) || MarkupScan.contains("Redactor", in: html) || MarkupScan.contains("Editor web", in: html)
                || MarkupScan.contains("Corespondent", in: html) || MarkupScan.contains("Autor", in: html) else { return nil }
        var found: [(role: String, names: String)] = []
        for match in MarkupScan.matches(of: /<p\b[^>]*>(.*?)<\/p>/.dotMatchesNewlines().ignoresCase(), startingWith: "<p", in: html) where match.output.1.contains(":") {
            let lines = String(match.output.1).split(separator: /<br\s*\/?>/.ignoresCase()).map { HTMLText.plainText(String($0)) }
            found += staff(lines: lines) ?? []
        }
        for roles in [writers, editors] {
            // "Editor : G.M." links to the full name, which the other layers read.
            let names = found.filter { roles.contains($0.role) && !AuthorNormalizer.isInitials($0.names) }.map(\.names)
            var seen = Set<String>()
            let own = names.filter { seen.insert($0).inserted }
            if !own.isEmpty { return AuthorNormalizer.normalize(own.joined(separator: ", ")) }
        }
        return nil
    }
}
