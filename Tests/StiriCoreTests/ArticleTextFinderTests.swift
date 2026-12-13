import Foundation
import Testing
@testable import StiriCore

@Suite("Find in article (⌘F)")
struct ArticleTextFinderTests {
    private func texts(_ matches: [ArticleTextFinder.Match], in text: String) -> [String] {
        matches.map { String(text[$0.range]) }
    }

    @Test("Whole words and phrases are found in every occurrence")
    func words() {
        let text = "Guvernul a adoptat bugetul. Bugetul pe 2023 a fost votat; bugetul rămâne."
        let matches = ArticleTextFinder.ranges(of: "bugetul", in: text)
        #expect(texts(matches, in: text) == ["bugetul", "Bugetul", "bugetul"])
        #expect(texts(ArticleTextFinder.ranges(of: "a fost votat", in: text), in: text) == ["a fost votat"])
    }

    @Test("One or two letters and partial words are matched as substrings")
    func substrings() {
        let text = "Guvernul și guvernanții. Ședința din 2023."
        #expect(ArticleTextFinder.ranges(of: "guv", in: text).count == 2)
        #expect(ArticleTextFinder.ranges(of: "20", in: text).count == 1)
        #expect(texts(ArticleTextFinder.ranges(of: "2023", in: text), in: text) == ["2023"])
        // Single letter: every "ș"/"s" (folded), non-overlapping.
        #expect(ArticleTextFinder.ranges(of: "ș", in: "sș Ş").count == 3)
        #expect(ArticleTextFinder.ranges(of: "șc", in: "Școala, școli și scoruri").count == 3)
        #expect(ArticleTextFinder.ranges(of: "", in: text).isEmpty)
        #expect(ArticleTextFinder.ranges(of: "   ", in: text).isEmpty)
    }

    @Test("Romanian diacritics fold both ways, including legacy cedillas")
    func diacritics() {
        let text = "Ședința de guvern. Şedinţa veche. sedinta fără diacritice. Țară, ţară, ÎNVĂȚĂMÂNT."
        let matches = ArticleTextFinder.ranges(of: "sedinta", in: text)
        #expect(texts(matches, in: text) == ["Ședința", "Şedinţa", "sedinta"])
        #expect(ArticleTextFinder.ranges(of: "ședința", in: text).count == 3)
        #expect(texts(ArticleTextFinder.ranges(of: "tara", in: text), in: text) == ["Țară", "ţară"])
        #expect(texts(ArticleTextFinder.ranges(of: "invatamant", in: text), in: text) == ["ÎNVĂȚĂMÂNT"])
        #expect(texts(ArticleTextFinder.ranges(of: "ÎNVĂȚ", in: text.lowercased()), in: text.lowercased()) == ["învăț"])
    }

    @Test("Decomposed diacritics (s + U+0326) still match and keep exact ranges")
    func decomposed() {
        let text = "Ses\u{0326}iunea s\u{0326}i altele"  // "Seșiunea și altele" with combining comma below
        let matches = ArticleTextFinder.ranges(of: "și", in: text)
        #expect(matches.count == 2)
        #expect(String(text[matches[1].range]) == "s\u{0326}i")
        #expect(matches[1].utf16Length == 3)
        #expect(matches[1].utf16Offset == 10)
    }

    @Test("Exact mode is case- and diacritic-sensitive")
    func exact() {
        let text = "Ședința, ședința, sedinta, Sedinta"
        #expect(texts(ArticleTextFinder.ranges(of: "ședința", in: text, exact: true), in: text) == ["ședința"])
        #expect(texts(ArticleTextFinder.ranges(of: "Sedinta", in: text, exact: true), in: text) == ["Sedinta"])
        #expect(ArticleTextFinder.ranges(of: "sedinta", in: text, exact: false).count == 4)
    }

    @Test("UTF-16 ranges line up exactly with the original Romanian text")
    func utf16Alignment() {
        let text = "Ședința 🇷🇴 a început. În ședință s-a votat „bugetul” pe 2023: țară."
        let ns = text as NSString
        for query in ["ședință", "bugetul", "tara", "2023", "în", "a"] {
            for match in ArticleTextFinder.ranges(of: query, in: text) {
                let viaNS = ns.substring(with: match.nsRange)
                #expect(viaNS == String(text[match.range]), "\(query)")
                #expect(RomanianText.normalize(viaNS) == RomanianText.normalize(query), "\(query): \(viaNS)")
            }
        }
        let flagged = ArticleTextFinder.ranges(of: "a început", in: text)
        #expect(flagged.first?.utf16Offset == (text as NSString).range(of: "a început").location)
    }

    @Test("Segments cover headline, lead, paragraphs, headings, quotes, list items and captions")
    func segments() throws {
        let url = try #require(URL(string: "https://img.test/a.jpg"))
        let segments = ArticleTextFinder.segments(
            title: "Bugetul pe 2027", lead: "Rezumat despre buget",
            blocks: [.paragraph("Primul paragraf despre buget."), .heading("Bugetul local"), .quote("„Bugetul e gata”"),
                     .listItem("buget de stat"), .image(url, caption: "Foto: dezbaterea bugetului"), .image(url, caption: nil)]
        )
        #expect(segments.map(\.id) == [.title, .lead, .block(0), .block(1), .block(2), .block(3), .block(4)])
        let matches = ArticleTextFinder.find("buget", in: segments)
        #expect(Set(matches.map(\.segment)) == Set(segments.map(\.id)))
        #expect(matches.map(\.segment) == matches.map(\.segment).sorted())
    }

    @Test("Body snippet shows context around the first match and its range")
    func snippet() throws {
        let body = String(repeating: "Introducere lungă fără legătură. ", count: 10) + "Aici apare Ședința de urgență a guvernului. " + String(repeating: "Final. ", count: 30)
        let result = try #require(ArticleTextFinder.snippet(for: "sedinta", in: body))
        #expect(String(result.text[result.match]) == "Ședința")
        #expect(result.text.hasPrefix("… "))
        #expect(result.text.hasSuffix(" …"))
        #expect(!result.text.contains("\n"))
    }
}
