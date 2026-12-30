import Foundation

/// Tells a headline the outlet wrote from one that was put together from the story's address.
///
/// Month files (Digi24, Știrile ProTV, Observator, Kanal D) often give a story's picture and its time to
/// the second but no headline. So neither a picture, a time, a summary nor a byline says anything about
/// the headline: only its own words do, next to those of the address.
public enum TitleQuality {
    /// Share of the words, in order, that a headline has in common with its address when it was made from it.
    static let nearIdentical = 0.85

    /// The headline is that of the address: "Fara guvern nou leul slabeste" for
    /// `…/fara-guvern-nou-leul-slabeste-640686`. An outlet's own headline shows a diacritic, a
    /// punctuation mark or a name in capitals; one that has none of them and reads just like its address
    /// is taken for made up until its page confirms it, once (`Article.titleVerifiedFromHTML`).
    public static func looksLikeURLSlug(title: String, url: URL) -> Bool {
        // Most headlines end here: a letter or a mark no address gives.
        let isBare = title.utf8.allSatisfy { byte in
            switch byte {
            case 0x20, 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
            default: false
            }
        }
        guard isBare else { return title == SitemapParser.title(fromSlug: url) }
        guard !title.utf8.dropFirst().contains(where: { (0x41...0x5A).contains($0) }) || hasSplitClitic(title) else { return false }
        return title == SitemapParser.title(fromSlug: url) || resembles(title, url)
    }

    /// The words of the title are those of the address, nearly all and in the same order.
    static func resembles(_ title: String, _ url: URL) -> Bool {
        let words = Self.words(RomanianText.normalize(title)), slug = Self.words(ArticleStore.urlSlug(url))
        guard !words.isEmpty, !slug.isEmpty else { return false }
        if words == slug { return true }
        let longer = max(words.count, slug.count)
        guard Double(min(words.count, slug.count)) >= nearIdentical * Double(longer) else { return false }
        return Double(commonInOrder(words, slug)) >= nearIdentical * Double(longer)
    }

    /// Without the number of the story at the end; a year stays.
    private static func words(_ text: String) -> [Substring] {
        var words = text.split(separator: " ")
        if words.count > 1, let last = words.last, last.utf8.count >= 5, last.utf8.allSatisfy({ (0x30...0x39).contains($0) }) { words.removeLast() }
        return words
    }

    /// Length of the longest sequence of words both have.
    private static func commonInOrder(_ a: [Substring], _ b: [Substring]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for word in a {
            var diagonal = 0
            for index in b.indices {
                let above = row[index + 1]
                row[index + 1] = word == b[index] ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return row[b.count]
    }

    private static let splitClitics = [" s a ", " s au ", " n a ", " n au ", " l a ", " l au ", " i a ", " i au ", " mi a ", " si a ", " si au ", " ne a ", " v a ", " de a ",
                                       " intr un ", " intr o ", " dintr un ", " dintr o ", " printr un ", " printr o "]

    /// "s a", "intr un": what is left of "s-a", "într-un" in an address.
    static func hasSplitClitic(_ title: String) -> Bool {
        let padded = " " + title.lowercased() + " "
        return splitClitics.contains { padded.utf8.firstRange(of: $0.utf8) != nil }
    }
}

extension Article {
    /// The card shows words taken from the address: its page is to be read for the real headline,
    /// whatever else is known of it (picture, exact time, author).
    public var needsTitleHydration: Bool { isPlaceholderTitle }

    /// The headline was read from the story's page (or confirmed there, when it reads just like its
    /// address). Kept with the story in SQLite, so its page is never asked for its headline again.
    public var titleVerifiedFromHTML: Bool { isSlugStub == false }
}
