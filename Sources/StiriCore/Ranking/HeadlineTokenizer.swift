import Foundation

/// One pass over a headline or lead, straight on its UTF-8 bytes: folded, stemmed, hashed words
/// with what their spelling says (a name, an acronym, a number and its unit).
struct HeadlineTokenizer {
    struct Token {
        /// Hash of the stem (or of the number's value).
        var id: UInt64
        /// Written as a name: capital inside a sentence, or an acronym.
        var isName: Bool
        /// Capitalized only because it starts a sentence (may still be a name).
        var isAmbiguousName: Bool
        var number: Double?
        /// Index among the words read, so neighbours can be told apart from words with something between.
        var position: Int
    }

    private static let stopwords: Set<UInt64> = Set(RomanianText.stopwords.map(RomanianStemmer.hash)).union(
        ["loc", "mod", "timp", "parte", "caz", "fel", "potrivit", "avut", "urma", "cadrul", "privind", "conform", "inclusiv", "chiar", "asemenea",
         "aici", "imagini", "momentul", "reactia", "detalii", "marturii", "marturie", "primele", "primul", "prima", "noi", "nou", "noul", "noile",
         "dintre", "sunt", "fiind", "aflat", "aflati", "vine", "vin", "ajuns", "ajunge", "spun", "sustine", "transmis", "transmite",
         "ianuarie", "februarie", "martie", "aprilie", "mai", "iunie", "iulie", "august", "septembrie", "octombrie", "noiembrie",
         "marti", "sambata", "duminica", "dintr", "ii", "iti", "imi", "s", "a", "o", "cu", "in", "la", "si", "ca", "le", "l", "i", "n", "m",
        ].map(RomanianStemmer.hash))

    /// Calls `body` for every meaningful word and number of `text`, at most `limit` words read.
    static func scan(_ text: String, limit: Int = .max, _ body: (Token) -> Void) {
        var text = text
        text.withUTF8 { bytes in
            var word: [UInt8] = []
            word.reserveCapacity(32)
            var letters = 0, capitals = 0, digits = 0
            var startsWithCapital = false, startsSentence = true, nextStartsSentence = true
            var seen = 0
            var index = 0
            let count = bytes.count

            func flush() {
                defer {
                    word.removeAll(keepingCapacity: true)
                    (letters, capitals, digits) = (0, 0, 0)
                    startsWithCapital = false
                }
                guard !word.isEmpty else { return }
                seen += 1
                if letters == 0 {
                    if let value = number(word) {
                        body(Token(id: RomanianStemmer.hash(word) ^ 0x4E55_4D42, isName: false, isAmbiguousName: false, number: value, position: seen))
                    }
                    startsSentence = false
                    return
                }
                let isAcronym = letters >= 2 && letters <= 4 && capitals == letters && word.count <= 6
                defer { startsSentence = false }
                guard word.count >= 3 || isAcronym || digits > 0, !stopwords.contains(RomanianStemmer.hash(word)) || isAcronym else { return }
                let isShouted = capitals == letters && letters > 4
                let isName = isAcronym || (startsWithCapital && !isShouted && !startsSentence)
                RomanianStemmer.stem(&word, isAcronym: isAcronym)
                body(Token(id: RomanianStemmer.hash(word), isName: isName, isAmbiguousName: startsWithCapital && !isShouted && !isName, number: nil,
                           position: seen))
            }

            while index < count, seen < limit {
                let byte = bytes[index]
                var folded: UInt8 = 0
                var isCapital = false
                var width = 1
                switch byte {
                case 0x61...0x7A: folded = byte
                case 0x41...0x5A: (folded, isCapital) = (byte | 0x20, true)
                case 0x30...0x39: folded = byte
                case 0x2E, 0x2C:
                    // "500.000", "4,5": a separator inside a number.
                    if letters == 0, digits > 0, index + 1 < count, (0x30...0x39).contains(bytes[index + 1]) {
                        let group = bytes[(index + 1)...].prefix { (0x30...0x39).contains($0) }.count
                        if byte == 0x2C || group != 3 { word.append(0x2E) }
                        index += 1
                        continue
                    }
                case 0xC3...0xC8:
                    width = 2
                    if index + 1 < count { (folded, isCapital) = fold(byte, bytes[index + 1]) }
                case 0xCC, 0xCD:
                    // Combining accent of a decomposed letter.
                    index += 2
                    continue
                case 0xC2, 0xCE...0xDF: width = 2
                case 0xE0...0xEF: width = 3
                case 0xF0...0xFF: width = 4
                default: break
                }
                if folded != 0 {
                    if word.isEmpty {
                        startsWithCapital = isCapital
                        startsSentence = nextStartsSentence
                        nextStartsSentence = false
                    }
                    word.append(folded)
                    if folded < 0x61 {
                        digits += 1
                    } else {
                        letters += 1
                        if isCapital { capitals += 1 }
                    }
                } else {
                    flush()
                    // . ! ? : | „ ” – and quotes open a new sentence for capitalization purposes.
                    if byte == 0x2E || byte == 0x21 || byte == 0x3F || byte == 0x3A || byte == 0x7C || byte == 0x22 || width == 3 {
                        nextStartsSentence = true
                    }
                }
                index += width
            }
            if seen < limit { flush() }
        }
    }

