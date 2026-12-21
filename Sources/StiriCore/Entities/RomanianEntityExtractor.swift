import Foundation

/// Local recognition of the people, institutions and places an article names: gazetteers plus the
/// way Romanian writes names. No model, no network.
///
/// Precision first, because a wrong "Dosar" is worse than a missing one: a capital that merely starts
/// a sentence is never a name by itself, a person needs a known given name, a role ("premierul"),
/// "lui" before it or an attribution verb after it, and case forms collapse to the nominative
/// ("Ministerului Sănătății" → "Ministerul Sănătății", "Guvernului" → "Guvernul").
public enum RomanianEntityExtractor {
    /// Most entities kept per article, most mentioned first.
    public static let limit = 20
    /// Body text read (characters): the names that matter come early.
    static let bodyLimit = 12_000

    /// Entities of an article, the most prominent first (headline, then lead, then body mentions).
    /// A name found only in the body must appear there twice.
    public static func entities(title: String, summary: String = "", body: String? = nil) -> [NamedEntity] {
        var tally: [String: (entity: NamedEntity, score: Double, order: Int)] = [:]
        var parts: [(text: String, weight: Double)] = [(title, 3), (summary, 1.5)]
        if let body, !body.isEmpty { parts.append((String(body.prefix(bodyLimit)), 0.5)) }
        let words = parts.map { words(of: $0.text) }
        // Words the article also writes in lower case are ordinary words, not names.
        var lowercase = Set<String>()
        for list in words { for word in list where !word.isCapital { lowercase.insert(word.folded) } }

        for (part, list) in zip(parts, words) {
            for entity in scan(list, lowercase: lowercase) {
                if let known = tally[entity.norm] {
                    tally[entity.norm] = (known.entity, known.score + part.weight, known.order)
                } else {
                    tally[entity.norm] = (entity, part.weight, tally.count)
                }
            }
        }
        // A surname alone is the person already named in full in the same article.
        for (norm, item) in tally where item.entity.type == .person && !norm.contains(" ") {
            let full = tally.filter { $0.value.entity.type == .person && $0.key.contains(" ") && $0.key.hasSuffix(" " + norm) }
            guard full.count <= 1 else { continue }
            tally[norm] = nil
            if let target = full.first {
                tally[target.key]?.score += item.score
            } else if let figure = EntityGazetteer.knownFigures[norm] {
                let entity = NamedEntity(figure, .person)
                let score = item.score + (tally[entity.norm]?.score ?? 0)
                tally[entity.norm] = (entity, score, tally[entity.norm]?.order ?? item.order)
            }
        }
        return tally.values.filter { $0.score >= 1 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .prefix(limit).map(\.entity)
    }

    // MARK: Words

    struct Word {
        var text: String
        var folded: String
        var stem: String
        var isCapital: Bool
        var isAllCaps: Bool
        var startsSentence: Bool
        /// Punctuation right after it: a name never continues across it.
        var isBoundary: Bool
    }

    static func words(of text: String) -> [Word] {
        var result: [Word] = []
        var current = ""
        var startsSentence = true
        func flush(boundary: Bool, sentenceEnd: Bool) {
            let trimmed = current.trimmingCharacters(in: CharacterSet(charactersIn: "-'’"))
            current = ""
            if !trimmed.isEmpty {
                let folded = RomanianText.normalize(trimmed).split(separator: " ").joined(separator: " ")
                if !folded.isEmpty {
                    let letters = trimmed.filter(\.isLetter)
                    result.append(Word(text: modernDiacritics(trimmed), folded: folded, stem: folded.split(separator: " ").map { RomanianStemmer.stem(String($0)) }.joined(separator: " "),
                                       isCapital: trimmed.first?.isUppercase == true, isAllCaps: letters.count > 1 && letters.allSatisfy(\.isUppercase),
                                       startsSentence: startsSentence, isBoundary: boundary))
                    startsSentence = false
                }
            } else if boundary, let last = result.indices.last {
                result[last].isBoundary = true
            }
            if sentenceEnd { startsSentence = true }
        }
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            if character.isLetter || character.isNumber || character == "-" || character == "’" || character == "'" {
                current.append(character)
            } else if character == "." {
                // "J.D. Vance", "Nicolae I. Popescu": an initial does not end the sentence.
                if current.count == 1, current.first?.isUppercase == true, index + 1 < characters.count, !characters[index + 1].isNewline {
                    flush(boundary: false, sentenceEnd: false)
                } else {
                    flush(boundary: true, sentenceEnd: true)
                }
            } else {
                flush(boundary: !character.isWhitespace || character.isNewline, sentenceEnd: "!?:;|„”“\"«»–—…\n•(".contains(character))
            }
        }
        flush(boundary: true, sentenceEnd: true)
        return result
    }

