import Foundation

/// Light, rule-based Romanian stemmer: articles, plurals and cases collapse to one stem
/// ("guvern", "guvernul", "guvernului" → "guvern"; "spitalele", "spitalelor" → "spital"), and
/// so do the participles and verbal nouns headlines alternate between ("aprobat", "aprobarea",
/// "aprobă" → "aprob"). Works on ASCII bytes with the diacritics already folded, so stemming a
/// headline allocates nothing.
public enum RomanianStemmer {
    /// Acronyms are names: never shortened, whatever they end in.
    public static let acronyms: Set<String> = [
        "bnr", "anaf", "ccr", "nato", "mae", "csm", "anm", "sua", "psd", "pnl", "usr", "aur", "udmr", "dna", "diicot", "sri", "sie",
        "mapn", "mai", "isu", "igsu", "dsu", "iccj", "cnair", "cfr", "tva", "pnrr", "fmi", "onu", "oms", "smurd", "cnas", "ins", "ansvsa",
        "cnsu", "cjue", "cedo", "bce", "bvb", "asf", "ase", "ubb", "umf", "ue", "raja", "pib", "fcsb", "ipj", "igpr", "ani", "spp",
        "sts", "aep", "bec", "cna", "anre", "anpc", "tarom", "metrorex", "csat",
    ]

    /// Words whose forms the suffix rules cannot bring together, and currency spellings.
    static let irregular: [String: String] = [
        "leu": "lei", "leul": "lei", "leului": "lei", "leii": "lei", "leilor": "lei", "ron": "lei", "lei": "lei",
        "eur": "euro", "euro": "euro", "euroi": "euro", "euroul": "euro", "usd": "dolar", "dolari": "dolar", "dolarul": "dolar",
        "romania": "romania", "romaniei": "romania",
        "copii": "copil", "copiii": "copil", "copiilor": "copil", "copil": "copil", "copilul": "copil", "copilului": "copil",
        "oameni": "om", "oamenii": "om", "oamenilor": "om", "omul": "om", "omului": "om",
        "mort": "mort", "morti": "mort", "mortii": "mort", "mortilor": "mort", "moarte": "mort", "moartea": "mort", "decedat": "mort",
        "decedati": "mort", "decese": "mort", "deces": "mort", "murit": "mort", "moare": "mort", "ucis": "ucis", "ucisi": "ucis",
        "ucisa": "ucis", "ucide": "ucis", "omorat": "ucis", "omorata": "ucis", "omorati": "ucis",
        "vot": "vot", "votat": "vot", "votata": "vot", "voteaza": "vot", "votul": "vot", "votului": "vot", "votare": "vot",
        "ales": "aleg", "alesi": "aleg", "alege": "aleg", "alegeri": "aleg", "alegerile": "aleg", "alegerilor": "aleg",
        "creste": "crest", "crestere": "crest", "cresterea": "crest", "crescut": "crest", "cresc": "crest", "cresteri": "crest",
        "scade": "scad", "scadere": "scad", "scaderea": "scad", "scazut": "scad", "scad": "scad",
        "ministri": "ministr", "ministru": "ministr",
    ]

    /// Nouns ending like a participle or a verbal noun; their last syllable stays.
    private static let protected: Set<String> = [
        "mandat", "soldat", "barbat", "candidat", "magistrat", "deputat", "avocat", "tratat", "certificat", "contractat", "privat",
        "militar", "dolar", "judiciar", "hectar", "familiar", "senat", "stat", "palat", "karat", "comisariat", "sindicat",
    ]

    /// Inflectional endings, longest first, with the shortest stem each may leave.
    private static let endings: [(suffix: [UInt8], minimum: Int)] = [
        ("urilor", 4), ("iunilor", 4), ("iunile", 4), ("iunea", 4), ("iunii", 4), ("iului", 3), ("iilor", 3),
        ("urile", 4), ("iune", 4), ("iuni", 4), ("ului", 3), ("elui", 4), ("elor", 3), ("ilor", 3), ("iile", 3), ("uri", 4),
        ("iul", 3), ("iei", 3), ("ele", 3), ("ile", 3), ("ul", 3), ("ii", 3), ("ea", 3), ("ia", 3),
        ("ie", 3), ("ei", 3), ("iu", 3), ("a", 3), ("e", 3), ("i", 3), ("u", 3),
    ].map { (Array($0.0.utf8), $0.1) }