    private static func number(_ word: [UInt8]) -> Double? {
        var value = 0.0, scale = 0.0
        for byte in word {
            if byte == 0x2E {
                if scale > 0 { return nil }
                scale = 1
            } else {
                value = value * 10 + Double(byte - 0x30)
                scale *= 10
            }
        }
        return scale > 1 ? value / scale : value
    }

    /// Two-byte Latin letters folded to ASCII; 0 for anything that is not a letter.
    @inline(__always)
    private static func fold(_ lead: UInt8, _ trail: UInt8) -> (UInt8, Bool) {
        func letter(_ character: Unicode.Scalar) -> UInt8 { UInt8(character.value) }
        switch lead {
        case 0xC3:
            let isCapital = trail < 0xA0
            switch trail | 0x20 {
            case 0xA0...0xA6: return (letter("a"), isCapital)
            case 0xA7: return (letter("c"), isCapital)
            case 0xA8...0xAB: return (letter("e"), isCapital)
            case 0xAC...0xAF: return (letter("i"), isCapital)
            case 0xB1: return (letter("n"), isCapital)
            case 0xB2...0xB6, 0xB8: return (letter("o"), isCapital)
            case 0xB9...0xBC: return (letter("u"), isCapital)
            case 0xBD, 0xBF: return (letter("y"), isCapital)
            default: return (0, false)
            }
        case 0xC4:
            let isCapital = trail & 1 == 0
            switch trail {
            case 0x80...0x85: return (letter("a"), isCapital)
            case 0x86...0x8D: return (letter("c"), isCapital)
            case 0x8E...0x91: return (letter("d"), isCapital)
            case 0x92...0x9B: return (letter("e"), isCapital)
            case 0x9C...0xA3: return (letter("g"), isCapital)
            case 0xA8...0xB1: return (letter("i"), isCapital)
            default: return (letter("l"), false)
            }
        case 0xC5:
            switch trail {
            case 0x81, 0x82: return (letter("l"), trail == 0x81)
            case 0x83...0x88: return (letter("n"), trail & 1 == 1)
            case 0x8C...0x91: return (letter("o"), trail & 1 == 0)
            case 0x94...0x99: return (letter("r"), trail & 1 == 0)
            case 0x9A...0xA1: return (letter("s"), trail & 1 == 0)
            case 0xA2...0xA5: return (letter("t"), trail & 1 == 0)
            case 0xA8...0xB3: return (letter("u"), trail & 1 == 0)
            case 0xB9...0xBE: return (letter("z"), trail & 1 == 1)
            default: return (0, false)
            }
        case 0xC8:
            switch trail {
            case 0x98, 0x99: return (letter("s"), trail == 0x98)
            case 0x9A, 0x9B: return (letter("t"), trail == 0x9A)
            default: return (0, false)
            }
        default: return (0, false)
        }
    }
}