    private static func modernDiacritics(_ text: String) -> String {
        text.replacing("ş", with: "ș").replacing("ţ", with: "ț").replacing("Ş", with: "Ș").replacing("Ţ", with: "Ț")
    }

    // MARK: Scan

    static func scan(_ words: [Word], lowercase: Set<String>) -> [NamedEntity] {
        var found: [NamedEntity] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            guard word.isCapital || word.isAllCaps else {
                index += 1
                continue
            }
            if let (entity, length) = phrase(words, at: index) {
                found.append(entity)
                index += length
            } else if let (entity, length) = institution(words, at: index) {
                found.append(entity)
                index += length
            } else if let (entity, length) = person(words, at: index, lowercase: lowercase) {
                if let entity { found.append(entity) }
                index += length
            } else {
                index += 1
            }
        }
        return found
    }

    /// The longest gazetteer entry starting here.
    private static func phrase(_ words: [Word], at start: Int) -> (NamedEntity, Int)? {
        let firstStem = words[start].stem.split(separator: " ").first.map(String.init) ?? words[start].stem
        guard EntityGazetteer.phraseStarts.contains(firstStem) else { return nil }
        var stems: [String] = []
        var best: (NamedEntity, Int)?
        for offset in 0..<EntityGazetteer.maximumPhrase where start + offset < words.count {
            let word = words[start + offset]
            if offset > 0, words[start + offset - 1].isBoundary { break }
            stems.append(word.stem)
            guard let entry = EntityGazetteer.phrases[stems.joined(separator: " ")] else { continue }
            // "AUR" the party is written in capitals; "BNR-ului" keeps its capitals before the hyphen.
            if entry.needsCapitals, !word.isAllCaps { continue }
            // A one-word institution ("Senatul", "Guvernul") at a sentence start is still it, but a
            // short acronym must look like one.
            if entry.length == 1, entry.entity.type == .institution, entry.entity.display.allSatisfy(\.isUppercase), !word.text.prefix(2).allSatisfy(\.isUppercase) { continue }
            best = (entry.entity, offset + 1)
        }
        // "Roma" the city, never "Romă"; "Moldova" and other places followed by another capital stay as found.
        return best ?? acronymWithEnding(words[start])
    }

    /// "BNR-ul", "ANAF-ului": the acronym before the hyphen.
    private static func acronymWithEnding(_ word: Word) -> (NamedEntity, Int)? {
        guard let dash = word.text.firstIndex(of: "-") else { return nil }
        let head = String(word.text[..<dash])
        guard head.count >= 2, head.allSatisfy(\.isUppercase), word.text[word.text.index(after: dash)...].allSatisfy(\.isLowercase),
              let entry = EntityGazetteer.phrases[RomanianStemmer.stem(head)] else { return nil }
        return (entry.entity, 1)
    }

    /// "Ministerului Sănătății", "Spitalul Județean Constanța": a known first word and what follows it.
    private static func institution(_ words: [Word], at start: Int) -> (NamedEntity, Int)? {
        guard let head = EntityGazetteer.institutionHeads[words[start].stem], !words[start].isAllCaps else { return nil }
        // Only the definite singular is one institution ("Spitalele din țară" is not).
        guard isSingularDefinite(words[start].folded, head: head) else { return nil }
        let connectors: Set<String> = ["de", "a", "al", "ai", "ale", "si", "pentru", "din", "pe"]
        var end = start
        var cursor = start + 1
        while cursor < words.count, cursor - start <= 6, !words[cursor - 1].isBoundary {
            if words[cursor].isCapital {
                end = cursor
            } else if !connectors.contains(words[cursor].folded) {
                break
            }
            cursor += 1
        }
        guard end > start else { return nil }
        // "Consiliul Județean a respins" ends at the last capital, connectors after it are dropped.
        let rest = words[(start + 1)...end].map(\.text).joined(separator: " ")
        let entity = NamedEntity(head + " " + rest, .institution)
        return (EntityGazetteer.phrases[EntityGazetteer.key(entity.norm.split(separator: " ").map(String.init))]?.entity ?? entity, end - start + 1)
    }

    private static func isSingularDefinite(_ folded: String, head: String) -> Bool {
        let base = RomanianText.normalize(head)
        // masculine "ministerul / ministerului"; feminine "curtea / curții", "primăria / primăriei".
        return folded == base || (base.hasSuffix("ul") && folded == base.dropLast(1) + "lui") || (!base.hasSuffix("ul") && folded.hasSuffix("i") && !folded.hasSuffix("ri"))
    }

    // MARK: People

    /// Two to four capitalized words that evidence says are a person, and how many words they take;
    /// no entity and one word to skip when they are something else.
    private static func person(_ words: [Word], at start: Int, lowercase: Set<String>) -> (NamedEntity?, Int)? {
        let particles: Set<String> = ["de", "van", "von", "der", "bin", "al", "ben", "da", "di", "la", "le"]
        var begin = start
        // "Premierul Ilie Bolojan", "Fostul Ministru X": the role is evidence, not part of the name.
        var hasRole = begin > 0 && !words[begin - 1].isBoundary && (EntityGazetteer.roles.contains(words[begin - 1].stem) || words[begin - 1].folded == "lui")
        while begin < words.count, words[begin].isCapital, EntityGazetteer.roles.contains(words[begin].stem),
              !EntityGazetteer.givenNames.contains(words[begin].folded) {
            guard !words[begin].isBoundary else { return (nil, begin - start + 1) }
            begin += 1
            hasRole = true
        }
        guard begin < words.count, words[begin].isCapital else { return begin > start ? (nil, begin - start) : nil }
        var end = begin
        while !words[end].isBoundary, end + 1 < words.count, end - begin < 5 {
            let next = words[end + 1]
            if next.isCapital, !isAcronym(next), EntityGazetteer.phrases[next.stem] == nil, EntityGazetteer.institutionHeads[next.stem] == nil {
                end += 1
            } else if particles.contains(next.folded), next.folded.count > 2 || next.folded == "al", !next.isBoundary,
                      EntityGazetteer.givenNames.contains(words[begin].folded) {
                // "Ursula von der Leyen": one or two particles, then the name goes on.
                var after = end + 2
                if after < words.count, particles.contains(words[after].folded), !words[after].isCapital, !words[after].isBoundary { after += 1 }
                guard after < words.count, words[after].isCapital else { break }
                end = after
            } else {
                break
            }
        }
        // A sentence start with an ordinary word before the name: "Astăzi Ilie Bolojan".
        if words[begin].startsSentence, end > begin, !EntityGazetteer.givenNames.contains(words[begin].folded),
           end - begin >= 2 || EntityGazetteer.givenNames.contains(words[begin + 1].folded), EntityGazetteer.givenNames.contains(words[begin + 1].folded) {
            begin += 1
        }
        let length = end - start + 1
        let run = Array(words[begin...end])
        if run.count == 1 {
            // A lone surname is kept only as a reference to a full name (collapsed by the caller).
            let word = run[0]
            guard word.folded.count >= 4, !isAcronym(word), !word.startsSentence || EntityGazetteer.knownFigures[word.folded] != nil,
                  !lowercase.contains(word.folded), !RomanianText.stopwords.contains(word.folded),
                  !EntityGazetteer.givenNames.contains(word.folded) || EntityGazetteer.knownFigures[word.folded] != nil else { return (nil, 1) }
            return (NamedEntity(norm: word.folded, display: word.text, type: .person), length)
        }
        guard run.count <= 6, run.allSatisfy({ $0.text.filter(\.isLetter).count >= 1 && !$0.text.contains(where: \.isNumber) }) else { return (nil, 1) }
        let isKnownGivenName = EntityGazetteer.givenNames.contains(run[0].folded.split(separator: " ").first.map(String.init) ?? run[0].folded)
        let isAttributed = !words[end].isBoundary && end + 1 < words.count && ["a", "declara", "spune", "afirma", "precizeaza"].contains(words[end + 1].folded)
            && !words[begin].startsSentence && run.count == 2
        guard isKnownGivenName || hasRole || (isAttributed && !run.contains { lowercase.contains($0.folded) || RomanianText.stopwords.contains($0.folded) })
        else { return (nil, 1) }
        // "Sfântul Ion", "Maria Mea": every word after the given name must not be an ordinary one.
        guard !run.dropFirst().contains(where: { RomanianText.stopwords.contains($0.folded) && !["dan", "mare"].contains($0.folded) && $0.folded.count > 2 }) else { return (nil, 1) }
        let display = run.map { $0.isAllCaps && $0.text.count > 3 ? $0.text.capitalized : $0.text }.joined(separator: " ")
        let entity = NamedEntity(display, .person)
        if let alias = EntityGazetteer.personAliases[entity.norm] { return (NamedEntity(alias, .person), length) }
        return (entity, length)
    }

    private static func isAcronym(_ word: Word) -> Bool {
        word.isAllCaps && word.text.count <= 5 && RomanianStemmer.acronyms.contains(word.folded)
    }
}
