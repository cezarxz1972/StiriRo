import Foundation

/// Diacritic folding, tokenization and light stemming for Romanian headlines.
public enum RomanianText {
    /// Lowercases and folds Romanian diacritics, including the legacy cedilla forms (ş, ţ).
    public static func normalize(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            // Almost every character of a Romanian text is ASCII: no table lookups for those.
            switch scalar.value {
            case 0x61...0x7A, 0x30...0x39: result.unicodeScalars.append(scalar)
            case 0x41...0x5A: result.unicodeScalars.append(Unicode.Scalar(UInt8(scalar.value) | 0x20))
            case 0..<0x80: result.append(" ")
            default: appendFolded(scalar, to: &result)
            }
        }
        return result
    }

    private static func appendFolded(_ scalar: Unicode.Scalar, to result: inout String) {
        for scalar in scalar.properties.lowercaseMapping.unicodeScalars {
            switch scalar {
            case "ă", "â", "à", "á", "ä": result.append("a")
            case "î", "í", "ï": result.append("i")
            case "ș", "ş": result.append("s")
            case "ț", "ţ": result.append("t")
            case "é", "è", "ë": result.append("e")
            case "ó", "ö", "ô": result.append("o")
            case "ú", "ü": result.append("u")
            default:
                if CharacterSet.alphanumerics.contains(scalar) {
                    // Fold any other accented letter via Unicode decomposition.
                    result.append(String(scalar).folding(options: [.diacriticInsensitive], locale: nil))
                } else {
                    result.append(" ")
                }
            }
        }
    }

    /// Splits text into normalized word tokens, dropping stopwords and very short words.
    /// Lowercased, Romanian diacritics folded, punctuation and spacing kept ("Autor:" → "autor:").
    public static func foldKeepingPunctuation(_ text: String) -> String {
        var result = ""
        for character in text.lowercased() {
            switch character {
            case "ă", "â": result.append("a")
            case "î": result.append("i")
            case "ș", "ş": result.append("s")
            case "ț", "ţ": result.append("t")
            default: result.append(character)
            }
        }
        return result
    }

    public static func tokens(_ text: String) -> [String] {
        normalize(text)
            .split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0.count >= 3 && !stopwords.contains($0) && !$0.allSatisfy(\.isNumber) }
    }

    /// Prefix stemming: Romanian inflects mainly through suffixes, so the first six
    /// letters of a word identify it well enough for headline clustering
    /// ("exploziile", "exploziilor", "explozii" → "explozi").
    public static func stem(_ token: String) -> String {
        token.count > 6 ? String(token.prefix(6)) : token
    }

    /// Normalized, stemmed, de-duplicated tokens.
    public static func stems(_ text: String) -> Set<String> {
        Set(tokens(text).map(stem))
    }

    /// Common Romanian function words and news filler, already diacritic-folded.
    public static let stopwords: Set<String> = Set([
        "acea", "aceasta", "aceasta", "aceea", "acel", "acela", "acele", "acelasi", "acest", "acesta", "aceste",
        "acestea", "acestei", "acestui", "acolo", "acum", "adica", "afara", "ale", "alt", "alta", "alte", "altfel",
        "altii", "altul", "am", "anul", "apoi", "aproape", "are", "asa", "asta", "astazi", "astfel", "asupra", "atat",
        "atata", "atunci", "aveau", "avea", "avem", "aveti", "azi", "buna", "bine", "care", "caror", "carui", "cat",
        "cate", "cati", "catre", "ce", "cea", "cei", "cel", "cele", "celor", "cine", "cum", "cumva", "da", "daca",
        "dar", "dat", "data", "de", "deci", "deja", "deoarece", "desi", "despre", "din", "dintr", "dintre", "doar",
        "dupa", "ea", "ei", "el", "ele", "era", "este", "esti", "eu", "fara", "fata", "fi", "fie", "fiecare", "fiind",
        "foarte", "fost", "fosta", "fusese", "inainte", "inca", "incat", "insa", "intr", "intre", "isi", "iar", "ieri",
        "lor", "lui", "mai", "mare", "mari", "mult", "multe", "multi", "nici", "niste", "noi", "nostru", "noua", "nu",
        "numai", "oare", "ori", "orice", "pana", "pe", "pentru", "peste", "poate", "pot", "prea", "prin", "printr",
        "putea", "sale", "sau", "se", "spre", "sub", "sunt", "suntem", "sunteti", "tot", "toata", "toate", "toti",
        "totusi", "tu", "un", "una", "unde", "unei", "unele", "uneori", "unii", "unor", "unui", "unul", "va", "vor",
        "voi", "zi", "zile", "ziua", "the", "and", "for", "cand", "vreo", "doi", "trei", "patru", "cinci",
        "video", "foto", "live", "update", "breaking", "stiri", "stire", "exclusiv", "ultima", "ora", "ore",
        "spune", "spus", "anunta", "anuntat", "declarat", "dezvaluit", "afla", "iata", "cum", "facut", "face",
        "sambata", "duminica", "luni", "marti",
        "miercuri", "joi", "vineri", "decembrie", "ianuarie", "noaptea", "seara", "dimineata",
    ])
}
