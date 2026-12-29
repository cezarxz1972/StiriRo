import Foundation

/// The words of an address, readable as a headline until (or unless) the story's page gives the real
/// one. No diacritics are guessed: only the hyphens every address loses come back, where Romanian
/// allows nothing else ("intr un accident s a produs" → "într-un accident s-a produs").
enum SlugHeadline {
    /// Never words by themselves before `auxiliaries`.
    private static let clitics: Set<String> = ["s", "n", "l", "i", "m", "v", "le", "ne", "te", "mi", "ti"]
    private static let auxiliaries: Set<String> = ["a", "au", "am", "ai", "ar", "ati"]
    private static let prepositions = ["intr": "într", "dintr": "dintr", "printr": "printr"]

    static func readable(_ title: String) -> String {
        let words = title.split(separator: " ").map(String.init)
        var result: [String] = [], at = 0
        while at < words.count {
            let word = words[at], folded = word.lowercased()
            if let next = at + 1 < words.count ? words[at + 1] : nil {
                if clitics.contains(folded), auxiliaries.contains(next) {
                    result.append("\(word)-\(next)")
                    at += 2
                    continue
                }
                if let whole = prepositions[folded], next == "un" || next == "o" {
                    let isCapital = word.first?.isUppercase == true
                    result.append("\(isCapital ? whole.prefix(1).uppercased() + whole.dropFirst() : whole)-\(next)")
                    at += 2
                    continue
                }
            }
            result.append(word)
            at += 1
        }
        return result.joined(separator: " ")
    }
}