    /// Verbal endings removed after the inflection ("aprob-at", "aprob-ar(e)", "lans-eaz(ă)").
    private static let verbal: [(suffix: [UInt8], minimum: Int)] = [
        ("eaz", 4), ("at", 4), ("ar", 5), ("ion", 5),
    ].map { (Array($0.0.utf8), $0.1) }

    /// Endings by their last letter: only those a word could have are tried.
    private static let endingsByLetter: [[(suffix: [UInt8], minimum: Int)]] = (0..<26).map { letter in
        endings.filter { $0.suffix.last == UInt8(0x61 + letter) }
    }

    // Lookup by hash, so the byte path never builds a String.
    private static let keepHashes: Set<UInt64> = Set(acronyms.map(hash))
    private static let protectedHashes: Set<UInt64> = Set(protected.map(hash))
    private static let irregularBytes: [UInt64: [UInt8]] = Dictionary(irregular.map { (hash($0.key), Array($0.value.utf8)) },
                                                                      uniquingKeysWith: { a, _ in a })

    /// Stem of one word, in any case and with or without diacritics.
    public static func stem(_ word: String) -> String {
        let letters = word.filter(\.isLetter)
        let isAcronym = (2...4).contains(letters.count) && letters.allSatisfy(\.isUppercase)
        var bytes = Array(RomanianText.normalize(word).utf8.filter { $0 != 0x20 })
        stem(&bytes, isAcronym: isAcronym)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Stems normalized bytes in place.
    static func stem(_ word: inout [UInt8], isAcronym: Bool = false) {
        guard word.count >= 3 else { return }
        let key = hash(word)
        if let form = irregularBytes[key] {
            word = form
            return
        }
        // Three letters are too few to cut, and an alphanumeric name ("a7", "dn1") has no ending.
        guard !isAcronym, word.count >= 4, !keepHashes.contains(key), !word.contains(where: { $0 < 0x61 || $0 > 0x7A }) else { return }

        for (suffix, minimum) in endingsByLetter[Int(word[word.count - 1]) - 0x61] where word.count - suffix.count >= minimum && ends(word, with: suffix) {
            // "temperaturi", "structuri": -uri belongs to the root there.
            if suffix.count >= 3, suffix[0] == 0x75, suffix[1] == 0x72, isTuraRoot(word, cutting: suffix.count) { continue }
            word.removeLast(suffix.count)
            break
        }
        foldAlternations(&word)
        guard !protectedHashes.contains(hash(word)) else { return }
        for (suffix, minimum) in verbal where word.count - suffix.count >= minimum && ends(word, with: suffix) {
            word.removeLast(suffix.count)
            break
        }
    }

    private static func isTuraRoot(_ word: [UInt8], cutting count: Int) -> Bool {
        let end = word.count - count
        guard end >= 2, word[end - 1] == 0x74 else { return false }   // …t
        return word[end - 2] == 0x61 || word[end - 2] == 0x63 || word[end - 2] == 0x6C   // at, ct, lt
    }

    /// Root vowels that change with the plural: "scoală / școli", "ninsoare / ninsori", "ucrainean /
    /// ucraineni".
    private static func foldAlternations(_ word: inout [UInt8]) {
        let o: UInt8 = 0x6F, a: UInt8 = 0x61, e: UInt8 = 0x65, n: UInt8 = 0x6E
        guard word.count >= 4 else { return }
        if word.count >= 6, ends(word, with: [e, a, n]) {
            word.remove(at: word.count - 2)
            return
        }
        var index = word.count - 2
        while index >= 1 {
            if word[index] == a, word[index - 1] == o {
                word.remove(at: index)
                return
            }
            index -= 1
        }
    }

    @inline(__always)
    private static func ends(_ word: [UInt8], with suffix: [UInt8]) -> Bool {
        guard word.count >= suffix.count else { return false }
        let offset = word.count - suffix.count
        for index in suffix.indices where word[offset + index] != suffix[index] { return false }
        return true
    }

    /// FNV-1a, stable across launches.
    @inline(__always)
    static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var value: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes { value = (value ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return value
    }

    static func hash(_ text: String) -> UInt64 { hash(text.utf8) }
}
